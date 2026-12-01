#pragma once
#include <windows.h>

/* Posted to the main window when a verified update has replaced the exe. */
#define WM_APP_RESTART (WM_APP + 2)

/* Runs "Check for updates" on a background thread (ignored if one is already running). */
void update_start(HWND notify);
BOOL update_in_progress(void);
/* Deletes the previous version left behind as "<exe>.old" after an update. */
void update_cleanup_old(void);
