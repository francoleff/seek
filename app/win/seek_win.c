/* Seek C ABI on Win32. Blood calls these; WebView2 and the chrome live beside them. */
#include "seek_internal.h"
#include "seek_shield.h"

#include <commctrl.h>
#include <objbase.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

SeekUi g_ui;
int g_kind = SEEK_IDLE;
int g_flag = 0;
int g_quit = 0;
int g_started = 0;
int g_smoke = 0;
int64_t g_id = 0;
char g_text[4096];
char g_title_buf[1024];
ULONGLONG g_smoke_until = 0;

enum { SEEK_EVENT_CAP = 32 };

typedef struct SeekQueuedEvent {
    int kind;
    int64_t ident;
    int flag;
    char text[4096];
    char title[1024];
} SeekQueuedEvent;

static SeekQueuedEvent g_queue[SEEK_EVENT_CAP];
static int g_q_head = 0;
static int g_q_count = 0;

static void copy_cap(char *dest, size_t cap, const char *src) {
    if (!dest || cap == 0) return;
    if (!src) src = "";
    _snprintf(dest, cap, "%s", src);
    dest[cap - 1] = 0;
}

void seek_set_event(int kind, int64_t id, int flag, const char *text, const char *title) {
    if (g_q_count >= SEEK_EVENT_CAP) {
        g_q_head = (g_q_head + 1) % SEEK_EVENT_CAP;
        g_q_count--;
    }
    SeekQueuedEvent *slot = &g_queue[(g_q_head + g_q_count) % SEEK_EVENT_CAP];
    ZeroMemory(slot, sizeof(*slot));
    slot->kind = kind;
    slot->ident = id;
    slot->flag = flag;
    copy_cap(slot->text, sizeof(slot->text), text);
    copy_cap(slot->title, sizeof(slot->title), title);
    g_q_count++;
}

static int take_event(void) {
    if (g_q_count == 0) {
        g_kind = SEEK_IDLE;
        g_id = 0;
        g_flag = 0;
        g_text[0] = 0;
        g_title_buf[0] = 0;
        return SEEK_IDLE;
    }
    SeekQueuedEvent ev = g_queue[g_q_head];
    g_q_head = (g_q_head + 1) % SEEK_EVENT_CAP;
    g_q_count--;
    g_kind = ev.kind;
    g_id = ev.ident;
    g_flag = ev.flag;
    copy_cap(g_text, sizeof(g_text), ev.text);
    copy_cap(g_title_buf, sizeof(g_title_buf), ev.title);
    return g_kind;
}

void seek_web_pump(DWORD milliseconds, int until_ready) {
    ULONGLONG until = GetTickCount64() + milliseconds;
    MSG msg;
    for (;;) {
        ULONGLONG now = GetTickCount64();
        if ((LONGLONG)(until - now) <= 0) break;
        DWORD slice = (DWORD)(until - now);
        MsgWaitForMultipleObjects(0, NULL, FALSE, slice, QS_ALLINPUT);
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) {
                g_quit = 1;
                return;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (g_quit) return;
        if (until_ready && (seek_web_ready() || seek_web_error()[0])) return;
    }
}

int seek_start(void) {
    g_smoke = getenv("SEEK_SMOKE") != NULL;
    HRESULT com = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    (void)com;
    seek_home_init();
    INITCOMMONCONTROLSEX controls;
    controls.dwSize = sizeof(controls);
    controls.dwICC = ICC_STANDARD_CLASSES;
    InitCommonControlsEx(&controls);
    WNDCLASSW wc;
    ZeroMemory(&wc, sizeof(wc));
    wc.lpfnWndProc = seek_wndproc;
    wc.hInstance = GetModuleHandleW(NULL);
    wc.lpszClassName = L"SeekWindow";
    wc.hCursor = LoadCursorW(NULL, IDC_ARROW);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    RegisterClassW(&wc);
    HWND hwnd = CreateWindowExW(0, L"SeekWindow", L"Seek",
        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
        CW_USEDEFAULT, CW_USEDEFAULT, 1180, 760,
        NULL, NULL, GetModuleHandleW(NULL), NULL);
    if (!hwnd) return -1;
    HICON icon = LoadIconW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(1));
    if (icon) {
        SendMessageW(hwnd, WM_SETICON, ICON_BIG, (LPARAM)icon);
        SendMessageW(hwnd, WM_SETICON, ICON_SMALL, (LPARAM)icon);
    }
    seek_web_init(hwnd);
    ShowWindow(hwnd, SW_SHOW);
    UpdateWindow(hwnd);
    g_started = 1;
    if (g_smoke) g_smoke_until = GetTickCount64() + 1200;
    seek_web_pump(g_smoke ? 500 : 8000, 1);
    return 0;
}

int seek_poll(void) {
    if (!g_started || g_quit) return SEEK_QUIT;
    seek_web_pump(20, 0);
    if (g_quit) return SEEK_QUIT;
    if (g_smoke && GetTickCount64() >= g_smoke_until) return SEEK_QUIT;
    return take_event();
}

int64_t seek_event_id(void) { return g_id; }
int seek_event_flag(void) { return g_flag; }
const char *seek_event_text(void) { return g_text; }
const char *seek_event_title(void) { return g_title_buf; }

void seek_render(const char *json) {
    if (!g_started || !json) return;
    seek_chrome_apply(json);
}

void seek_load(int pane, const char *url) { seek_web_load(pane, url ? url : "about:blank"); }
void seek_eval(int pane, const char *js) { seek_web_eval(pane, js); }
void seek_back(int pane) { seek_web_back(pane); }
void seek_forward(int pane) { seek_web_forward(pane); }
void seek_reload(int pane, int from_origin) { seek_web_reload(pane, from_origin); }
void seek_find(int pane, const char *text) { seek_web_find(pane, text); }

void seek_set_shield(const char *json, int enabled) {
    seek_shield_set(json ? json : "[]", enabled);
    g_ui.shield = enabled ? 1 : 0;
    seek_web_css(0, g_ui.css ? g_ui.css : "");
}

void seek_set_zoom(int64_t percent) {
    seek_web_set_zoom(percent);
}

void seek_set_javascript(int enabled) {
    seek_web_set_javascript(enabled);
}

void seek_apply_css(int pane, const char *css) { seek_web_css(pane, css); }
void seek_set_store(int pane, const char *store_id, int private_mode) {
    seek_web_store(pane, store_id, private_mode);
}
void seek_inspector(int pane) { seek_web_devtools(pane); }
void seek_quit(void) { g_quit = 1; }

int seek_keychain_save(const char *host, const char *user, const char *password) {
    return seek_cred_save(host, user, password);
}
const char *seek_keychain_get(const char *host, const char *user) {
    return seek_cred_get(host, user);
}
int seek_sqlite_history(const char *path, const char *sql) { return seek_sql_query(path, sql); }
const char *seek_sqlite_text(int row, int col) { return seek_sql_text(row, col); }
int seek_sqlite_rows(void) { return seek_sql_rows(); }
void seek_sqlite_close(void) { seek_sql_close(); }
const char *seek_home(void) { return seek_home_path(); }
int seek_smoke(void) { return g_smoke; }
