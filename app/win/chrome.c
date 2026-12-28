/* Win32 chrome: sidebar / top bar, tabs, sheets, find, and shortcuts. */
#include "seek_internal.h"
#include "seek_json.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <windowsx.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    CMD_BACK = 410,
    CMD_FWD,
    CMD_RELOAD,
    CMD_RELOAD_ORIGIN,
    CMD_FOLD,
    CMD_PLUS,
    CMD_SPLIT,
    CMD_UNSPLIT,
    CMD_BM,
    CMD_HIST,
    CMD_DOWN,
    CMD_DEV,
    CMD_GEAR,
    CMD_STAR,
    CMD_LAYOUT,
    CMD_REOPEN,
    CMD_CLOSE,
    CMD_FIND,
    CMD_ADD_SPACE,
    CMD_APPEAR,
    CMD_ENGINE,
    CMD_SHIELD,
    CMD_ARCHIVE,
    CMD_EXIT
};

enum { HIT_CMD = 1, HIT_TAB = 2, HIT_SPACE = 3, HIT_SHEET = 4, HIT_DEL = 5 };

typedef struct Hit {
    RECT r;
    int kind;
    int64_t id;
    int aux;
} Hit;

static Hit g_hits[512];
static int g_hit_n = 0;
static RECT g_side, g_top, g_sheet, g_find, g_dev, g_addr_rect;
static HBRUSH g_edit_brush = NULL;
static WNDPROC g_edit_proc = NULL;
static int g_prompt_done = 0;
static HWND g_prompt_edit = NULL;
static wchar_t g_prompt_text[160];

static int scaled(int px) {
    UINT dpi = g_ui.dpi ? g_ui.dpi : 96;
    return MulDiv(px, (int)dpi, 96);
}

static int system_dark(void) {
    DWORD light = 1;
    DWORD size = sizeof(light);
    if (RegGetValueW(HKEY_CURRENT_USER,
            L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
            L"AppsUseLightTheme", RRF_RT_REG_DWORD, NULL, &light, &size) == ERROR_SUCCESS) {
        return light == 0;
    }
    return 0;
}

static int g_theme_dark = -1;

static void sync_theme(void) {
    const char *appearance = g_ui.appearance ? g_ui.appearance : "system";
    if (strcmp(appearance, "dark") == 0) g_ui.dark = 1;
    else if (strcmp(appearance, "light") == 0) g_ui.dark = 0;
    else g_ui.dark = system_dark();
    if (g_theme_dark == g_ui.dark && g_edit_brush) return;
    g_theme_dark = g_ui.dark;
    BOOL dark = g_ui.dark ? TRUE : FALSE;
    if (g_ui.hwnd) {
        DwmSetWindowAttribute(g_ui.hwnd, 20, &dark, sizeof(dark));
    }
    if (g_edit_brush) DeleteObject(g_edit_brush);
    g_edit_brush = CreateSolidBrush(g_ui.dark ? RGB(42, 42, 46) : RGB(244, 244, 246));
}

static COLORREF ink(void) { return g_ui.dark ? RGB(237, 237, 239) : RGB(23, 23, 24); }
static COLORREF muted(void) { return g_ui.dark ? RGB(158, 158, 163) : RGB(115, 115, 120); }
static COLORREF ground(void) { return g_ui.dark ? RGB(28, 28, 30) : RGB(250, 250, 251); }
static COLORREF frame(void) { return g_ui.dark ? RGB(19, 19, 20) : RGB(243, 243, 244); }
static COLORREF wash(void) { return g_ui.dark ? RGB(255, 255, 255) : RGB(0, 0, 0); }
static COLORREF hair(void) { return g_ui.dark ? RGB(68, 68, 72) : RGB(214, 214, 218); }
static COLORREF amber(void) { return RGB(245, 166, 36); }

static COLORREF space_colour(int colour) {
    static const COLORREF light[] = {
        RGB(140, 158, 199), RGB(107, 140, 219), RGB(158, 122, 209),
        RGB(209, 122, 148), RGB(219, 163, 97), RGB(107, 173, 133), RGB(97, 168, 179)
    };
    static const COLORREF dark[] = {
        RGB(71, 87, 122), RGB(56, 82, 148), RGB(97, 66, 133),
        RGB(133, 66, 87), RGB(133, 92, 46), RGB(51, 102, 77), RGB(46, 97, 107)
    };
    int i = colour < 0 ? 0 : colour % 7;
    return g_ui.dark ? dark[i] : light[i];
}

