/*
 * FlowSwitch for Windows: a tray app that sends a Logitech mouse to another
 * Easy-Switch channel when you push the cursor against a screen edge.
 *
 * What it touches, and nothing else:
 *   - Raw Input (read-only copy of mouse movement; cannot block or change input)
 *   - The mouse's HID++ vendor channel (directly over Bluetooth, or through a Logitech
 *     USB receiver): asks "what are you / where is CHANGE_HOST / which host am I on"
 *     and sends "switch to host N"
 *   - HKCU\Software\FlowSwitch (its settings) and, if Launch at login is on,
 *     one value under HKCU\...\CurrentVersion\Run
 *   - The network only when you click "Check for updates…" (see update.c)
 * No admin rights, no hooks, no drivers, no background network activity.
 */
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <setupapi.h>
#include <hidsdi.h>
#include <hidpi.h>
#include <dbt.h>
#include <wchar.h>
#include <stdlib.h>
#include <string.h>
#include "resource.h"
#include "update.h"
#include "version.h"

#define WM_TRAY          (WM_APP + 1)
#define TIMER_RESCAN     1
#define TIMER_CLEANUP    3
#define ID_UPDATE        1600

#define ID_TOGGLE        1001
#define ID_SWITCHNOW     1002
#define ID_HOST_BASE     1100
#define ID_EDGE_BASE     1200
#define ID_RES_BASE      1300
#define ID_LOGIN         1400
#define ID_QUIT          1500

enum { EDGE_TOP, EDGE_BOTTOM, EDGE_LEFT, EDGE_RIGHT, EDGE_COUNT };
static const wchar_t *EDGE_NAMES[] = { L"Top", L"Bottom", L"Left", L"Right" };
enum { RES_OFF, RES_LIGHT, RES_FIRM, RES_COUNT };
static const wchar_t *RES_NAMES[] = { L"Off (switch on touch)", L"Light", L"Firm" };
static const LONG RES_DISTANCE[] = { 0, 60, 200 };   /* raw mouse counts pushed past the edge */

#define SW_ID      0x0A   /* our HID++ software id; replies tagged with it are ours */
#define DEV_DIRECT 0xFF   /* device index for a directly connected (Bluetooth) device */
                          /* through a USB receiver, devices use index 1-6 */

static const wchar_t *REG_KEY = L"Software\\FlowSwitch";
static const wchar_t *RUN_KEY = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";

/* ---------- state ---------- */
static HINSTANCE g_inst;
static HWND g_hwnd;
static NOTIFYICONDATAW g_nid;
static UINT g_msgTaskbarCreated;
static HANDLE g_single;                   /* single-instance mutex */
static wchar_t g_exePath[MAX_PATH];

static BOOL g_enabled = FALSE;            /* every launch starts off */
static int  g_target = 3, g_edge = EDGE_TOP, g_res = RES_LIGHT;

static HANDLE g_dev = INVALID_HANDLE_VALUE;
static USHORT g_outLen = 20, g_inLen = 20;
static BYTE   g_chIdx;                    /* CHANGE_HOST feature index, 0 = unknown */
static BYTE   g_devIdx = DEV_DIRECT;      /* HID++ device index */
static BOOL   g_viaReceiver;
static DWORD  g_replyMs = 600;            /* how long to wait for an answer */
static int    g_hostCount, g_curHost;
static wchar_t g_devName[64];

static LONG  g_pushed;
static DWORD g_lastPush, g_quietUntil, g_awaySince, g_holdUntil;
static BOOL  g_away, g_awayByEdge, g_holding;

/* After the mouse comes back over the edge, the cursor is held on that edge briefly.
   The Bluetooth reconnect takes about a second, and the movement made during it
   arrives all at once, which otherwise flings the cursor across the screen. */
#define ARRIVAL_HOLD_MS 250

