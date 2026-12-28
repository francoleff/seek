#ifndef SEEK_H
#define SEEK_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SEEK_IDLE = 0,
    SEEK_QUIT = 1,
    SEEK_ADDRESS = 2,
    SEEK_TAB = 3,
    SEEK_CLOSE = 4,
    SEEK_NEW = 5,
    SEEK_BACK = 6,
    SEEK_FORWARD = 7,
    SEEK_RELOAD = 8,
    SEEK_PIN = 9,
    SEEK_SPACE = 10,
    SEEK_SHORTCUT = 11,
    SEEK_SPLIT = 12,
    SEEK_PEEK = 13,
    SEEK_BOOKMARK = 14,
    SEEK_SETTINGS = 15,
    SEEK_DOWNLOAD = 16,
    SEEK_NAVIGATED = 17,
    SEEK_FIND = 18,
    SEEK_HIDE = 19,
    SEEK_IMPORT = 20,
    SEEK_EXPORT = 21,
    SEEK_PASSWORD = 22,
    SEEK_LAYOUT = 23,
    SEEK_PROFILE = 24,
    SEEK_GROUP = 25,
    SEEK_CSS = 26,
    SEEK_DEV = 27,
    SEEK_KEEP_PEEK = 28,
    SEEK_REOPEN = 29,
    SEEK_CLOSE_PEEK = 30,
    SEEK_UNSPLIT = 31,
    SEEK_NEW_SPACE = 32,
    SEEK_DELETE_BOOKMARK = 33,
    SEEK_DOWNLOAD_DONE = 34
};

int seek_start(void);
int seek_poll(void);
int64_t seek_event_id(void);
int seek_event_flag(void);
const char *seek_event_text(void);
const char *seek_event_title(void);
void seek_render(const char *json);
void seek_load(int pane, const char *url);
void seek_eval(int pane, const char *js);
void seek_back(int pane);
void seek_forward(int pane);
void seek_reload(int pane, int from_origin);
void seek_find(int pane, const char *text);
void seek_set_shield(const char *json, int enabled);
void seek_set_zoom(int64_t percent);
void seek_set_javascript(int enabled);
void seek_apply_css(int pane, const char *css);
void seek_set_store(int pane, const char *store_id, int private_mode);
void seek_inspector(int pane);
void seek_quit(void);
int seek_keychain_save(const char *host, const char *user, const char *password);
const char *seek_keychain_get(const char *host, const char *user);
int seek_sqlite_history(const char *path, const char *sql);
const char *seek_sqlite_text(int row, int col);
int seek_sqlite_rows(void);
void seek_sqlite_close(void);
const char *seek_home(void);
int seek_smoke(void);

#ifdef __cplusplus
}
#endif

#endif