static void rebuild_fonts(void) {
    if (g_ui.font) DeleteObject(g_ui.font);
    if (g_ui.font_bold) DeleteObject(g_ui.font_bold);
    if (g_ui.font_small) DeleteObject(g_ui.font_small);
    int dpi = (int)(g_ui.dpi ? g_ui.dpi : 96);
    g_ui.font = CreateFontW(-MulDiv(13, dpi, 72), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    g_ui.font_bold = CreateFontW(-MulDiv(13, dpi, 72), 0, 0, 0, FW_SEMIBOLD, 0, 0, 0, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    g_ui.font_small = CreateFontW(-MulDiv(11, dpi, 72), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    if (g_ui.addr) SendMessageW(g_ui.addr, WM_SETFONT, (WPARAM)g_ui.font, TRUE);
    if (g_ui.find_edit) SendMessageW(g_ui.find_edit, WM_SETFONT, (WPARAM)g_ui.font, TRUE);
}

static void add_hit(RECT r, int kind, int64_t id, int aux) {
    if (g_hit_n >= (int)(sizeof(g_hits) / sizeof(g_hits[0]))) return;
    g_hits[g_hit_n].r = r;
    g_hits[g_hit_n].kind = kind;
    g_hits[g_hit_n].id = id;
    g_hits[g_hit_n].aux = aux;
    g_hit_n++;
}

static RECT box(int x, int y, int w, int h) {
    RECT r;
    r.left = x;
    r.top = y;
    r.right = x + w;
    r.bottom = y + h;
    return r;
}

static void fill_rect(HDC dc, RECT r, COLORREF colour) {
    HBRUSH brush = CreateSolidBrush(colour);
    FillRect(dc, &r, brush);
    DeleteObject(brush);
}

static void round_fill(HDC dc, RECT r, int rad, COLORREF fill, COLORREF border) {
    HBRUSH brush = CreateSolidBrush(fill);
    HPEN pen = CreatePen(PS_SOLID, 1, border);
    HGDIOBJ old_b = SelectObject(dc, brush);
    HGDIOBJ old_p = SelectObject(dc, pen);
    RoundRect(dc, r.left, r.top, r.right, r.bottom, rad, rad);
    SelectObject(dc, old_b);
    SelectObject(dc, old_p);
    DeleteObject(brush);
    DeleteObject(pen);
}

static void draw_text(HDC dc, RECT r, const char *text, HFONT font, COLORREF colour, UINT format) {
    wchar_t *wide = seek_widen(text ? text : "");
    HFONT old = (HFONT)SelectObject(dc, font ? font : g_ui.font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, colour);
    RECT boxr = r;
    DrawTextW(dc, wide ? wide : L"", -1, &boxr, format | DT_NOPREFIX | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS);
    SelectObject(dc, old);
    free(wide);
}

static int hit_at(int x, int y) {
    POINT p = {x, y};
    for (int i = g_hit_n - 1; i >= 0; i--) {
        if (PtInRect(&g_hits[i].r, p)) return i;
    }
    return -1;
}

static void focus_address(void) {
    if (!g_ui.addr) return;
    SetFocus(g_ui.addr);
    SendMessageW(g_ui.addr, EM_SETSEL, 0, -1);
}

static void show_find(void) {
    g_ui.find_open = 1;
    seek_chrome_layout();
    if (g_ui.find_edit) {
        ShowWindow(g_ui.find_edit, SW_SHOW);
        SetFocus(g_ui.find_edit);
        SendMessageW(g_ui.find_edit, EM_SETSEL, 0, -1);
    }
}

static void open_sheet(int which) {
    g_ui.sheet = (g_ui.sheet == which) ? 0 : which;
    seek_chrome_layout();
}

void seek_hide_overlays(void) {
    int changed = g_ui.find_open || g_ui.sheet || (g_ui.peek && g_ui.peek[0]);
    if (g_ui.peek && g_ui.peek[0]) {
        seek_set_event(SEEK_CLOSE_PEEK, 0, 0, "", "");
        return;
    }
    if (g_ui.find_open) {
        g_ui.find_open = 0;
        if (g_ui.find_edit) ShowWindow(g_ui.find_edit, SW_HIDE);
        changed = 1;
    }
    if (g_ui.sheet) {
        g_ui.sheet = 0;
        changed = 1;
    }
    if (changed) seek_chrome_layout();
}

void seek_chrome_command(int cmd) {
    switch (cmd) {
    case CMD_BACK: seek_set_event(SEEK_BACK, 0, 0, "", ""); break;
    case CMD_FWD: seek_set_event(SEEK_FORWARD, 0, 0, "", ""); break;
    case CMD_RELOAD: seek_set_event(SEEK_RELOAD, 0, 0, "", ""); break;
    case CMD_RELOAD_ORIGIN: seek_set_event(SEEK_RELOAD, 0, 1, "", ""); break;
    case CMD_FOLD: seek_set_event(SEEK_SHORTCUT, 0, 0, "s", ""); break;
    case CMD_PLUS: seek_set_event(SEEK_NEW, 0, 0, "about:blank", ""); break;
    case CMD_SPLIT: seek_set_event(SEEK_SPLIT, 0, 0, "", ""); break;
    case CMD_UNSPLIT: seek_set_event(SEEK_UNSPLIT, 0, 0, "", ""); break;
    case CMD_BM: seek_set_event(SEEK_BOOKMARK, 0, 1, "", ""); break;
    case CMD_STAR: seek_set_event(SEEK_BOOKMARK, 0, 1, "", ""); break;
    case CMD_HIST: open_sheet(3); break;
    case CMD_DOWN: open_sheet(1); break;
    case CMD_DEV: seek_set_event(SEEK_DEV, 0, 1, "inspector", ""); break;
    case CMD_GEAR: open_sheet(4); break;
    case CMD_LAYOUT: seek_set_event(SEEK_LAYOUT, 0, 0, "", ""); break;
    case CMD_REOPEN: seek_set_event(SEEK_REOPEN, 0, 0, "", ""); break;
    case CMD_CLOSE: seek_set_event(SEEK_CLOSE, 0, 0, "", ""); break;
    case CMD_FIND: show_find(); break;
    case CMD_ADD_SPACE: {
        g_prompt_text[0] = 0;
        g_prompt_done = 0;
        HWND owner = g_ui.hwnd;
        HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, L"SeekPrompt", L"New Space",
            WS_POPUP | WS_CAPTION | WS_SYSMENU, 0, 0, scaled(360), scaled(150), owner, NULL, GetModuleHandleW(NULL), NULL);
        if (!dlg) break;
        RECT wr;
        GetWindowRect(owner, &wr);
        SetWindowPos(dlg, HWND_TOP, wr.left + 80, wr.top + 80, 0, 0, SWP_NOSIZE);
        CreateWindowExW(0, L"STATIC", L"Name this space", WS_CHILD | WS_VISIBLE, scaled(16), scaled(16), scaled(300), scaled(20), dlg, NULL, GetModuleHandleW(NULL), NULL);
        g_prompt_edit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", L"", WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL,
            scaled(16), scaled(42), scaled(310), scaled(24), dlg, (HMENU)1, GetModuleHandleW(NULL), NULL);
        CreateWindowExW(0, L"BUTTON", L"Create", WS_CHILD | WS_VISIBLE | BS_DEFPUSHBUTTON, scaled(170), scaled(78), scaled(72), scaled(26), dlg, (HMENU)IDOK, GetModuleHandleW(NULL), NULL);
        CreateWindowExW(0, L"BUTTON", L"Cancel", WS_CHILD | WS_VISIBLE, scaled(250), scaled(78), scaled(72), scaled(26), dlg, (HMENU)IDCANCEL, GetModuleHandleW(NULL), NULL);
        ShowWindow(dlg, SW_SHOW);
        EnableWindow(owner, FALSE);
        SetFocus(g_prompt_edit);
        MSG msg;
        while (!g_prompt_done && GetMessageW(&msg, NULL, 0, 0) > 0) {
            if (!IsDialogMessageW(dlg, &msg)) {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
        EnableWindow(owner, TRUE);
        SetForegroundWindow(owner);
        if (g_prompt_done == 1) {
            char *name = seek_narrow(g_prompt_text[0] ? g_prompt_text : L"Space");
            int colour = (g_ui.space_n % 6) + 1;
            seek_set_event(SEEK_NEW_SPACE, 0, colour, name && name[0] ? name : "Space", "");
            free(name);
        }
        break;
    }
    case CMD_APPEAR: {
        const char *cur = g_ui.appearance ? g_ui.appearance : "system";
        int next = strcmp(cur, "system") == 0 ? 1 : (strcmp(cur, "light") == 0 ? 2 : 0);
        seek_set_event(SEEK_SETTINGS, 0, next, "appearance", "");
        break;
    }
    case CMD_ENGINE: {
        static const char *keys[] = {"duckduckgo", "google", "brave", "kagi", "startpage", "ecosia", "bing", "qwant"};
        int cur = 0;
        for (int i = 0; i < 8; i++) {
            if (g_ui.engine && strcmp(g_ui.engine, keys[i]) == 0) cur = i;
        }
        seek_set_event(SEEK_SETTINGS, 0, (cur + 1) % 8, "engine", "");
        break;
    }
    case CMD_SHIELD:
        seek_set_event(SEEK_SETTINGS, 0, g_ui.shield ? 0 : 1, "shield", "");
        break;
    case CMD_ARCHIVE:
        seek_set_event(SEEK_SETTINGS, 0, g_ui.archive ? 0 : 1, "archive", "");
        break;
    case CMD_EXIT:
        seek_set_event(SEEK_QUIT, 0, 0, "", "");
        g_quit = 1;
        PostQuitMessage(0);
        break;
    default: break;
    }
}

int seek_accel(int vk) {
    int ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
    int shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
    int alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
    if (vk == VK_ESCAPE) {
        seek_hide_overlays();
        return 1;
    }
    if (!ctrl) return 0;
    char key = 0;
    if (vk >= 'A' && vk <= 'Z') key = (char)(vk - 'A' + 'a');
    else if (vk >= '0' && vk <= '9') key = (char)vk;
    else if (vk == VK_OEM_COMMA) key = ',';
    else if (vk == VK_OEM_4) key = '[';
    else if (vk == VK_OEM_6) key = ']';
    else return 0;
    int owned = 0;
    if (alt && shift && key == 'i') owned = 1;
    else if (alt && (key == 'n' || key == 'l')) owned = 1;
    else if (!alt && shift && (key == 't' || key == 'b' || key == 'j' || key == 's' || key == 'n' || key == 'h' || key == 'c' || key == 'v' || key == 'r' || key == '[' || key == ']')) owned = 1;
    else if (!alt && !shift && (key == 't' || key == 'w' || key == 'l' || key == 'r' || key == 'f' || key == 'y' || key == 's' || key == 'd' || key == 'n' || key == ',' || key == '[' || key == ']' || key == 'k' || (key >= '1' && key <= '9'))) owned = 1;
    if (!owned) return 0;
    if ((key == 'l' || key == 'k') && !shift && !alt) focus_address();
    else if (key == 'f' && !shift && !alt) show_find();
    else if (key == ',' && !shift && !alt) open_sheet(4);
    else if (key == 'y' && !shift && !alt) open_sheet(3);
    else if (key == 'j' && shift && !alt) open_sheet(1);
    char text[2] = {key, 0};
    int flag = (shift ? 1 : 0) | (alt ? 2 : 0);
    seek_set_event(SEEK_SHORTCUT, 0, flag, text, "");
    return 1;
}

static LRESULT CALLBACK edit_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_KEYDOWN && wp == VK_RETURN) {
        wchar_t buf[2048];
        GetWindowTextW(hwnd, buf, 2048);
        char *text = seek_narrow(buf);
        if (hwnd == g_ui.find_edit) seek_set_event(SEEK_FIND, 0, 0, text ? text : "", "");
        else seek_set_event(SEEK_ADDRESS, 0, 0, text ? text : "", "");
        free(text);
        return 0;
    }
    if (msg == WM_KEYDOWN && wp == VK_ESCAPE) {
        seek_hide_overlays();
        SetFocus(g_ui.hwnd);
        return 0;
    }
    if (msg == WM_KEYDOWN && seek_accel((int)wp)) return 0;
    return CallWindowProcW(g_edit_proc, hwnd, msg, wp, lp);
}

static LRESULT CALLBACK prompt_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_COMMAND:
        if (LOWORD(wp) == IDOK) {
            GetWindowTextW(g_prompt_edit, g_prompt_text, 160);
            g_prompt_done = 1;
            DestroyWindow(hwnd);
            return 0;
        }
        if (LOWORD(wp) == IDCANCEL) {
            g_prompt_done = 2;
            DestroyWindow(hwnd);
            return 0;
        }
        break;
    case WM_CLOSE:
        g_prompt_done = 2;
        DestroyWindow(hwnd);
        return 0;
    default: break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static void add_menu(void) {
    HMENU bar = CreateMenu();
    HMENU file = CreatePopupMenu();
    HMENU view = CreatePopupMenu();
    AppendMenuW(file, MF_STRING, CMD_PLUS, L"New Tab\tCtrl+T");
    AppendMenuW(file, MF_STRING, CMD_CLOSE, L"Close Tab\tCtrl+W");
    AppendMenuW(file, MF_STRING, CMD_REOPEN, L"Reopen Closed Tab\tCtrl+Shift+T");
    AppendMenuW(file, MF_SEPARATOR, 0, NULL);
    AppendMenuW(file, MF_STRING, CMD_EXIT, L"Exit");
    AppendMenuW(view, MF_STRING, CMD_RELOAD, L"Reload\tCtrl+R");
    AppendMenuW(view, MF_STRING, CMD_RELOAD_ORIGIN, L"Reload from Origin\tCtrl+Shift+R");
    AppendMenuW(view, MF_STRING, CMD_FIND, L"Find\tCtrl+F");
    AppendMenuW(view, MF_SEPARATOR, 0, NULL);
    AppendMenuW(view, MF_STRING, CMD_SPLIT, L"Split View\tCtrl+Alt+N");
    AppendMenuW(view, MF_STRING, CMD_UNSPLIT, L"Unsplit");
    AppendMenuW(view, MF_STRING, CMD_LAYOUT, L"Toggle Layout\tCtrl+Shift+S");
    AppendMenuW(view, MF_STRING, CMD_FOLD, L"Toggle Sidebar\tCtrl+S");
    AppendMenuW(view, MF_SEPARATOR, 0, NULL);
    AppendMenuW(view, MF_STRING, CMD_HIST, L"History\tCtrl+Y");
    AppendMenuW(view, MF_STRING, CMD_BM, L"Bookmark\tCtrl+Shift+B");
    AppendMenuW(view, MF_STRING, CMD_DOWN, L"Downloads\tCtrl+Shift+J");
    AppendMenuW(view, MF_STRING, CMD_GEAR, L"Settings\tCtrl+,");
    AppendMenuW(bar, MF_POPUP, (UINT_PTR)file, L"File");
    AppendMenuW(bar, MF_POPUP, (UINT_PTR)view, L"View");
    SetMenu(g_ui.hwnd, bar);
}

void seek_chrome_create(HWND hwnd) {
    g_ui.hwnd = hwnd;
    g_ui.dpi = GetDpiForWindow(hwnd);
    if (!g_ui.dpi) g_ui.dpi = 96;
    g_ui.sidebar = 1;
    g_ui.shield = 1;
    g_ui.archive = 1;
    g_ui.zoom = 100;
    g_ui.javascript = 1;
    seek_copy(&g_ui.appearance, "system");
    seek_copy(&g_ui.engine, "duckduckgo");
    seek_copy(&g_ui.store, "default");
    rebuild_fonts();
    sync_theme();
    g_ui.addr = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL,
        0, 0, 10, 10, hwnd, (HMENU)1001, GetModuleHandleW(NULL), NULL);
    g_ui.find_edit = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | ES_AUTOHSCROLL,
        0, 0, 10, 10, hwnd, (HMENU)1002, GetModuleHandleW(NULL), NULL);
    g_edit_proc = (WNDPROC)SetWindowLongPtrW(g_ui.addr, GWLP_WNDPROC, (LONG_PTR)edit_proc);
    SetWindowLongPtrW(g_ui.find_edit, GWLP_WNDPROC, (LONG_PTR)edit_proc);
    SendMessageW(g_ui.addr, EM_SETCUEBANNER, TRUE, (LPARAM)L"Search or enter address");
    SendMessageW(g_ui.find_edit, EM_SETCUEBANNER, TRUE, (LPARAM)L"Find in page");
    add_menu();
    static int prompt_class = 0;
    if (!prompt_class) {
        WNDCLASSW wc;
        ZeroMemory(&wc, sizeof(wc));
        wc.lpfnWndProc = prompt_proc;
        wc.hInstance = GetModuleHandleW(NULL);
        wc.lpszClassName = L"SeekPrompt";
        wc.hCursor = LoadCursor(NULL, IDC_ARROW);
        wc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
        RegisterClassW(&wc);
        prompt_class = 1;
    }
}

