/*
 * "Check for updates…" for FlowSwitch on Windows.
 * Network is used only here, and only when the user clicks the menu item.
 *
 * Flow: ask GitHub for the latest release -> if newer, show its notes and ask ->
 * download the exe and SHA256SUMS.txt -> verify the SHA-256 -> rename the running
 * exe to "<exe>.old", write the new one in its place -> ask the main window to restart.
 * Uses only WinHTTP and BCrypt, both part of Windows.
 */
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winhttp.h>
#include <bcrypt.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include "update.h"
#include "version.h"

#define REPO_API L"https://api.github.com/repos/suhasrao24/FlowSwitch/releases/latest"
#define EXE_SUFFIX "-windows-x64.exe"
#define MAX_DOWNLOAD (32u * 1024 * 1024)

static volatile LONG g_busy;
static HWND g_notify;

typedef struct { char *data; size_t len; } Buf;

/* ---------- HTTP (HTTPS only, follows GitHub's redirect to its download host) ---------- */
static BOOL http_get(const wchar_t *url, BOOL api, Buf *out, DWORD *status) {
    out->data = NULL; out->len = 0; *status = 0;
    wchar_t host[256], path[4096], extra[2048];
    URL_COMPONENTS uc = {0};
    uc.dwStructSize = sizeof uc;
    uc.lpszHostName = host;  uc.dwHostNameLength = 256;
    uc.lpszUrlPath = path;   uc.dwUrlPathLength = 4096;
    uc.lpszExtraInfo = extra; uc.dwExtraInfoLength = 2048;
    if (!WinHttpCrackUrl(url, 0, 0, &uc) || uc.nScheme != INTERNET_SCHEME_HTTPS) return FALSE;
    if (wcslen(path) + wcslen(extra) < 4096) wcscat(path, extra);

    BOOL ok = FALSE;
    HINTERNET s = WinHttpOpen(L"FlowSwitch-updater/" FS_VERSION_W, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                              WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    HINTERNET c = s ? WinHttpConnect(s, host, uc.nPort, 0) : NULL;
    HINTERNET r = c ? WinHttpOpenRequest(c, L"GET", path, NULL, WINHTTP_NO_REFERER,
                                         WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE) : NULL;
    if (r) {
        DWORD tmo = 20000;
        WinHttpSetOption(r, WINHTTP_OPTION_RECEIVE_TIMEOUT, &tmo, sizeof tmo);
        if (api) WinHttpAddRequestHeaders(r, L"Accept: application/vnd.github+json\r\nCache-Control: no-cache",
                                          (DWORD)-1L, WINHTTP_ADDREQ_FLAG_ADD);
        if (WinHttpSendRequest(r, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
            WinHttpReceiveResponse(r, NULL)) {
            DWORD sz = sizeof *status;
            WinHttpQueryHeaders(r, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                WINHTTP_HEADER_NAME_BY_INDEX, status, &sz, WINHTTP_NO_HEADER_INDEX);
            ok = TRUE;
            for (;;) {
                DWORD avail = 0, got = 0;
                if (!WinHttpQueryDataAvailable(r, &avail)) { ok = FALSE; break; }
                if (!avail) break;
                if (out->len + avail > MAX_DOWNLOAD) { ok = FALSE; break; }
                char *p = realloc(out->data, out->len + avail + 1);
                if (!p) { ok = FALSE; break; }
                out->data = p;
                if (!WinHttpReadData(r, out->data + out->len, avail, &got)) { ok = FALSE; break; }
                out->len += got;
            }
            if (out->data) out->data[out->len] = 0;
        }
    }
    if (r) WinHttpCloseHandle(r);
    if (c) WinHttpCloseHandle(c);
    if (s) WinHttpCloseHandle(s);
    if (!ok) { free(out->data); out->data = NULL; out->len = 0; }
    return ok;
}

/* ---------- minimal JSON string extraction (GitHub's response is well-formed) ---------- */
static void put_utf8(char **o, unsigned cp) {
    char *p = *o;
    if (cp < 0x80) *p++ = (char)cp;
    else if (cp < 0x800) { *p++ = (char)(0xC0 | (cp >> 6)); *p++ = (char)(0x80 | (cp & 0x3F)); }
    else { *p++ = (char)(0xE0 | (cp >> 12)); *p++ = (char)(0x80 | ((cp >> 6) & 0x3F)); *p++ = (char)(0x80 | (cp & 0x3F)); }
    *o = p;
}

/* Reads the JSON string starting at the opening quote *s; returns a malloc'd UTF-8 copy. */
static char *json_read_string(const char *s, const char **end) {
    if (*s != '"') return NULL;
    s++;
    char *out = malloc(strlen(s) + 1), *o = out;
    if (!out) return NULL;
    while (*s && *s != '"') {
        if (*s != '\\') { *o++ = *s++; continue; }
        s++;
        switch (*s) {
        case 'n': *o++ = '\n'; s++; break;
        case 'r': s++; break;
        case 't': *o++ = '\t'; s++; break;
        case 'b': case 'f': s++; break;
        case 'u': {
            unsigned cp = 0;
            for (int i = 1; i <= 4 && s[i]; i++) {
                char h = s[i];
                cp = cp * 16 + (unsigned)(h >= '0' && h <= '9' ? h - '0' : (h | 32) - 'a' + 10);
            }
            put_utf8(&o, (cp >= 0xD800 && cp <= 0xDFFF) ? '?' : cp);
            s += 5;
            break;
        }
        default: if (*s) *o++ = *s++; break;   /* \" \\ \/ */
        }
    }
    *o = 0;
    if (end) *end = *s ? s + 1 : s;
    return out;
}

/* Value of the first  "key": "..."  at or after `from`. */
static char *json_find(const char *from, const char *key, const char **after) {
    char pat[64];
    snprintf(pat, sizeof pat, "\"%s\"", key);
    for (const char *p = strstr(from, pat); p; p = strstr(p + 1, pat)) {
        const char *q = p + strlen(pat);
        while (*q == ' ' || *q == '\t' || *q == '\n' || *q == '\r') q++;
        if (*q != ':') continue;
        q++;
        while (*q == ' ' || *q == '\t' || *q == '\n' || *q == '\r') q++;
        if (*q == '"') return json_read_string(q, after);
    }
    return NULL;
}

/* browser_download_url of the first asset whose URL ends with `suffix`. */
static char *json_asset_url(const char *json, const char *suffix) {
    const char *p = json, *next;
    char *u;
    while ((u = json_find(p, "browser_download_url", &next))) {
        size_t n = strlen(u), m = strlen(suffix);
        if (n >= m && strcmp(u + n - m, suffix) == 0) return u;
        free(u);
        p = next;
    }
    return NULL;
}

/* ---------- helpers ---------- */
static void parse_version(const char *v, int out[3]) {
    out[0] = out[1] = out[2] = 0;
    if (*v == 'v' || *v == 'V') v++;
    for (int i = 0; i < 3 && *v; i++) {
        out[i] = atoi(v);
        while (*v && *v != '.') v++;
        if (*v == '.') v++;
    }
}
static BOOL is_newer(const char *a, const char *b) {
    int x[3], y[3];
    parse_version(a, x); parse_version(b, y);
    for (int i = 0; i < 3; i++) if (x[i] != y[i]) return x[i] > y[i];
    return FALSE;
}

static BOOL sha256_hex(const BYTE *d, DWORD n, char out[65]) {
    BCRYPT_ALG_HANDLE alg = NULL;
    BCRYPT_HASH_HANDLE h = NULL;
    BYTE hash[32];
    BOOL ok = BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, NULL, 0) == 0 &&
              BCryptCreateHash(alg, &h, NULL, 0, NULL, 0, 0) == 0 &&
              BCryptHashData(h, (PUCHAR)d, n, 0) == 0 &&
              BCryptFinishHash(h, hash, sizeof hash, 0) == 0;
    if (h) BCryptDestroyHash(h);
    if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    if (ok) for (int i = 0; i < 32; i++) snprintf(out + i * 2, 3, "%02x", hash[i]);
    return ok;
}

/* Finds "<64 hex>  <name>" in SHA256SUMS.txt */
static BOOL expected_hash(const char *sums, const char *name, char out[65]) {
    for (const char *line = sums; line && *line; ) {
        const char *eol = strchr(line, '\n');
        size_t len = eol ? (size_t)(eol - line) : strlen(line);
        if (len > 66) {
            const char *fname = line + 64;
            while (*fname == ' ' || *fname == '*') fname++;
            size_t flen = len - (size_t)(fname - line);
            while (flen && (fname[flen - 1] == '\r' || fname[flen - 1] == ' ')) flen--;
            if (flen == strlen(name) && strncmp(fname, name, flen) == 0) {
                for (int i = 0; i < 64; i++) out[i] = (char)(line[i] | 32);
                out[64] = 0;
                return TRUE;
            }
        }
        line = eol ? eol + 1 : NULL;
    }
    return FALSE;
}

static void box(const wchar_t *text, UINT icon) {
    MessageBoxW(NULL, text, L"FlowSwitch", MB_OK | icon | MB_SETFOREGROUND | MB_TOPMOST);
}

/* Turns the release notes' Markdown into plain text for a message box (in place):
   "### Added" -> "Added:", "- item" -> "• item", wrapped lines joined, ** and ` removed. */
static void notes_to_plain(char *s) {
    char *out = s, *line = s;
    int blank = 1;                                   /* suppress leading / repeated blank lines */
    while (*line) {
        char *end = strchr(line, '\n');
        size_t n = end ? (size_t)(end - line) : strlen(line);
        char *next = end ? end + 1 : line + n;
        while (n && (line[n - 1] == '\r' || line[n - 1] == ' ')) n--;
        size_t ind = 0;
        while (ind < n && line[ind] == ' ') ind++;
        const char *t = line + ind;
        size_t tn = n - ind;
        if (tn == 0) {
            if (!blank) *out++ = '\n';
            blank = 1;
        } else {
            int heading = 0, bullet = 0;
            while (tn && *t == '#') { t++; tn--; heading = 1; }
            if (heading) while (tn && *t == ' ') { t++; tn--; }
            if (!heading && tn >= 2 && (t[0] == '-' || t[0] == '*') && t[1] == ' ') { t += 2; tn -= 2; bullet = 1; }
            if (!heading && !bullet && ind >= 2 && out > s && out[-1] == '\n') {
                out[-1] = ' ';                       /* continuation of a wrapped line */
            } else {
                if (heading && !blank) *out++ = '\n';
                if (bullet) {
                    if (ind >= 2) { memcpy(out, "    ", 4); out += 4; }
                    memcpy(out, "\xE2\x80\xA2 ", 4); out += 4;   /* "• " in UTF-8 */
                }
            }
            for (size_t k = 0; k < tn; k++) {
                if (t[k] == '`') continue;
                if (t[k] == '*' && k + 1 < tn && t[k + 1] == '*') { k++; continue; }
                *out++ = t[k];
            }
            if (heading) *out++ = ':';
            *out++ = '\n';
            blank = 0;
        }
        line = next;
    }
    while (out > s && out[-1] == '\n') out--;
    *out = 0;
}

static wchar_t *to_wide(const char *s) {
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
    wchar_t *w = malloc((size_t)(n ? n : 1) * sizeof(wchar_t));
    if (w) { if (!n) w[0] = 0; else MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n); }
    return w;
}