/* ---------- registry ---------- */
static DWORD reg_get(const wchar_t *name, DWORD def) {
    DWORD v, sz = sizeof v;
    return RegGetValueW(HKEY_CURRENT_USER, REG_KEY, name, RRF_RT_REG_DWORD, NULL, &v, &sz) == ERROR_SUCCESS ? v : def;
}
static void reg_set(const wchar_t *name, DWORD v) {
    RegSetKeyValueW(HKEY_CURRENT_USER, REG_KEY, name, REG_DWORD, &v, sizeof v);
}
static BOOL login_enabled(void) {
    return RegGetValueW(HKEY_CURRENT_USER, RUN_KEY, L"FlowSwitch", RRF_RT_REG_SZ, NULL, NULL, NULL) == ERROR_SUCCESS;
}
static void set_login(BOOL on) {
    if (on) {
        wchar_t exe[MAX_PATH], cmd[MAX_PATH + 4];
        GetModuleFileNameW(NULL, exe, MAX_PATH);
        swprintf(cmd, MAX_PATH + 4, L"\"%ls\"", exe);
        RegSetKeyValueW(HKEY_CURRENT_USER, RUN_KEY, L"FlowSwitch", REG_SZ, cmd, (DWORD)((wcslen(cmd) + 1) * sizeof(wchar_t)));
    } else {
        RegDeleteKeyValueW(HKEY_CURRENT_USER, RUN_KEY, L"FlowSwitch");
    }
}

/* ---------- which pointing devices are Logitech ---------- */
/* Parses a VID/PID out of a device path; returns PID if VID is Logitech (046D), else 0. */
static USHORT logi_pid_from_path(const wchar_t *path) {
    wchar_t low[512];
    size_t n = wcslen(path);
    if (n >= 512) n = 511;
    for (size_t i = 0; i < n; i++) low[i] = towlower(path[i]);
    low[n] = 0;
    if (!wcsstr(low, L"vid_046d") && !wcsstr(low, L"vid&02046d") && !wcsstr(low, L"vid&0046d")) return 0;
    const wchar_t *p = wcsstr(low, L"pid_");
    if (!p) p = wcsstr(low, L"pid&");
    if (!p) return 0;
    return (USHORT)wcstoul(p + 4, NULL, 16);
}

static struct { HANDLE h; USHORT pid; } g_rawCache[16];
static int g_rawCacheN;

static USHORT raw_device_pid(HANDLE h) {
    for (int i = 0; i < g_rawCacheN; i++) if (g_rawCache[i].h == h) return g_rawCache[i].pid;
    wchar_t name[512]; UINT sz = 512;
    USHORT pid = 0;
    if (GetRawInputDeviceInfoW(h, RIDI_DEVICENAME, name, &sz) != (UINT)-1) pid = logi_pid_from_path(name);
    if (g_rawCacheN < 16) { g_rawCache[g_rawCacheN].h = h; g_rawCache[g_rawCacheN].pid = pid; g_rawCacheN++; }
    return pid;
}

/* PIDs of Logitech mice currently known to Windows */
static int logi_mouse_pids(USHORT *out, int max) {
    UINT n = 0;
    GetRawInputDeviceList(NULL, &n, sizeof(RAWINPUTDEVICELIST));
    if (!n) return 0;
    RAWINPUTDEVICELIST *list = calloc(n, sizeof *list);
    int k = 0;
    if (list && GetRawInputDeviceList(list, &n, sizeof *list) != (UINT)-1) {
        for (UINT i = 0; i < n && k < max; i++) {
            if (list[i].dwType != RIM_TYPEMOUSE) continue;
            USHORT pid = raw_device_pid(list[i].hDevice);
            if (pid) out[k++] = pid;
        }
    }
    free(list);
    return k;
}

/* ---------- HID++ I/O ---------- */
static void close_mouse(void) {
    if (g_dev != INVALID_HANDLE_VALUE) CloseHandle(g_dev);
    g_dev = INVALID_HANDLE_VALUE;
    g_chIdx = 0;
    g_hostCount = g_curHost = 0;
    g_devIdx = DEV_DIRECT;
    g_viaReceiver = FALSE;
}

static BOOL io_wait(HANDLE h, OVERLAPPED *ov, BOOL started, DWORD timeoutMs, DWORD *done) {
    if (!started && GetLastError() != ERROR_IO_PENDING) return FALSE;
    if (WaitForSingleObject(ov->hEvent, timeoutMs) != WAIT_OBJECT_0) {
        CancelIoEx(h, ov);
        GetOverlappedResult(h, ov, done, TRUE);   /* wait for the cancel to finish */
        return FALSE;
    }
    return GetOverlappedResult(h, ov, done, FALSE);
}