void seek_chrome_progress(double amount) {
    g_ui.progress = amount;
    if (g_ui.hwnd) InvalidateRect(g_ui.hwnd, NULL, FALSE);
}

static void place_tools(int x, int y, int gap) {
    static const int cmds[] = {CMD_PLUS, CMD_SPLIT, CMD_BM, CMD_HIST, CMD_DOWN, CMD_DEV, CMD_GEAR};
    int side = scaled(26);
    for (int i = 0; i < 7; i++) {
        RECT r = box(x + i * (side + gap), y, side, side);
        add_hit(r, HIT_CMD, cmds[i], 0);
    }
}

void seek_chrome_layout(void) {
    if (!g_ui.hwnd) return;
    RECT client;
    GetClientRect(g_ui.hwnd, &client);
    g_hit_n = 0;
    int side_w = (g_ui.sidebar && !g_ui.folded) ? scaled(232) : 0;
    int top_h = 0;
    if (!g_ui.sidebar) top_h = scaled(88);
    else if (g_ui.folded) top_h = scaled(52);
    g_side = box(0, 0, side_w, client.bottom);
    g_top = box(0, 0, client.right, top_h);
    int content_top = top_h + scaled(10);
    int content_left = side_w + scaled(10);
    int content_right = client.right - scaled(10);
    int content_bottom = client.bottom - scaled(10);
    g_dev = box(0, 0, 0, 0);
    g_find = box(0, 0, 0, 0);
    g_sheet = box(0, 0, 0, 0);
    if (g_ui.developer || g_ui.dev_open) {
        g_dev = box(content_left, content_top, content_right - content_left, scaled(28));
        content_top += scaled(32);
    }
    if (g_ui.find_open) {
        content_bottom -= scaled(40);
        g_find = box(content_left, content_bottom + scaled(6), content_right - content_left, scaled(32));
    }
    if (g_ui.sheet && content_right - content_left > scaled(460)) {
        int sheet_w = scaled(320);
        g_sheet = box(content_right - sheet_w, content_top, sheet_w, content_bottom - content_top);
        content_right -= sheet_w + scaled(8);
    }
    g_ui.content = box(content_left, content_top, content_right - content_left, content_bottom - content_top);
    int peek = g_ui.peek && g_ui.peek[0];
    if (peek) {
        g_ui.peek_page = g_ui.content;
        g_ui.peek_page.top += scaled(36);
        g_ui.pane_n = g_ui.pane_n < 1 ? 1 : g_ui.pane_n;
    } else {
        int n = g_ui.pane_n < 1 ? 1 : (g_ui.pane_n > SEEK_PANE_MAX ? SEEK_PANE_MAX : g_ui.pane_n);
        RECT c = g_ui.content;
        int mid_x = c.left + (c.right - c.left) / 2;
        int mid_y = c.top + (c.bottom - c.top) / 2;
        for (int i = 0; i < SEEK_PANE_MAX; i++) g_ui.panes[i] = box(0, 0, 0, 0);
        if (n == 1) g_ui.panes[0] = c;
        else if (n == 2) {
            g_ui.panes[0] = box(c.left, c.top, mid_x - c.left - 1, c.bottom - c.top);
            g_ui.panes[1] = box(mid_x + 1, c.top, c.right - mid_x - 1, c.bottom - c.top);
        } else if (n == 3) {
            g_ui.panes[0] = box(c.left, c.top, mid_x - c.left - 1, c.bottom - c.top);
            g_ui.panes[1] = box(mid_x + 1, c.top, c.right - mid_x - 1, mid_y - c.top - 1);
            g_ui.panes[2] = box(mid_x + 1, mid_y + 1, c.right - mid_x - 1, c.bottom - mid_y - 1);
        } else {
            g_ui.panes[0] = box(c.left, c.top, mid_x - c.left - 1, mid_y - c.top - 1);
            g_ui.panes[1] = box(mid_x + 1, c.top, c.right - mid_x - 1, mid_y - c.top - 1);
            g_ui.panes[2] = box(c.left, mid_y + 1, mid_x - c.left - 1, c.bottom - mid_y - 1);
            g_ui.panes[3] = box(mid_x + 1, mid_y + 1, c.right - mid_x - 1, c.bottom - mid_y - 1);
        }
    }

    int nav_x = scaled(12);
    int nav_y = scaled(10);
    if (side_w) {
        RECT back = box(nav_x, nav_y, scaled(26), scaled(26));
        RECT fwd = box(nav_x + scaled(30), nav_y, scaled(26), scaled(26));
        RECT rel = box(nav_x + scaled(60), nav_y, scaled(26), scaled(26));
        RECT fold = box(side_w - scaled(38), nav_y, scaled(26), scaled(26));
        add_hit(back, HIT_CMD, CMD_BACK, 0);
        add_hit(fwd, HIT_CMD, CMD_FWD, 0);
        add_hit(rel, HIT_CMD, CMD_RELOAD, 0);
        add_hit(fold, HIT_CMD, CMD_FOLD, 0);
        g_addr_rect = box(scaled(10), nav_y + scaled(36), side_w - scaled(20), scaled(32));
        int y = g_addr_rect.bottom + scaled(10);
        int x = scaled(10);
        for (int i = 0; i < g_ui.tab_n; i++) {
            if (!g_ui.tabs[i].pinned) continue;
            if (x + scaled(38) > side_w - scaled(8)) {
                x = scaled(10);
                y += scaled(38);
            }
            add_hit(box(x, y, scaled(34), scaled(34)), HIT_TAB, g_ui.tabs[i].id, 1);
            x += scaled(38);
        }
        if (x != scaled(10)) y += scaled(42);
        for (int i = 0; i < g_ui.tab_n; i++) {
            if (g_ui.tabs[i].pinned) continue;
            RECT row = box(scaled(8), y, side_w - scaled(16), scaled(32));
            add_hit(row, HIT_TAB, g_ui.tabs[i].id, 0);
            y += scaled(34);
        }
        place_tools(scaled(8), client.bottom - scaled(78), scaled(4));
        int sx = scaled(10);
        int sy = client.bottom - scaled(40);
        for (int i = 0; i < g_ui.space_n && i < 4; i++) {
            RECT chip = box(sx, sy, scaled(64), scaled(24));
            add_hit(chip, HIT_SPACE, i, 0);
            sx += scaled(68);
        }
        add_hit(box(sx, sy, scaled(24), scaled(24)), HIT_CMD, CMD_ADD_SPACE, 0);
    } else {
        RECT back = box(scaled(12), scaled(12), scaled(26), scaled(26));
        RECT fwd = box(scaled(42), scaled(12), scaled(26), scaled(26));
        RECT rel = box(scaled(72), scaled(12), scaled(26), scaled(26));
        add_hit(back, HIT_CMD, CMD_BACK, 0);
        add_hit(fwd, HIT_CMD, CMD_FWD, 0);
        add_hit(rel, HIT_CMD, CMD_RELOAD, 0);
        int tools = scaled(26) * 7 + scaled(4) * 6;
        place_tools(client.right - tools - scaled(12), scaled(12), scaled(4));
        int addr_left = scaled(112);
        int addr_right = client.right - tools - scaled(24);
        g_addr_rect = box(addr_left, scaled(10), addr_right - addr_left, scaled(32));
        if (!g_ui.sidebar) {
            int x = scaled(12);
            int y = scaled(50);
            for (int i = 0; i < g_ui.tab_n; i++) {
                int w = g_ui.tabs[i].pinned ? scaled(36) : scaled(140);
                if (x + w > client.right - scaled(12)) break;
                add_hit(box(x, y, w, scaled(30)), HIT_TAB, g_ui.tabs[i].id, g_ui.tabs[i].pinned);
                x += w + scaled(4);
            }
        }
    }
    if (g_ui.addr) MoveWindow(g_ui.addr, g_addr_rect.left + scaled(28), g_addr_rect.top + scaled(6),
        (g_addr_rect.right - g_addr_rect.left) - scaled(56), scaled(20), TRUE);
    if (g_ui.has_url) add_hit(box(g_addr_rect.right - scaled(28), g_addr_rect.top + scaled(4), scaled(22), scaled(22)), HIT_CMD, CMD_STAR, 0);
    if (g_ui.find_open && g_ui.find_edit) {
        ShowWindow(g_ui.find_edit, SW_SHOW);
        MoveWindow(g_ui.find_edit, g_find.left + scaled(8), g_find.top + scaled(4), g_find.right - g_find.left - scaled(16), scaled(22), TRUE);
    }
    if (g_ui.sheet) {
        const SeekItem *rows = NULL;
        int count = 0;
        if (g_ui.sheet == 1) { rows = g_ui.downloads; count = g_ui.download_n; }
        else if (g_ui.sheet == 2) { rows = g_ui.bookmarks; count = g_ui.bookmark_n; }
        else if (g_ui.sheet == 3) { rows = g_ui.history; count = g_ui.history_n; }
        int y = g_sheet.top + scaled(44);
        add_hit(box(g_sheet.right - scaled(32), g_sheet.top + scaled(8), scaled(22), scaled(22)), HIT_CMD, 0, 1);
        if (g_ui.sheet == 4) {
            add_hit(box(g_sheet.left + scaled(16), y, g_sheet.right - g_sheet.left - scaled(32), scaled(28)), HIT_CMD, CMD_APPEAR, 0);
            y += scaled(36);
            add_hit(box(g_sheet.left + scaled(16), y, g_sheet.right - g_sheet.left - scaled(32), scaled(28)), HIT_CMD, CMD_ENGINE, 0);
            y += scaled(36);
            add_hit(box(g_sheet.left + scaled(16), y, g_sheet.right - g_sheet.left - scaled(32), scaled(28)), HIT_CMD, CMD_SHIELD, 0);
            y += scaled(32);
            add_hit(box(g_sheet.left + scaled(16), y, g_sheet.right - g_sheet.left - scaled(32), scaled(28)), HIT_CMD, CMD_ARCHIVE, 0);
            y += scaled(36);
            add_hit(box(g_sheet.left + scaled(16), y, g_sheet.right - g_sheet.left - scaled(32), scaled(28)), HIT_CMD, CMD_LAYOUT, 0);
        } else {
            for (int i = 0; i < count; i++) {
                RECT row = box(g_sheet.left + scaled(8), y, g_sheet.right - g_sheet.left - scaled(16) - (g_ui.sheet == 2 ? scaled(28) : 0), scaled(40));
                add_hit(row, HIT_SHEET, i, g_ui.sheet);
                if (g_ui.sheet == 2) add_hit(box(g_sheet.right - scaled(32), y + scaled(8), scaled(22), scaled(22)), HIT_DEL, rows[i].id, 0);
                y += scaled(42);
            }
        }
    }
    if (g_dev.right > g_dev.left) {
        add_hit(box(g_dev.right - scaled(92), g_dev.top + scaled(2), scaled(84), scaled(24)), HIT_CMD, CMD_DEV, 0);
    }
    seek_web_apply_bounds();
    InvalidateRect(g_ui.hwnd, NULL, FALSE);
}

