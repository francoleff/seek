#include "seek_internal.h"

#include <shlobj.h>
#include <shlwapi.h>
#include <shellapi.h>
#include <wincred.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sqlite3.h"

static char g_home[1024];
static char g_secret[4096];
static char g_sql_cell[4096];
static char **g_cells = NULL;
static int g_sql_rows = 0;
static int g_sql_cols = 0;
static sqlite3 *g_db = NULL;

void seek_copy(char **slot, const char *text) {
    free(*slot);
    if (!text) {
        *slot = NULL;
        return;
    }
    size_t n = strlen(text);
    *slot = (char *)malloc(n + 1);
    if (*slot) memcpy(*slot, text, n + 1);
}

wchar_t *seek_widen(const char *utf8) {
    if (!utf8) utf8 = "";
    int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
    if (n <= 0) n = 1;
    wchar_t *out = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
    if (!out) return NULL;
    if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, out, n) <= 0) out[0] = 0;
    return out;
}

char *seek_narrow(const wchar_t *wide) {
    if (!wide) wide = L"";
    int n = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
    if (n <= 0) n = 1;
    char *out = (char *)malloc((size_t)n);
    if (!out) return NULL;
    if (WideCharToMultiByte(CP_UTF8, 0, wide, -1, out, n, NULL, NULL) <= 0) out[0] = 0;
    return out;
}

void seek_clear_items(SeekItem *items, int count) {
    for (int i = 0; i < count; i++) {
        free(items[i].title);
        free(items[i].url);
        free(items[i].path);
        free(items[i].name);
    }
    memset(items, 0, (size_t)count * sizeof(*items));
}

static void copy_wide_utf8(const wchar_t *wide, char *dest, size_t dest_n) {
    if (!dest || dest_n == 0) return;
    dest[0] = 0;
    if (!wide) return;
    WideCharToMultiByte(CP_UTF8, 0, wide, -1, dest, (int)dest_n, NULL, NULL);
    dest[dest_n - 1] = 0;
}

void seek_home_init(void) {
    g_home[0] = 0;
    PWSTR roaming = NULL;
    if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_RoamingAppData, 0, NULL, &roaming)) && roaming) {
        wchar_t full[MAX_PATH];
        _snwprintf(full, MAX_PATH, L"%s\\Seek", roaming);
        full[MAX_PATH - 1] = 0;
        copy_wide_utf8(full, g_home, sizeof(g_home));
        CoTaskMemFree(roaming);
    }
    if (!g_home[0]) {
        const char *app = getenv("APPDATA");
        if (app && app[0]) _snprintf(g_home, sizeof(g_home), "%s\\Seek", app);
        else _snprintf(g_home, sizeof(g_home), "C:\\Users\\Default\\AppData\\Roaming\\Seek");
    }
}

const char *seek_home_path(void) { return g_home; }

static void cred_target(const char *host, const char *user, wchar_t *out, size_t out_n) {
    wchar_t *wh = seek_widen(host ? host : "");
    wchar_t *wu = seek_widen(user ? user : "");
    _snwprintf(out, out_n, L"Seek:%s:%s", wh ? wh : L"", wu ? wu : L"");
    if (out_n) out[out_n - 1] = 0;
    free(wh);
    free(wu);
}

int seek_cred_save(const char *host, const char *user, const char *password) {
    if (!host || !user || !password) return -1;
    wchar_t target[512];
    wchar_t *wuser = seek_widen(user);
    cred_target(host, user, target, 512);
    CREDENTIALW cred;
    ZeroMemory(&cred, sizeof(cred));
    cred.Type = CRED_TYPE_GENERIC;
    cred.TargetName = target;
    cred.CredentialBlobSize = (DWORD)strlen(password);
    cred.CredentialBlob = (LPBYTE)password;
    cred.Persist = CRED_PERSIST_LOCAL_MACHINE;
    cred.UserName = wuser ? wuser : L"";
    cred.Comment = L"Seek";
    /* UNICODE maps CredWrite/CredRead onto the wide entry points. */
    BOOL ok = CredWrite(&cred, 0);
    free(wuser);
    return ok ? 0 : -1;
}

const char *seek_cred_get(const char *host, const char *user) {
    g_secret[0] = 0;
    if (!host || !user) return g_secret;
    wchar_t target[512];
    cred_target(host, user, target, 512);
    PCREDENTIALW cred = NULL;
    if (!CredRead(target, CRED_TYPE_GENERIC, 0, &cred) || !cred) return g_secret;
    DWORD n = cred->CredentialBlobSize;
    if (n >= sizeof(g_secret)) n = (DWORD)sizeof(g_secret) - 1;
    if (cred->CredentialBlob && n) memcpy(g_secret, cred->CredentialBlob, n);
    g_secret[n] = 0;
    CredFree(cred);
    return g_secret;
}

void seek_sql_close(void) {
    if (g_cells) {
        int n = g_sql_rows * g_sql_cols;
        for (int i = 0; i < n; i++) free(g_cells[i]);
        free(g_cells);
        g_cells = NULL;
    }
    g_sql_rows = 0;
    g_sql_cols = 0;
    if (g_db) {
        sqlite3_close(g_db);
        g_db = NULL;
    }
}