static BOOL write_report(const BYTE *r) {
    BYTE buf[64] = {0};
    memcpy(buf, r, 20);
    OVERLAPPED ov = {0};
    ov.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    DWORD done = 0;
    BOOL ok = io_wait(g_dev, &ov, WriteFile(g_dev, buf, g_outLen, NULL, &ov), 500, &done);
    CloseHandle(ov.hEvent);
    return ok;
}

static BOOL read_report(BYTE *buf, DWORD len, DWORD timeoutMs, DWORD *got) {
    OVERLAPPED ov = {0};
    ov.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    BOOL ok = io_wait(g_dev, &ov, ReadFile(g_dev, buf, len, NULL, &ov), timeoutMs, got);
    CloseHandle(ov.hEvent);
    return ok;
}

/* Sends a HID++ 2.0 request; if reply != NULL waits for the matching answer. */
static BOOL hidpp(BYTE feature, BYTE fn, const BYTE *params, int n, BYTE *reply) {
    if (g_dev == INVALID_HANDLE_VALUE) return FALSE;
    BYTE r[20] = {0};
    r[0] = 0x11; r[1] = g_devIdx; r[2] = feature; r[3] = (BYTE)((fn << 4) | SW_ID);
    if (n > 16) n = 16;
    if (n) memcpy(r + 4, params, n);
    if (!write_report(r)) return FALSE;
    if (!reply) return TRUE;
    DWORD start = GetTickCount();
    while (GetTickCount() - start < g_replyMs) {
        BYTE in[64]; DWORD got = 0;
        if (!read_report(in, g_inLen > 64 ? 64 : g_inLen, g_replyMs - (GetTickCount() - start), &got)) return FALSE;
        if (got < 7 || (in[0] != 0x11 && in[0] != 0x10) || in[1] != g_devIdx) continue;
        if (in[2] == 0xFF && in[3] == feature && (in[4] & 0x0F) == SW_ID) return FALSE;   /* HID++ error */
        if ((in[3] & 0x0F) != SW_ID) continue;
        if (in[2] == feature && (in[3] >> 4) == fn) { memcpy(reply, in, 20); return TRUE; }
    }
    return FALSE;
}

static void query_host_info(void) {
    BYTE rep[20];
    if (g_chIdx && hidpp(g_chIdx, 0, NULL, 0, rep)) {
        g_hostCount = rep[4];
        g_curHost = rep[5] + 1;
    }
}

/* Opens the first Logitech HID collection with this usage page/usage.
   pids: only devices whose PID is one of the Logitech mice Windows knows (NULL = any). */