static const char *cmd_glyph(int cmd) {
    switch (cmd) {
    case CMD_BACK: return "<";
    case CMD_FWD: return ">";
    case CMD_RELOAD: return "R";
    case CMD_FOLD: return "=";
    case CMD_PLUS: return "+";
    case CMD_SPLIT: return "#";
    case CMD_BM: return "B";
    case CMD_HIST: return "H";
    case CMD_DOWN: return "D";
    case CMD_DEV: return "</>";
    case CMD_GEAR: return "*";
    case CMD_STAR: return "B";
    case CMD_ADD_SPACE: return "+";
    default: return "";
    }
}

void seek_chrome_paint(HDC dc, RECT client) {
    sync_theme();
    fill_rect(dc, client, frame());
    COLORREF tint = space_colour(g_ui.colour);
    RECT band = client;
    band.bottom = band.top + scaled(g_ui.sidebar && !g_ui.folded ? client.bottom : 88);
    if (g_ui.sidebar && !g_ui.folded) band.right = g_side.right;
    else band.bottom = g_top.bottom > 0 ? g_top.bottom : scaled(8);
    fill_rect(dc, band, tint);
    fill_rect(dc, g_ui.sidebar && !g_ui.folded ? g_side : g_top, frame());
    round_fill(dc, g_addr_rect, scaled(16), g_ui.dark ? RGB(48, 48, 52) : RGB(255, 255, 255), hair());
    const char *mark = !g_ui.has_url ? "S" : (g_ui.secure ? "L" : "W");
    RECT mark_r = box(g_addr_rect.left + scaled(8), g_addr_rect.top, scaled(18), g_addr_rect.bottom - g_addr_rect.top);
    draw_text(dc, mark_r, mark, g_ui.font_small, g_ui.secure ? ink() : muted(), DT_CENTER);
    if (g_ui.progress > 0.02 && g_ui.progress < 0.98) {
        RECT bar = g_addr_rect;
        bar.top = bar.bottom - scaled(3);
        bar.right = bar.left + (int)((bar.right - bar.left) * g_ui.progress);
        fill_rect(dc, bar, RGB(36, 120, 220));
    }
    for (int i = 0; i < g_hit_n; i++) {
        Hit hit = g_hits[i];
        int hot = i == g_ui.hover;
        if (hit.kind == HIT_CMD) {
            if (hot) round_fill(dc, hit.r, scaled(12), g_ui.dark ? RGB(58, 58, 62) : RGB(232, 232, 236), hair());
            const char *glyph = hit.aux == 1 ? "x" : cmd_glyph((int)hit.id);
            if ((int)hit.id == CMD_STAR) glyph = g_ui.bookmarked ? "*" : "+";
            draw_text(dc, hit.r, glyph, g_ui.font_small, (int)hit.id == CMD_STAR && g_ui.bookmarked ? amber() : ink(), DT_CENTER);
        } else if (hit.kind == HIT_TAB) {
            const SeekItem *tab = NULL;
            for (int t = 0; t < g_ui.tab_n; t++) if (g_ui.tabs[t].id == hit.id) tab = &g_ui.tabs[t];
            int selected = tab && (tab->selected || tab->id == g_ui.selected);
            if (selected || hot) round_fill(dc, hit.r, scaled(14), selected ? (g_ui.dark ? RGB(58, 58, 64) : RGB(255, 255, 255)) : (g_ui.dark ? RGB(46, 46, 50) : RGB(236, 236, 239)), hair());
            char letter[2] = {'?', 0};
            const char *label = "New Tab";
            if (tab) {
                label = tab->title && tab->title[0] ? tab->title : "New Tab";
                const char *src = tab->title && tab->title[0] ? tab->title : (tab->url ? tab->url : "?");
                letter[0] = src[0] ? src[0] : '?';
            }
            if (hit.aux) draw_text(dc, hit.r, letter, g_ui.font_bold, ink(), DT_CENTER);
            else {
                RECT text = hit.r;
                text.left += scaled(10);
                text.right -= scaled(8);
                draw_text(dc, text, label, selected ? g_ui.font_bold : g_ui.font, selected ? ink() : muted(), DT_LEFT);
            }
        } else if (hit.kind == HIT_SPACE) {
            int index = (int)hit.id;
            int selected = index == g_ui.space_index;
            if (selected || hot) round_fill(dc, hit.r, scaled(12), selected ? (g_ui.dark ? RGB(58, 58, 64) : RGB(255, 255, 255)) : frame(), hair());
            RECT dot = box(hit.r.left + scaled(6), hit.r.top + scaled(8), scaled(8), scaled(8));
            fill_rect(dc, dot, space_colour(index >= 0 && index < g_ui.space_n ? g_ui.spaces[index].colour : 0));
            RECT text = hit.r;
            text.left += scaled(18);
            const char *name = (index >= 0 && index < g_ui.space_n && g_ui.spaces[index].name) ? g_ui.spaces[index].name : "Space";
            draw_text(dc, text, name, g_ui.font_small, ink(), DT_LEFT);
        }
    }
    if (g_dev.right > g_dev.left) {
        fill_rect(dc, g_dev, g_ui.dark ? RGB(32, 36, 32) : RGB(232, 242, 232));
        draw_text(dc, g_dev, "Developer mode    Ctrl+Shift+R reloads from origin", g_ui.font_small, ink(), DT_LEFT);
        RECT dev_btn = box(g_dev.right - scaled(92), g_dev.top + scaled(2), scaled(84), scaled(24));
        draw_text(dc, dev_btn, "Inspector", g_ui.font_small, ink(), DT_CENTER);
    }
    if (g_find.right > g_find.left) {
        round_fill(dc, g_find, scaled(12), ground(), hair());
    }
    if (g_sheet.right > g_sheet.left) {
        round_fill(dc, g_sheet, scaled(16), ground(), hair());
        const char *title = "Panel";
        if (g_ui.sheet == 1) title = "Downloads";
        else if (g_ui.sheet == 2) title = "Bookmarks";
        else if (g_ui.sheet == 3) title = "History";
        else if (g_ui.sheet == 4) title = "Settings";
        RECT head = g_sheet;
        head.left += scaled(16);
        head.bottom = head.top + scaled(36);
        draw_text(dc, head, title, g_ui.font_bold, ink(), DT_LEFT);
        if (g_ui.sheet == 4) {
            char appear[64];
            _snprintf(appear, sizeof(appear), "Appearance: %s", g_ui.appearance ? g_ui.appearance : "system");
            char engine[64];
            _snprintf(engine, sizeof(engine), "Search: %s", g_ui.engine ? g_ui.engine : "duckduckgo");
            char shield[64];
            _snprintf(shield, sizeof(shield), "Shield: %s", g_ui.shield ? "on" : "off");
            char archive[64];
            _snprintf(archive, sizeof(archive), "Auto-archive: %s", g_ui.archive ? "on" : "off");
            const char *lines[] = {appear, engine, shield, archive, g_ui.sidebar ? "Layout: sidebar" : "Layout: top bar"};
            int y = g_sheet.top + scaled(44);
            for (int i = 0; i < 5; i++) {
                RECT row = box(g_sheet.left + scaled(16), y, g_sheet.right - g_sheet.left - scaled(32), scaled(28));
                draw_text(dc, row, lines[i], g_ui.font, ink(), DT_LEFT);
                y += (i >= 2 && i <= 3) ? scaled(32) : scaled(36);
            }
        } else {
            const SeekItem *rows = g_ui.sheet == 1 ? g_ui.downloads : (g_ui.sheet == 2 ? g_ui.bookmarks : g_ui.history);
            int count = g_ui.sheet == 1 ? g_ui.download_n : (g_ui.sheet == 2 ? g_ui.bookmark_n : g_ui.history_n);
            if (count == 0) {
                RECT empty = g_sheet;
                empty.top += scaled(70);
                draw_text(dc, empty, g_ui.sheet == 1 ? "No downloads yet" : (g_ui.sheet == 2 ? "No bookmarks yet" : "No history yet"), g_ui.font, muted(), DT_CENTER);
            }
            int y = g_sheet.top + scaled(44);
            for (int i = 0; i < count; i++) {
                RECT row = box(g_sheet.left + scaled(12), y, g_sheet.right - g_sheet.left - scaled(24), scaled(36));
                const char *primary = rows[i].title && rows[i].title[0] ? rows[i].title : (rows[i].name ? rows[i].name : rows[i].url);
                const char *secondary = g_ui.sheet == 1 ? rows[i].path : rows[i].url;
                RECT a = row;
                a.bottom = a.top + scaled(18);
                RECT b = row;
                b.top = a.bottom;
                draw_text(dc, a, primary ? primary : "", g_ui.font, ink(), DT_LEFT);
                draw_text(dc, b, secondary ? secondary : "", g_ui.font_small, muted(), DT_LEFT);
                y += scaled(42);
            }
        }
    }
    if (!seek_web_ready()) {
        RECT msg = g_ui.content;
        const char *err = seek_web_error();
        draw_text(dc, msg, err && err[0] ? err : "Starting WebView2...", g_ui.font, muted(), DT_CENTER);
    }
    (void)wash();
}