int seek_sql_query(const char *path, const char *sql) {
    seek_sql_close();
    if (!path || !sql) return 0;
    if (sqlite3_open_v2(path, &g_db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        seek_sql_close();
        return 0;
    }
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(g_db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        seek_sql_close();
        return 0;
    }
    int cols = sqlite3_column_count(stmt);
    if (cols < 1) cols = 1;
    if (cols > 16) cols = 16;
    int cap = 256;
    g_cells = (char **)calloc((size_t)cap * (size_t)cols, sizeof(char *));
    if (!g_cells) {
        sqlite3_finalize(stmt);
        seek_sql_close();
        return 0;
    }
    g_sql_cols = cols;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (g_sql_rows >= 8000) break;
        if (g_sql_rows >= cap) {
            int next = cap * 2;
            char **grown = (char **)realloc(g_cells, (size_t)next * (size_t)cols * sizeof(char *));
            if (!grown) break;
            memset(grown + (size_t)cap * (size_t)cols, 0, (size_t)(next - cap) * (size_t)cols * sizeof(char *));
            g_cells = grown;
            cap = next;
        }
        for (int c = 0; c < cols; c++) {
            const unsigned char *text = sqlite3_column_text(stmt, c);
            const char *s = text ? (const char *)text : "";
            size_t n = strlen(s);
            char *copy = (char *)malloc(n + 1);
            if (copy) memcpy(copy, s, n + 1);
            g_cells[g_sql_rows * cols + c] = copy;
        }
        g_sql_rows++;
    }
    sqlite3_finalize(stmt);
    return g_sql_rows;
}

const char *seek_sql_text(int row, int col) {
    g_sql_cell[0] = 0;
    if (!g_cells || row < 0 || col < 0 || row >= g_sql_rows || col >= g_sql_cols) return g_sql_cell;
    const char *s = g_cells[row * g_sql_cols + col];
    if (!s) return g_sql_cell;
    _snprintf(g_sql_cell, sizeof(g_sql_cell), "%s", s);
    return g_sql_cell;
}

int seek_sql_rows(void) { return g_sql_rows; }

void seek_clipboard_set(const char *utf8) {
    wchar_t *wide = seek_widen(utf8 ? utf8 : "");
    if (!wide) return;
    size_t bytes = (wcslen(wide) + 1) * sizeof(wchar_t);
    HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (!mem) {
        free(wide);
        return;
    }
    void *locked = GlobalLock(mem);
    if (locked) {
        memcpy(locked, wide, bytes);
        GlobalUnlock(mem);
    }
    if (OpenClipboard(g_ui.hwnd)) {
        EmptyClipboard();
        if (!SetClipboardData(CF_UNICODETEXT, mem)) GlobalFree(mem);
        CloseClipboard();
    } else {
        GlobalFree(mem);
    }
    free(wide);
}

void seek_reveal_path(const char *path) {
    if (!path || !path[0]) return;
    wchar_t *wide = seek_widen(path);
    if (!wide) return;
    wchar_t args[MAX_PATH * 2];
    _snwprintf(args, sizeof(args) / sizeof(args[0]), L"/select,\"%s\"", wide);
    ShellExecuteW(g_ui.hwnd, L"open", L"explorer.exe", args, NULL, SW_SHOWNORMAL);
    free(wide);
}

static int bad_name_char(wchar_t c) {
    return c < 32 || wcschr(L"<>:\"/\\|?*", c) != NULL;
}

void seek_unique_download(const wchar_t *suggested, wchar_t *dest, size_t dest_chars) {
    if (!dest || dest_chars == 0) return;
    dest[0] = 0;
    PWSTR folder = NULL;
    wchar_t dir[MAX_PATH];
    dir[0] = 0;
    if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_Downloads, 0, NULL, &folder)) && folder) {
        _snwprintf(dir, MAX_PATH, L"%s", folder);
        CoTaskMemFree(folder);
    }
    if (!dir[0]) wcscpy_s(dir, MAX_PATH, L".");
    const wchar_t *base = suggested && suggested[0] ? PathFindFileNameW(suggested) : L"download";
    wchar_t name[MAX_PATH];
    size_t n = 0;
    for (const wchar_t *p = base; *p && n + 1 < MAX_PATH; p++) {
        name[n++] = bad_name_char(*p) ? L'_' : *p;
    }
    name[n] = 0;
    if (!name[0] || wcscmp(name, L".") == 0 || wcscmp(name, L"..") == 0) wcscpy_s(name, MAX_PATH, L"download");
    wchar_t stem[MAX_PATH];
    wchar_t ext[64];
    wcscpy_s(stem, MAX_PATH, name);
    wchar_t *dot = wcsrchr(stem, L'.');
    ext[0] = 0;
    if (dot && dot != stem) {
        wcscpy_s(ext, 64, dot);
        *dot = 0;
    }
    for (int i = 0; i < 1000; i++) {
        if (i == 0) _snwprintf(dest, dest_chars, L"%s\\%s%s", dir, stem, ext);
        else _snwprintf(dest, dest_chars, L"%s\\%s (%d)%s", dir, stem, i, ext);
        dest[dest_chars - 1] = 0;
        if (GetFileAttributesW(dest) == INVALID_FILE_ATTRIBUTES) return;
    }
}