static BOOL open_collection(USHORT page, USHORT usage, const USHORT *pids, int npids) {
    GUID hidGuid;
    HidD_GetHidGuid(&hidGuid);
    HDEVINFO set = SetupDiGetClassDevsW(&hidGuid, NULL, NULL, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (set == INVALID_HANDLE_VALUE) return FALSE;
    SP_DEVICE_INTERFACE_DATA ifd = { sizeof ifd };
    for (DWORD i = 0; g_dev == INVALID_HANDLE_VALUE && SetupDiEnumDeviceInterfaces(set, NULL, &hidGuid, i, &ifd); i++) {
        DWORD need = 0;
        SetupDiGetDeviceInterfaceDetailW(set, &ifd, NULL, 0, &need, NULL);
        PSP_DEVICE_INTERFACE_DETAIL_DATA_W det = malloc(need);
        if (!det) continue;
        det->cbSize = sizeof *det;
        if (SetupDiGetDeviceInterfaceDetailW(set, &ifd, det, need, NULL, NULL)) {
            /* Look first without read/write access (allowed for every device). */
            HANDLE h = CreateFileW(det->DevicePath, 0, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
            if (h != INVALID_HANDLE_VALUE) {
                HIDD_ATTRIBUTES a = { sizeof a };
                PHIDP_PREPARSED_DATA pp;
                HIDP_CAPS caps = {0};
                BOOL match = FALSE;
                if (HidD_GetAttributes(h, &a) && a.VendorID == 0x046D && HidD_GetPreparsedData(h, &pp)) {
                    HidP_GetCaps(pp, &caps);
                    HidD_FreePreparsedData(pp);
                    if (caps.UsagePage == page && caps.Usage == usage) {
                        if (!pids) match = TRUE;
                        else for (int k = 0; k < npids; k++) if (pids[k] == a.ProductID) match = TRUE;
                    }
                }
                CloseHandle(h);
                if (match) {
                    g_dev = CreateFileW(det->DevicePath, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                        NULL, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, NULL);
                    if (g_dev != INVALID_HANDLE_VALUE) {
                        g_outLen = caps.OutputReportByteLength ? caps.OutputReportByteLength : 20;
                        g_inLen = caps.InputReportByteLength ? caps.InputReportByteLength : 20;
                    }
                }
            }
        }
        free(det);
    }
    SetupDiDestroyDeviceInfoList(set);
    return g_dev != INVALID_HANDLE_VALUE;
}

/* Feature index of a HID++ 2.0 feature on the current device index, 0 if missing. */
static BYTE feature_index(BYTE hi, BYTE lo) {
    BYTE rep[20], params[2] = { hi, lo };
    return hidpp(0x00, 0, params, 2, rep) ? rep[4] : 0;
}

/* Reads the device's own name (feature 0x0005) into g_devName; FALSE if it has none. */
static BOOL read_device_name(BYTE nameIdx) {
    BYTE rep[20];
    if (!nameIdx || !hidpp(nameIdx, 0, NULL, 0, rep)) return FALSE;
    int len = rep[4], got = 0;
    char name[64];
    if (len <= 0 || len > 63) return FALSE;
    while (got < len) {
        BYTE off = (BYTE)got;
        if (!hidpp(nameIdx, 1, &off, 1, rep)) return FALSE;
        for (int k = 0; k < 16 && got < len; k++) name[got++] = (char)rep[4 + k];
    }
    name[got] = 0;
    MultiByteToWideChar(CP_UTF8, 0, name, -1, g_devName, 64);
    return TRUE;
}

/* With a USB receiver open: finds which paired slot is a mouse with CHANGE_HOST. */
static BOOL find_receiver_mouse(void) {
    for (BYTE idx = 1; idx <= 6; idx++) {
        g_devIdx = idx;
        BYTE ch = feature_index(0x18, 0x14);              /* fails fast-ish for empty / sleeping slots */
        if (!ch) continue;
        BYTE nameIdx = feature_index(0x00, 0x05), rep[20];
        /* Skip keyboards etc. on the same receiver: device type 3 mouse, 4 trackpad, 5 trackball */
        if (nameIdx && hidpp(nameIdx, 2, NULL, 0, rep) && (rep[4] < 3 || rep[4] > 5)) continue;
        if (!read_device_name(nameIdx)) wcscpy(g_devName, L"Mouse");
        g_chIdx = ch;
        return TRUE;
    }
    g_devIdx = DEV_DIRECT;
    return FALSE;
}

/* Finds the mouse: first directly over Bluetooth (HID++ collection FF43/0202),
   then through a Logitech USB receiver (Bolt/Unifying, collection FF00/0002). */
static BOOL open_mouse(void) {
    close_mouse();
    USHORT pids[8];
    int npids = logi_mouse_pids(pids, 8);
    if (!npids) return FALSE;

    g_replyMs = 600;
    if (open_collection(0xFF43, 0x0202, pids, npids)) {
        if (!HidD_GetProductString(g_dev, g_devName, sizeof g_devName)) wcscpy(g_devName, L"Mouse");
        g_chIdx = feature_index(0x18, 0x14);              /* root.getFeature(CHANGE_HOST = 0x1814) */
        if (g_chIdx) { query_host_info(); return TRUE; }
        close_mouse();
    }

    /* Receivers only answer for slots that hold a connected device, so keep waits short. */
    g_replyMs = 250;
    if (open_collection(0xFF00, 0x0002, NULL, 0)) {
        g_viaReceiver = TRUE;
        if (find_receiver_mouse()) { g_replyMs = 600; query_host_info(); return TRUE; }
        close_mouse();
    }
    g_replyMs = 600;
    return FALSE;
}

static BOOL mouse_ready(void) { return g_dev != INVALID_HANDLE_VALUE && g_chIdx; }

/* Keeps a working connection if it still answers; otherwise reopens the mouse. */
static BOOL ensure_mouse(void) {
    if (mouse_ready()) {
        int before = g_curHost;
        g_curHost = 0;
        query_host_info();
        if (g_curHost) return TRUE;
        g_curHost = before;
    }
    return open_mouse();
}

/* Bluetooth needs a moment after the mouse arrives, so a failed attempt is retried a few times. */
static BOOL g_rescanPending;
static int  g_retries;

static void schedule_rescan(UINT ms) {
    if (g_rescanPending) return;
    g_rescanPending = TRUE;
    SetTimer(g_hwnd, TIMER_RESCAN, ms, NULL);
}

static BOOL switch_to(int host) {
    if (host < 1 || host == g_curHost) return FALSE;
    BYTE p = (BYTE)(host - 1);
    if (!mouse_ready() && !open_mouse()) return FALSE;
    if (!hidpp(g_chIdx, 1, &p, 1, NULL) &&
        !(open_mouse() && hidpp(g_chIdx, 1, &p, 1, NULL)))   /* handle went stale: reopen once */
        return FALSE;
    g_curHost = host;   /* a USB receiver stays plugged in, so remember where the mouse went */
    return TRUE;
}

/* ---------- tray ---------- */
static BOOL taskbar_is_light(void) {
    DWORD v = 0, sz = sizeof v;
    RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                 L"SystemUsesLightTheme", RRF_RT_REG_DWORD, NULL, &v, &sz);
    return v != 0;
}

static void status_line(wchar_t *buf, int n) {
    if (g_dev == INVALID_HANDLE_VALUE) swprintf(buf, n, L"Mouse not connected to this PC");
    else if (!g_chIdx) swprintf(buf, n, L"Connecting to %ls…", g_devName);
    else swprintf(buf, n, L"%ls%ls · channel %d of %d", g_devName,
                  g_viaReceiver ? L" (USB receiver)" : L"", g_curHost, g_hostCount);
}

static void update_tray(DWORD msg) {
    BOOL light = taskbar_is_light();
    int id;
    if (!g_enabled) id = light ? IDI_OFF_LIGHT : IDI_OFF_DARK;
    else if (!mouse_ready()) id = light ? IDI_WARN_LIGHT : IDI_WARN_DARK;
    else id = light ? IDI_ON_LIGHT : IDI_ON_DARK;
    int sz = GetSystemMetrics(SM_CXSMICON);
    if (g_nid.hIcon) DestroyIcon(g_nid.hIcon);
    g_nid.hIcon = (HICON)LoadImageW(g_inst, MAKEINTRESOURCEW(id), IMAGE_ICON, sz, sz, 0);
    wchar_t st[96];
    status_line(st, 96);
    swprintf(g_nid.szTip, 128, L"FlowSwitch: %ls\n%ls", g_enabled ? L"On" : L"Off", st);
    Shell_NotifyIconW(msg, &g_nid);
}

static void add_tray(void) {
    g_nid.cbSize = sizeof g_nid;
    g_nid.hWnd = g_hwnd;
    g_nid.uID = 1;
    g_nid.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE;
    g_nid.uCallbackMessage = WM_TRAY;
    update_tray(NIM_ADD);
}

static void show_menu(void) {
    HMENU m = CreatePopupMenu(), hosts = CreatePopupMenu(), edges = CreatePopupMenu(), res = CreatePopupMenu();
    wchar_t st[96], t[64];
    status_line(st, 96);
    AppendMenuW(m, MF_STRING | MF_GRAYED, 0, st);
    AppendMenuW(m, MF_SEPARATOR, 0, NULL);
    AppendMenuW(m, MF_STRING | (g_enabled ? MF_CHECKED : 0), ID_TOGGLE, L"Edge switching");
    swprintf(t, 64, L"Switch to channel %d now", g_target);
    AppendMenuW(m, MF_STRING | (g_target != g_curHost ? 0 : MF_GRAYED), ID_SWITCHNOW, t);
    AppendMenuW(m, MF_SEPARATOR, 0, NULL);

    int maxHost = g_hostCount > 3 ? g_hostCount : 3;
    for (int h = 1; h <= maxHost; h++) {
        swprintf(t, 64, h == g_curHost ? L"Channel %d (this PC)" : L"Channel %d", h);
        AppendMenuW(hosts, MF_STRING | (h == g_target ? MF_CHECKED : 0) | (h == g_curHost ? MF_GRAYED : 0), ID_HOST_BASE + h, t);
    }
    AppendMenuW(m, MF_POPUP, (UINT_PTR)hosts, L"Send mouse to");
    for (int e = 0; e < EDGE_COUNT; e++)
        AppendMenuW(edges, MF_STRING | (e == g_edge ? MF_CHECKED : 0), ID_EDGE_BASE + e, EDGE_NAMES[e]);
    AppendMenuW(m, MF_POPUP, (UINT_PTR)edges, L"Screen edge");
    for (int r = 0; r < RES_COUNT; r++)
        AppendMenuW(res, MF_STRING | (r == g_res ? MF_CHECKED : 0), ID_RES_BASE + r, RES_NAMES[r]);
    AppendMenuW(m, MF_POPUP, (UINT_PTR)res, L"Edge resistance");
    AppendMenuW(m, MF_STRING | (login_enabled() ? MF_CHECKED : 0), ID_LOGIN, L"Launch at login");
    AppendMenuW(m, MF_SEPARATOR, 0, NULL);
    AppendMenuW(m, MF_STRING | MF_GRAYED, 0, L"FlowSwitch " FS_VERSION_W);
    AppendMenuW(m, MF_STRING | (update_in_progress() ? MF_GRAYED : 0), ID_UPDATE,
                update_in_progress() ? L"Checking for updates…" : L"Check for updates…");
    AppendMenuW(m, MF_STRING, ID_QUIT, L"Quit FlowSwitch");

    POINT p;
    GetCursorPos(&p);
    SetForegroundWindow(g_hwnd);
    TrackPopupMenu(m, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, p.x, p.y, 0, g_hwnd, NULL);
    PostMessageW(g_hwnd, WM_NULL, 0, 0);
    DestroyMenu(m);   /* also destroys the submenus */
}

/* ---------- edge detection ---------- */
static BOOL at_outer_edge(void) {
    POINT p;
    if (!GetCursorPos(&p)) return FALSE;
    MONITORINFO mi = { sizeof mi };
    if (!GetMonitorInfoW(MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST), &mi)) return FALSE;
    RECT r = mi.rcMonitor;
    POINT beyond = p;
    switch (g_edge) {
    case EDGE_TOP:    if (p.y > r.top + 1) return FALSE;        beyond.y = r.top - 3; break;
    case EDGE_BOTTOM: if (p.y < r.bottom - 2) return FALSE;     beyond.y = r.bottom + 2; break;
    case EDGE_LEFT:   if (p.x > r.left + 1) return FALSE;       beyond.x = r.left - 3; break;
    default:          if (p.x < r.right - 2) return FALSE;      beyond.x = r.right + 2; break;
    }
    /* another display continuing past this edge means it is not an outer edge */
    return MonitorFromPoint(beyond, MONITOR_DEFAULTTONULL) == NULL;
}