int seek_chrome_mouse(int x, int y, int right) {
    int index = hit_at(x, y);
    if (index < 0) return 0;
    Hit hit = g_hits[index];
    if (right && hit.kind == HIT_TAB) {
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, 1, L"Pin Tab");
        AppendMenuW(menu, MF_STRING, 2, L"Duplicate Tab");
        AppendMenuW(menu, MF_STRING, 3, L"Copy Address");
        AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
        AppendMenuW(menu, MF_STRING, 4, L"Close Tab");
        POINT pt = {x, y};
        ClientToScreen(g_ui.hwnd, &pt);
        int pick = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y, 0, g_ui.hwnd, NULL);
        DestroyMenu(menu);
        const SeekItem *tab = NULL;
        for (int i = 0; i < g_ui.tab_n; i++) if (g_ui.tabs[i].id == hit.id) tab = &g_ui.tabs[i];
        if (pick == 1) seek_set_event(SEEK_PIN, hit.id, 0, "", "");
        else if (pick == 2 && tab) seek_set_event(SEEK_NEW, 0, 0, tab->url ? tab->url : "about:blank", "");
        else if (pick == 3 && tab) seek_clipboard_set(tab->url ? tab->url : "");
        else if (pick == 4) seek_set_event(SEEK_CLOSE, hit.id, 0, "", "");
        return 1;
    }
    if (right) return 0;
    if (hit.kind == HIT_CMD) {
        if (hit.aux == 1) {
            g_ui.sheet = 0;
            seek_chrome_layout();
            return 1;
        }
        seek_chrome_command((int)hit.id);
        return 1;
    }
    if (hit.kind == HIT_TAB) {
        seek_set_event(SEEK_TAB, hit.id, 0, "", "");
        return 1;
    }
    if (hit.kind == HIT_SPACE) {
        const char *name = (hit.id >= 0 && hit.id < g_ui.space_n && g_ui.spaces[hit.id].name) ? g_ui.spaces[hit.id].name : "";
        seek_set_event(SEEK_SPACE, hit.id, 0, name, "");
        return 1;
    }
    if (hit.kind == HIT_SHEET) {
        const SeekItem *rows = hit.aux == 1 ? g_ui.downloads : (hit.aux == 2 ? g_ui.bookmarks : g_ui.history);
        int count = hit.aux == 1 ? g_ui.download_n : (hit.aux == 2 ? g_ui.bookmark_n : g_ui.history_n);
        if (hit.id >= 0 && hit.id < count) {
            if (hit.aux == 1) seek_reveal_path(rows[hit.id].path ? rows[hit.id].path : "");
            else if (rows[hit.id].url) seek_set_event(SEEK_ADDRESS, 0, 0, rows[hit.id].url, "");
        }
        return 1;
    }
    if (hit.kind == HIT_DEL) {
        seek_set_event(SEEK_DELETE_BOOKMARK, hit.id, 0, "", "");
        return 1;
    }
    return 0;
}

