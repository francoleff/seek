/* Linux/non-macOS stand-in so the FFI package still typechecks. */
#include "seek.h"
#include <stdlib.h>
#include <string.h>

static char g_empty[] = "";
static char g_home[] = "/tmp";

int seek_start(void) { return 0; }
int seek_poll(void) { return SEEK_QUIT; }
int64_t seek_event_id(void) { return 0; }
int seek_event_flag(void) { return 0; }
const char *seek_event_text(void) { return g_empty; }
const char *seek_event_title(void) { return g_empty; }
void seek_render(const char *json) { (void)json; }
void seek_load(int pane, const char *url) { (void)pane; (void)url; }
void seek_eval(int pane, const char *js) { (void)pane; (void)js; }
void seek_back(int pane) { (void)pane; }
void seek_forward(int pane) { (void)pane; }
void seek_reload(int pane, int from_origin) { (void)pane; (void)from_origin; }
void seek_find(int pane, const char *text) { (void)pane; (void)text; }
void seek_set_shield(const char *json, int enabled) { (void)json; (void)enabled; }
void seek_set_zoom(int64_t percent) { (void)percent; }
void seek_set_javascript(int enabled) { (void)enabled; }
void seek_apply_css(int pane, const char *css) { (void)pane; (void)css; }
void seek_set_store(int pane, const char *store_id, int private_mode) {
    (void)pane; (void)store_id; (void)private_mode;
}
void seek_inspector(int pane) { (void)pane; }
void seek_quit(void) {}
int seek_keychain_save(const char *host, const char *user, const char *password) {
    (void)host; (void)user; (void)password; return 0;
}
const char *seek_keychain_get(const char *host, const char *user) {
    (void)host; (void)user; return g_empty;
}
int seek_sqlite_history(const char *path, const char *sql) { (void)path; (void)sql; return 0; }
const char *seek_sqlite_text(int row, int col) { (void)row; (void)col; return g_empty; }
int seek_sqlite_rows(void) { return 0; }
void seek_sqlite_close(void) {}
const char *seek_home(void) { return g_home; }
int seek_smoke(void) { return 1; }