/* Puts the cursor back on the switching edge of the display it is on (other axis kept). */
static void pin_to_edge(void) {
    POINT p;
    if (!GetCursorPos(&p)) return;
    MONITORINFO mi = { sizeof mi };
    if (!GetMonitorInfoW(MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST), &mi)) return;
    RECT r = mi.rcMonitor;
    switch (g_edge) {
    case EDGE_TOP:    p.y = r.top;        break;
    case EDGE_BOTTOM: p.y = r.bottom - 1; break;
    case EDGE_LEFT:   p.x = r.left;       break;
    default:          p.x = r.right - 1;  break;
    }
    SetCursorPos(p.x, p.y);
}

static void do_switch(BOOL byEdge) {
    DWORD now = GetTickCount();
    if (switch_to(g_target)) {
        g_away = TRUE;
        g_awayByEdge = byEdge;
        g_awaySince = now;
        g_quietUntil = now + 1500;
    }
    update_tray(NIM_MODIFY);
}

static void on_mouse_move(LONG dx, LONG dy) {
    DWORD now = GetTickCount();
    if (g_away) {
        /* Movement from the Logitech mouse means it has come back to this PC. */
        if (now - g_awaySince > 700) {
            g_away = FALSE;
            g_quietUntil = now + 600;
            g_retries = 0;
            schedule_rescan(300);
            if (g_awayByEdge) { g_holding = TRUE; g_holdUntil = now + ARRIVAL_HOLD_MS; pin_to_edge(); }
        }
        return;
    }
    if (g_holding) {
        if ((LONG)(now - g_holdUntil) < 0) { pin_to_edge(); return; }
        g_holding = FALSE;
    }
    /* Movement from the Logitech mouse proves it is connected: reconnect if we lost it. */
    if (!mouse_ready()) { g_pushed = 0; schedule_rescan(200); return; }
    if (!g_enabled || g_curHost == g_target || (LONG)(now - g_quietUntil) < 0) { g_pushed = 0; return; }

    LONG push = g_edge == EDGE_TOP ? -dy : g_edge == EDGE_BOTTOM ? dy : g_edge == EDGE_LEFT ? -dx : dx;
    if (push <= 0 || !at_outer_edge()) { g_pushed = 0; return; }
    if (now - g_lastPush > 300) g_pushed = 0;       /* pushes must be continuous */
    g_lastPush = now;
    g_pushed += push;
    if (g_pushed >= RES_DISTANCE[g_res]) {
        g_pushed = 0;
        do_switch(TRUE);
    }
}

