/* Shared state for the Win32 / WebView2 shim. */
#ifndef SEEK_INTERNAL_H
#define SEEK_INTERNAL_H

#include "seek.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>

enum {
    SEEK_PANE_MAX = 4,
    SEEK_TAB_MAX = 256,
    SEEK_SPACE_MAX = 32,
    SEEK_LIST_MAX = 32
};

typedef struct SeekItem {
    int64_t id;
    char *title;
    char *url;
    char *path;
    char *name;
    int pinned;
    int selected;
    int colour;
} SeekItem;

typedef struct SeekUi {
    HWND hwnd;
    HWND addr;
    HWND find_edit;
    HFONT font;
    HFONT font_bold;
    HFONT font_small;
    UINT dpi;
    int dark;
    int sidebar;
    int folded;
    int shield;
    int archive;
    int developer;
    int dev_open;
    int bookmarked;
    int find_open;
    int zoom;
    int javascript;
    int sheet; /* 0 none, 1 downloads, 2 bookmarks, 3 history, 4 settings */
    int colour;
    int space_index;
    int private_mode;
    int has_url;
    int secure;
    int hover;
    double progress;
    int64_t selected;
    char *address;
    char *title;
    char *engine;
    char *appearance;
    char *css;
    char *peek;
    char *store;
    char *grad_start;
    char *grad_end;
    SeekItem tabs[SEEK_TAB_MAX];
    int tab_n;
    SeekItem spaces[SEEK_SPACE_MAX];
    int space_n;
    SeekItem profiles[SEEK_LIST_MAX];
    int profile_n;
    SeekItem downloads[SEEK_LIST_MAX];
    int download_n;
    SeekItem bookmarks[SEEK_LIST_MAX];
    int bookmark_n;
    SeekItem history[SEEK_LIST_MAX];
    int history_n;
    int pane_n;
    char *pane_url[SEEK_PANE_MAX];
    RECT content;
    RECT peek_page;
    RECT panes[SEEK_PANE_MAX];
} SeekUi;

extern SeekUi g_ui;
extern int g_kind;
extern int g_flag;
extern int g_quit;
extern int g_started;
extern int g_smoke;
extern int64_t g_id;
extern char g_text[4096];
extern char g_title_buf[1024];
extern ULONGLONG g_smoke_until;

void seek_set_event(int kind, int64_t id, int flag, const char *text, const char *title);
void seek_copy(char **slot, const char *text);
wchar_t *seek_widen(const char *utf8);
char *seek_narrow(const wchar_t *wide);
void seek_clear_items(SeekItem *items, int count);

void seek_chrome_create(HWND hwnd);
void seek_chrome_layout(void);
void seek_chrome_apply(const char *json);
void seek_chrome_paint(HDC dc, RECT client);
int seek_chrome_mouse(int x, int y, int right);
int seek_accel(int vk);
void seek_hide_overlays(void);
void seek_blank_html(wchar_t *buf, size_t cap);
void seek_chrome_progress(double amount);
void seek_chrome_command(int cmd);
LRESULT CALLBACK seek_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);

int seek_web_init(HWND hwnd);
void seek_web_pump(DWORD milliseconds, int until_ready);
int seek_web_ready(void);
const char *seek_web_error(void);
void seek_web_apply_bounds(void);
void seek_web_load(int pane, const char *url);
void seek_web_eval(int pane, const char *js);
void seek_web_back(int pane);
void seek_web_forward(int pane);
void seek_web_reload(int pane, int from_origin);
void seek_web_find(int pane, const char *text);
void seek_web_css(int pane, const char *css);
void seek_web_devtools(int pane);
void seek_web_store(int pane, const char *store, int private_mode);
void seek_web_peek(const char *url);
void seek_web_set_zoom(int64_t percent);
void seek_web_set_javascript(int enabled);

void seek_home_init(void);
const char *seek_home_path(void);
int seek_cred_save(const char *host, const char *user, const char *password);
const char *seek_cred_get(const char *host, const char *user);
int seek_sql_query(const char *path, const char *sql);
const char *seek_sql_text(int row, int col);
int seek_sql_rows(void);
void seek_sql_close(void);
void seek_clipboard_set(const char *utf8);
void seek_reveal_path(const char *path);
void seek_unique_download(const wchar_t *suggested, wchar_t *dest, size_t dest_chars);

#endif