static void copy_item_field(char **slot, const SeekJson *obj, const char *key) {
    seek_copy(slot, seek_json_str(obj, key, ""));
}

void seek_chrome_apply(const char *json) {
    SeekJson *root = seek_json_parse(json);
    if (!root || root->kind != SEEK_J_OBJ) {
        seek_json_free(root);
        return;
    }
    g_ui.sidebar = strcmp(seek_json_str(root, "layout", "sidebar"), "top") != 0;
    g_ui.folded = seek_json_bool(root, "folded", 0);
    g_ui.private_mode = seek_json_bool(root, "private", 0);
    g_ui.shield = seek_json_bool(root, "shield", 1);
    g_ui.archive = seek_json_bool(root, "archive_on", 1);
    g_ui.bookmarked = seek_json_bool(root, "bookmarked", 0);
    g_ui.developer = seek_json_bool(root, "developer", 0);
    g_ui.zoom = (int)seek_json_num(root, "zoom", 100);
    g_ui.javascript = seek_json_bool(root, "javascript", 1);
    g_ui.selected = seek_json_num(root, "selected", 0);
    g_ui.colour = (int)seek_json_num(root, "colour", 0);
    g_ui.space_index = (int)seek_json_num(root, "space_index", 0);
    seek_copy(&g_ui.address, seek_json_str(root, "address", ""));
    seek_copy(&g_ui.title, seek_json_str(root, "title", "Seek"));
    seek_copy(&g_ui.engine, seek_json_str(root, "engine", "duckduckgo"));
    seek_copy(&g_ui.appearance, seek_json_str(root, "appearance", "system"));
    seek_copy(&g_ui.css, seek_json_str(root, "css", ""));
    seek_copy(&g_ui.store, seek_json_str(root, "store", "default"));
    seek_copy(&g_ui.grad_start, seek_json_str(root, "grad_start", ""));
    seek_copy(&g_ui.grad_end, seek_json_str(root, "grad_end", ""));
    const SeekJson *peek = seek_json_get(root, "peek");
    if (peek && peek->kind == SEEK_J_STR && peek->s && peek->s[0]) seek_copy(&g_ui.peek, peek->s);
    else seek_copy(&g_ui.peek, NULL);
    g_ui.has_url = g_ui.address && g_ui.address[0] && strcmp(g_ui.address, "about:blank") != 0;
    g_ui.secure = g_ui.address && strncmp(g_ui.address, "https://", 8) == 0;

    seek_clear_items(g_ui.tabs, g_ui.tab_n);
    g_ui.tab_n = 0;
    const SeekJson *tabs = seek_json_get(root, "tabs");
    int tn = seek_json_len(tabs);
    if (tn > SEEK_TAB_MAX) tn = SEEK_TAB_MAX;
    for (int i = 0; i < tn; i++) {
        const SeekJson *item = seek_json_at(tabs, i);
        g_ui.tabs[i].id = seek_json_num(item, "id", 0);
        copy_item_field(&g_ui.tabs[i].title, item, "title");
        copy_item_field(&g_ui.tabs[i].url, item, "url");
        g_ui.tabs[i].pinned = seek_json_bool(item, "pinned", 0);
        g_ui.tabs[i].selected = seek_json_bool(item, "selected", 0);
        g_ui.tab_n++;
    }
    seek_clear_items(g_ui.spaces, g_ui.space_n);
    g_ui.space_n = 0;
    const SeekJson *spaces = seek_json_get(root, "spaces");
    int sn = seek_json_len(spaces);
    if (sn > SEEK_SPACE_MAX) sn = SEEK_SPACE_MAX;
    for (int i = 0; i < sn; i++) {
        const SeekJson *item = seek_json_at(spaces, i);
        g_ui.spaces[i].id = seek_json_num(item, "id", 0);
        copy_item_field(&g_ui.spaces[i].name, item, "name");
        g_ui.spaces[i].colour = (int)seek_json_num(item, "colour", 0);
        g_ui.space_n++;
    }
    seek_clear_items(g_ui.profiles, g_ui.profile_n);
    g_ui.profile_n = 0;
    const SeekJson *profiles = seek_json_get(root, "profiles");
    int pn = seek_json_len(profiles);
    if (pn > SEEK_LIST_MAX) pn = SEEK_LIST_MAX;
    for (int i = 0; i < pn; i++) {
        const SeekJson *item = seek_json_at(profiles, i);
        g_ui.profiles[i].id = seek_json_num(item, "id", 0);
        copy_item_field(&g_ui.profiles[i].name, item, "name");
        g_ui.profile_n++;
    }
    seek_clear_items(g_ui.downloads, g_ui.download_n);
    g_ui.download_n = 0;
    const SeekJson *downloads = seek_json_get(root, "downloads");
    int dn = seek_json_len(downloads);
    if (dn > SEEK_LIST_MAX) dn = SEEK_LIST_MAX;
    for (int i = 0; i < dn; i++) {
        const SeekJson *item = seek_json_at(downloads, i);
        copy_item_field(&g_ui.downloads[i].name, item, "filename");
        copy_item_field(&g_ui.downloads[i].title, item, "filename");
        copy_item_field(&g_ui.downloads[i].path, item, "path");
        g_ui.download_n++;
    }
    seek_clear_items(g_ui.bookmarks, g_ui.bookmark_n);
    g_ui.bookmark_n = 0;
    const SeekJson *bookmarks = seek_json_get(root, "bookmarks");
    int bn = seek_json_len(bookmarks);
    if (bn > SEEK_LIST_MAX) bn = SEEK_LIST_MAX;
    for (int i = 0; i < bn; i++) {
        const SeekJson *item = seek_json_at(bookmarks, i);
        g_ui.bookmarks[i].id = seek_json_num(item, "id", 0);
        copy_item_field(&g_ui.bookmarks[i].title, item, "title");
        copy_item_field(&g_ui.bookmarks[i].url, item, "url");
        g_ui.bookmark_n++;
    }
    seek_clear_items(g_ui.history, g_ui.history_n);
    g_ui.history_n = 0;
    const SeekJson *history = seek_json_get(root, "history");
    int hn = seek_json_len(history);
    if (hn > SEEK_LIST_MAX) hn = SEEK_LIST_MAX;
    for (int i = 0; i < hn; i++) {
        const SeekJson *item = seek_json_at(history, i);
        copy_item_field(&g_ui.history[i].title, item, "title");
        copy_item_field(&g_ui.history[i].url, item, "url");
        g_ui.history_n++;
    }
    const SeekJson *panes = seek_json_get(root, "panes");
    int pane_n = seek_json_len(panes);
    if (pane_n < 1) pane_n = 1;
    if (pane_n > SEEK_PANE_MAX) pane_n = SEEK_PANE_MAX;
    g_ui.pane_n = pane_n;
    for (int i = 0; i < pane_n; i++) {
        const SeekJson *pane = seek_json_at(panes, i);
        const char *url = pane ? seek_json_str(pane, "url", "about:blank") : (g_ui.address ? g_ui.address : "about:blank");
        seek_copy(&g_ui.pane_url[i], url);
        seek_web_store(i, g_ui.store ? g_ui.store : "default", g_ui.private_mode);
        seek_web_load(i, url);
    }
    seek_web_css(0, g_ui.css ? g_ui.css : "");
    if (g_ui.peek && g_ui.peek[0]) seek_web_peek(g_ui.peek);
    if (g_ui.hwnd) {
        wchar_t *title = seek_widen(g_ui.title ? g_ui.title : "Seek");
        SetWindowTextW(g_ui.hwnd, title ? title : L"Seek");
        free(title);
    }
    if (g_ui.addr && GetFocus() != g_ui.addr) {
        wchar_t *addr = seek_widen(g_ui.has_url ? g_ui.address : "");
        SetWindowTextW(g_ui.addr, addr ? addr : L"");
        free(addr);
    }
    seek_json_free(root);
    sync_theme();
    seek_chrome_layout();
}