/* ---------- window ---------- */
static LRESULT CALLBACK wndproc(HWND h, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_INPUT: {
        RAWINPUT ri;
        UINT sz = sizeof ri;
        if (GetRawInputData((HRAWINPUT)lp, RID_INPUT, &ri, &sz, sizeof(RAWINPUTHEADER)) != (UINT)-1 &&
            ri.header.dwType == RIM_TYPEMOUSE && !(ri.data.mouse.usFlags & MOUSE_MOVE_ABSOLUTE) &&
            (ri.data.mouse.lLastX || ri.data.mouse.lLastY) &&
            raw_device_pid(ri.header.hDevice))                   /* ignore touchpads and other mice */
            on_mouse_move(ri.data.mouse.lLastX, ri.data.mouse.lLastY);
        return DefWindowProcW(h, msg, wp, lp);
    }
    case WM_TRAY:
        if (LOWORD(lp) == WM_LBUTTONUP) {
            g_enabled = !g_enabled;
            if (g_enabled && !mouse_ready()) open_mouse();
            update_tray(NIM_MODIFY);
        } else if (LOWORD(lp) == WM_RBUTTONUP) {
            if (!mouse_ready()) { open_mouse(); update_tray(NIM_MODIFY); }
            show_menu();
        }
        return 0;
    case WM_COMMAND: {
        int id = LOWORD(wp);
        if (id == ID_TOGGLE) g_enabled = !g_enabled;
        else if (id == ID_SWITCHNOW) do_switch(FALSE);
        else if (id == ID_LOGIN) set_login(!login_enabled());
        else if (id == ID_UPDATE) update_start(h);         /* the only place the network is used */
        else if (id == ID_QUIT) { DestroyWindow(h); return 0; }
        else if (id > ID_HOST_BASE && id <= ID_HOST_BASE + 6) reg_set(L"TargetHost", (DWORD)(g_target = id - ID_HOST_BASE));
        else if (id >= ID_EDGE_BASE && id < ID_EDGE_BASE + EDGE_COUNT) reg_set(L"Edge", (DWORD)(g_edge = id - ID_EDGE_BASE));
        else if (id >= ID_RES_BASE && id < ID_RES_BASE + RES_COUNT) reg_set(L"Resistance", (DWORD)(g_res = id - ID_RES_BASE));
        update_tray(NIM_MODIFY);
        return 0;
    }
    case WM_DEVICECHANGE:
        if (wp == DBT_DEVICEARRIVAL || wp == DBT_DEVICEREMOVECOMPLETE) {
            g_rawCacheN = 0;                                   /* device handles may have changed */
            g_retries = 0;
            schedule_rescan(1500);                             /* let bursts of events settle */
        }
        return TRUE;
    case WM_APP_RESTART: {
        /* A verified update has replaced the exe: start the new one and quit. */
        Shell_NotifyIconW(NIM_DELETE, &g_nid);
        close_mouse();
        if (g_single) { CloseHandle(g_single); g_single = NULL; }   /* let the new instance start */
        STARTUPINFOW si = { sizeof si };
        PROCESS_INFORMATION pi;
        if (CreateProcessW(g_exePath, NULL, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) {
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
        DestroyWindow(h);
        return 0;
    }
    case WM_TIMER:
        KillTimer(h, wp);
        if (wp == TIMER_CLEANUP) { update_cleanup_old(); return 0; }
        if (wp == TIMER_RESCAN) {
            g_rescanPending = FALSE;
            if (ensure_mouse()) g_retries = 0;
            else if (g_retries < 5) { g_retries++; schedule_rescan(2000); }
        }
        update_tray(NIM_MODIFY);
        return 0;
    case WM_SETTINGCHANGE:
        update_tray(NIM_MODIFY);                              /* light/dark taskbar change */
        return 0;
    case WM_DESTROY:
        Shell_NotifyIconW(NIM_DELETE, &g_nid);
        close_mouse();
        PostQuitMessage(0);
        return 0;
    }
    if (msg == g_msgTaskbarCreated) { add_tray(); return 0; }  /* Explorer restarted */
    return DefWindowProcW(h, msg, wp, lp);
}

int WINAPI wWinMain(HINSTANCE inst, HINSTANCE prev, PWSTR cmd, int show) {
    (void)prev; (void)cmd; (void)show;
    g_single = CreateMutexW(NULL, TRUE, L"Local\\FlowSwitchSingleInstance");
    if (GetLastError() == ERROR_ALREADY_EXISTS) return 0;
    GetModuleFileNameW(NULL, g_exePath, MAX_PATH);   /* before any update renames the running file */

    g_inst = inst;
    g_target = (int)reg_get(L"TargetHost", 3);
    g_edge = (int)reg_get(L"Edge", EDGE_TOP) % EDGE_COUNT;
    g_res = (int)reg_get(L"Resistance", RES_LIGHT) % RES_COUNT;
    if (!reg_get(L"LoginConfigured", 0)) { set_login(TRUE); reg_set(L"LoginConfigured", 1); }
    else if (login_enabled()) set_login(TRUE);                /* keep the path current if the exe moved */

    WNDCLASSW wc = {0};
    wc.lpfnWndProc = wndproc;
    wc.hInstance = inst;
    wc.lpszClassName = L"FlowSwitchWnd";
    wc.hIcon = LoadIconW(inst, MAKEINTRESOURCEW(IDI_APP));
    RegisterClassW(&wc);
    /* Hidden (never shown) top-level window: receives raw input, tray and device messages. */
    g_hwnd = CreateWindowExW(WS_EX_TOOLWINDOW, wc.lpszClassName, L"FlowSwitch", WS_POPUP, 0, 0, 0, 0, NULL, NULL, inst, NULL);
    g_msgTaskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");

    RAWINPUTDEVICE rid = { 0x01, 0x02, RIDEV_INPUTSINK, g_hwnd };   /* generic desktop / mouse */
    RegisterRawInputDevices(&rid, 1, sizeof rid);

    DEV_BROADCAST_DEVICEINTERFACE_W filter = { sizeof filter, DBT_DEVTYP_DEVICEINTERFACE };
    HidD_GetHidGuid(&filter.dbcc_classguid);
    RegisterDeviceNotificationW(g_hwnd, &filter, DEVICE_NOTIFY_WINDOW_HANDLE);

    open_mouse();
    add_tray();
    update_cleanup_old();                          /* remove the previous version after an update */
    SetTimer(g_hwnd, TIMER_CLEANUP, 5000, NULL);   /* again, in case it was still shutting down */
    g_quietUntil = GetTickCount();                 /* tick counts are compared as signed differences */

    MSG m;
    while (GetMessageW(&m, NULL, 0, 0) > 0) {
        TranslateMessage(&m);
        DispatchMessageW(&m);
    }
    if (g_single) CloseHandle(g_single);
    return 0;
}