/* ---------- the update itself ---------- */
static DWORD WINAPI update_thread(LPVOID unused) {
    (void)unused;
    Buf api = {0}, exe = {0}, sums = {0};
    char *tag = NULL, *body = NULL, *exeUrl = NULL, *sumsUrl = NULL;
    wchar_t msg[4096];
    DWORD status;

    /* The query string makes GitHub's cache return the current answer, not one up to a minute old. */
    wchar_t apiUrl[256];
    swprintf(apiUrl, 256, REPO_API L"?t=%lu", (unsigned long)GetTickCount());
    if (!http_get(apiUrl, TRUE, &api, &status) || status != 200) {
        swprintf(msg, 4096, L"Couldn't reach GitHub to check for updates (status %lu).", status);
        box(msg, MB_ICONWARNING);
        goto done;
    }
    tag = json_find(api.data, "tag_name", NULL);
    if (!tag) { box(L"GitHub's answer didn't contain a version.", MB_ICONWARNING); goto done; }
    if (!is_newer(tag, FS_VERSION)) {
        box(L"You're up to date (FlowSwitch " FS_VERSION_W L").", MB_ICONINFORMATION);
        goto done;
    }
    exeUrl = json_asset_url(api.data, EXE_SUFFIX);
    sumsUrl = json_asset_url(api.data, "/SHA256SUMS.txt");
    if (!exeUrl || !sumsUrl) { box(L"The latest release has no Windows download.", MB_ICONWARNING); goto done; }

    /* Ask, showing the release notes */
    body = json_find(api.data, "body", NULL);
    if (body) notes_to_plain(body);
    if (body && strlen(body) > 1500) strcpy(body + 1497, "...");
    wchar_t *wtag = to_wide(tag), *wbody = to_wide(body ? body : "");
    swprintf(msg, 4096, L"FlowSwitch %ls is available (you have " FS_VERSION_W L").\n\n%ls\n\nInstall and restart now?",
             wtag ? wtag : L"", wbody ? wbody : L"");
    free(wtag); free(wbody);
    if (MessageBoxW(NULL, msg, L"FlowSwitch update", MB_YESNO | MB_ICONQUESTION | MB_SETFOREGROUND | MB_TOPMOST) != IDYES)
        goto done;

    /* Download and verify */
    wchar_t *wExeUrl = to_wide(exeUrl), *wSumsUrl = to_wide(sumsUrl);
    BOOL got = wExeUrl && wSumsUrl &&
               http_get(wExeUrl, FALSE, &exe, &status) && status == 200 &&
               http_get(wSumsUrl, FALSE, &sums, &status) && status == 200;
    free(wExeUrl); free(wSumsUrl);
    if (!got) { box(L"The download failed. Nothing was changed.", MB_ICONWARNING); goto done; }

    const char *name = strrchr(exeUrl, '/') ? strrchr(exeUrl, '/') + 1 : exeUrl;
    char want[65], have[65];
    if (!expected_hash(sums.data, name, want) || !sha256_hex((BYTE *)exe.data, (DWORD)exe.len, have) ||
        strcmp(want, have) != 0 || exe.len < 4096 || exe.data[0] != 'M' || exe.data[1] != 'Z') {
        box(L"The download didn't match its published SHA-256 hash, so it was discarded. Nothing was changed.", MB_ICONERROR);
        goto done;
    }

    /* Replace: running exe -> <exe>.old, new bytes -> <exe> */
    wchar_t path[MAX_PATH], old[MAX_PATH + 8];
    GetModuleFileNameW(NULL, path, MAX_PATH);
    swprintf(old, MAX_PATH + 8, L"%ls.old", path);
    DeleteFileW(old);
    if (!MoveFileExW(path, old, MOVEFILE_REPLACE_EXISTING)) {
        box(L"Couldn't replace FlowSwitch.exe (is the folder read-only?). Nothing was changed.", MB_ICONERROR);
        goto done;
    }
    HANDLE f = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD written = 0;
    BOOL wrote = f != INVALID_HANDLE_VALUE && WriteFile(f, exe.data, (DWORD)exe.len, &written, NULL) && written == exe.len;
    if (f != INVALID_HANDLE_VALUE) CloseHandle(f);
    if (!wrote) {
        DeleteFileW(path);
        MoveFileExW(old, path, MOVEFILE_REPLACE_EXISTING);   /* put the old version back */
        box(L"Couldn't write the new version. The current version was kept.", MB_ICONERROR);
        goto done;
    }
    PostMessageW(g_notify, WM_APP_RESTART, 0, 0);

done:
    free(api.data); free(exe.data); free(sums.data);
    free(tag); free(body); free(exeUrl); free(sumsUrl);
    InterlockedExchange(&g_busy, 0);
    return 0;
}

void update_start(HWND notify) {
    if (InterlockedCompareExchange(&g_busy, 1, 0) != 0) return;
    g_notify = notify;
    HANDLE t = CreateThread(NULL, 0, update_thread, NULL, 0, NULL);
    if (t) CloseHandle(t);
    else InterlockedExchange(&g_busy, 0);
}

BOOL update_in_progress(void) { return g_busy != 0; }

void update_cleanup_old(void) {
    wchar_t path[MAX_PATH], old[MAX_PATH + 8];
    GetModuleFileNameW(NULL, path, MAX_PATH);
    swprintf(old, MAX_PATH + 8, L"%ls.old", path);
    DeleteFileW(old);
}