static void html_escape(const char *src, char *dest, size_t cap) {
    size_t w = 0;
    for (const char *p = src ? src : ""; *p && w + 6 < cap; p++) {
        const char *rep = NULL;
        if (*p == '&') rep = "&amp;";
        else if (*p == '<') rep = "&lt;";
        else if (*p == '>') rep = "&gt;";
        else if (*p == '"') rep = "&quot;";
        if (rep) {
            size_t n = strlen(rep);
            memcpy(dest + w, rep, n);
            w += n;
        } else dest[w++] = *p;
    }
    dest[w] = 0;
}

void seek_blank_html(wchar_t *buf, size_t cap) {
    if (!buf || cap == 0) return;
    buf[0] = 0;
    char tiles[4096];
    tiles[0] = 0;
    int shown = 0;
    for (int i = 0; i < g_ui.bookmark_n && shown < 6; i++) {
        const char *url = g_ui.bookmarks[i].url ? g_ui.bookmarks[i].url : "";
        if (!url[0] || strcmp(url, "about:blank") == 0) continue;
        char eu[512], et[256];
        html_escape(url, eu, sizeof(eu));
        html_escape(g_ui.bookmarks[i].title && g_ui.bookmarks[i].title[0] ? g_ui.bookmarks[i].title : url, et, sizeof(et));
        char one[900];
        _snprintf(one, sizeof(one), "<a class='tile' href='%s'><span class='lbl'>%s</span></a>", eu, et);
        if (strlen(tiles) + strlen(one) + 1 < sizeof(tiles)) strcat(tiles, one);
        shown++;
    }
    const char *space = "";
    if (g_ui.space_index >= 0 && g_ui.space_index < g_ui.space_n && g_ui.spaces[g_ui.space_index].name)
        space = g_ui.spaces[g_ui.space_index].name;
    char es[128];
    char badge[180];
    html_escape(space, es, sizeof(es));
    badge[0] = 0;
    if (es[0]) _snprintf(badge, sizeof(badge), "<div class='sub'>%s</div>", es);
    const char *bg = g_ui.dark ? "#18181a" : "#fafafb";
    const char *fg = g_ui.dark ? "#f0f0f2" : "#161618";
    const char *muted_c = g_ui.dark ? "#8e8e93" : "#6e6e73";
    char html[42000];
    _snprintf(html, sizeof(html),
        "<!doctype html><html><head><meta charset='utf-8'><style>"
        "html,body{height:100%%;margin:0;background:%s;color:%s;font:14px Segoe UI,sans-serif}"
        "main{height:100%%;display:flex;align-items:center;justify-content:center}"
        ".wrap{max-width:560px;text-align:center}"
        "h1{font-size:32px;font-weight:600;margin:0 0 8px}"
        ".sub{color:%s}"
        ".tiles{display:flex;flex-wrap:wrap;gap:8px;justify-content:center;margin:22px 0}"
        ".tile{padding:8px 12px;border-radius:10px;background:rgba(127,127,127,.12);color:inherit;text-decoration:none}"
        ".hint{display:inline-block;margin:4px;padding:4px 8px;border-radius:7px;background:rgba(127,127,127,.12);color:%s;font-size:12px}"
        "</style></head><body><main><div class='wrap'>%s<h1>Seek</h1>"
        "<p class='sub'>Press Ctrl+L to search or enter an address</p>"
        "<div class='tiles'>%s</div>"
        "<div><span class='hint'>Ctrl+T New Tab</span><span class='hint'>Ctrl+F Find</span>"
        "<span class='hint'>Ctrl+Alt+N Split</span><span class='hint'>Ctrl+Shift+S Layout</span></div>"
        "</div></main></body></html>",
        bg, fg, muted_c, muted_c, badge, tiles);
    wchar_t *wide = seek_widen(html);
    if (wide) {
        wcsncpy(buf, wide, cap - 1);
        buf[cap - 1] = 0;
        free(wide);
    }
}

LRESULT CALLBACK seek_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_CREATE:
        seek_chrome_create(hwnd);
        return 0;
    case WM_SIZE:
        if (wp != SIZE_MINIMIZED) seek_chrome_layout();
        return 0;
    case WM_DPICHANGED: {
        g_ui.dpi = HIWORD(wp);
        rebuild_fonts();
        RECT *nr = (RECT *)lp;
        SetWindowPos(hwnd, NULL, nr->left, nr->top, nr->right - nr->left, nr->bottom - nr->top, SWP_NOZORDER | SWP_NOACTIVATE);
        seek_chrome_layout();
        return 0;
    }
    case WM_ERASEBKGND:
        return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        RECT client;
        GetClientRect(hwnd, &client);
        HDC mem = CreateCompatibleDC(dc);
        HBITMAP bm = CreateCompatibleBitmap(dc, client.right > 0 ? client.right : 1, client.bottom > 0 ? client.bottom : 1);
        HGDIOBJ old = SelectObject(mem, bm);
        seek_chrome_paint(mem, client);
        BitBlt(dc, 0, 0, client.right, client.bottom, mem, 0, 0, SRCCOPY);
        SelectObject(mem, old);
        DeleteObject(bm);
        DeleteDC(mem);
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_MOUSEMOVE: {
        int next = hit_at(GET_X_LPARAM(lp), GET_Y_LPARAM(lp));
        if (next != g_ui.hover) {
            g_ui.hover = next;
            InvalidateRect(hwnd, NULL, FALSE);
        }
        TRACKMOUSEEVENT ev;
        ev.cbSize = sizeof(ev);
        ev.dwFlags = TME_LEAVE;
        ev.hwndTrack = hwnd;
        TrackMouseEvent(&ev);
        return 0;
    }
    case WM_MOUSELEAVE:
        g_ui.hover = -1;
        InvalidateRect(hwnd, NULL, FALSE);
        return 0;
    case WM_LBUTTONDOWN:
        SetFocus(hwnd);
        seek_chrome_mouse(GET_X_LPARAM(lp), GET_Y_LPARAM(lp), 0);
        return 0;
    case WM_RBUTTONDOWN:
        seek_chrome_mouse(GET_X_LPARAM(lp), GET_Y_LPARAM(lp), 1);
        return 0;
    case WM_COMMAND:
        if (HIWORD(wp) == 0) seek_chrome_command(LOWORD(wp));
        return 0;
    case WM_KEYDOWN:
        if (seek_accel((int)wp)) return 0;
        break;
    case WM_CTLCOLOREDIT: {
        HDC edc = (HDC)wp;
        SetTextColor(edc, ink());
        SetBkMode(edc, TRANSPARENT);
        return (LRESULT)(g_edit_brush ? g_edit_brush : GetStockObject(WHITE_BRUSH));
    }
    case WM_DESTROY:
        g_quit = 1;
        PostQuitMessage(0);
        return 0;
    default:
        break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}
