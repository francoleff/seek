/* WebView2 host: profiles, navigation, find, CSS, downloads, and request blocking. */
#include "seek_internal.h"
#include "seek_shield.h"

#include <shlobj.h>
#include <shlwapi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <WebView2.h>

typedef struct SeekBox {
    const void *lpVtbl;
    LONG ref;
    int pane;
    int gen;
} SeekBox;

typedef struct SeekPane {
    ICoreWebView2Controller *controller;
    ICoreWebView2 *web;
    int ready;
    int creating;
    int generation;
    int priv;
    char *store;
    char *css;
    wchar_t *wanted;
} SeekPane;

static ICoreWebView2Environment *g_env = NULL;
static SeekPane g_panes[SEEK_PANE_MAX];
static SeekPane g_peek;
static HWND g_host = NULL;
static char g_error[640];
static int g_env_failed = 0;
static HMODULE g_loader = NULL;
static double g_zoom = 1.0;
static BOOL g_javascript = TRUE;

typedef HRESULT (STDMETHODCALLTYPE *CreateEnvFn)(
    PCWSTR browserExecutableFolder,
    PCWSTR userDataFolder,
    ICoreWebView2EnvironmentOptions *environmentOptions,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *environmentCreatedHandler);
static CreateEnvFn g_create_env = NULL;

static ULONG STDMETHODCALLTYPE box_add(IUnknown *self) {
    return (ULONG)InterlockedIncrement(&((SeekBox *)self)->ref);
}
static ULONG STDMETHODCALLTYPE box_rel(IUnknown *self) {
    return (ULONG)InterlockedDecrement(&((SeekBox *)self)->ref);
}

#define SEEK_VT(IFACE, QI_FN, INVOKE_FN)                                                        \
    {                                                                                           \
        (HRESULT(STDMETHODCALLTYPE *)(IFACE *, REFIID, void **))(QI_FN),                        \
        (ULONG(STDMETHODCALLTYPE *)(IFACE *))(box_add),                                         \
        (ULONG(STDMETHODCALLTYPE *)(IFACE *))(box_rel),                                         \
        (INVOKE_FN)                                                                             \
    }

#define BOX_QI(name, iid_expr)                                                                  \
    static HRESULT STDMETHODCALLTYPE name(IUnknown *self, REFIID riid, void **out) {            \
        if (!out) return E_POINTER;                                                             \
        if (IsEqualIID(riid, &(iid_expr)) || IsEqualIID(riid, &IID_IUnknown)) {                 \
            box_add(self);                                                                      \
            *out = self;                                                                        \
            return S_OK;                                                                        \
        }                                                                                       \
        *out = NULL;                                                                            \
        return E_NOINTERFACE;                                                                   \
    }

static void note_hr(const char *what, HRESULT hr) {
    _snprintf(g_error, sizeof(g_error),
        "%s (0x%08lX). Install the Evergreen WebView2 Runtime, then run build.ps1 so WebView2Loader.dll is next to Seek.exe.",
        what, (unsigned long)hr);
}

static SeekPane *pane_of(int pane) {
    if (pane < 0) return &g_peek;
    if (pane >= SEEK_PANE_MAX) pane = 0;
    return &g_panes[pane];
}

static void exec_js(SeekPane *pane, const wchar_t *js);

BOX_QI(script_qi, IID_ICoreWebView2ExecuteScriptCompletedHandler)
static HRESULT STDMETHODCALLTYPE script_invoke(ICoreWebView2ExecuteScriptCompletedHandler *self, HRESULT error, LPCWSTR result) {
    (void)self;
    (void)error;
    (void)result;
    return S_OK;
}
static const ICoreWebView2ExecuteScriptCompletedHandlerVtbl SCRIPT_VT =
    SEEK_VT(ICoreWebView2ExecuteScriptCompletedHandler, script_qi, script_invoke);
static SeekBox g_script_box = {&SCRIPT_VT, 1, 0};

BOX_QI(devtools_qi, IID_ICoreWebView2CallDevToolsProtocolMethodCompletedHandler)
static HRESULT STDMETHODCALLTYPE devtools_invoke(ICoreWebView2CallDevToolsProtocolMethodCompletedHandler *self, HRESULT error, LPCWSTR result) {
    (void)self;
    (void)error;
    (void)result;
    return S_OK;
}
static const ICoreWebView2CallDevToolsProtocolMethodCompletedHandlerVtbl DEVTOOLS_VT =
    SEEK_VT(ICoreWebView2CallDevToolsProtocolMethodCompletedHandler, devtools_qi, devtools_invoke);
static SeekBox g_devtools_box = {&DEVTOOLS_VT, 1, 0};

static void emit_location(int pane, ICoreWebView2 *web) {
    if (pane != 0 || !web) return;
    LPWSTR uri = NULL;
    LPWSTR title = NULL;
    ICoreWebView2_get_Source(web, &uri);
    ICoreWebView2_get_DocumentTitle(web, &title);
    char *u = seek_narrow(uri ? uri : L"");
    char *t = seek_narrow(title ? title : L"");
    const char *url = (u && u[0]) ? u : "about:blank";
    if (strcmp(url, "about:blank") != 0) seek_set_event(SEEK_NAVIGATED, pane, 0, url, t ? t : "");
    CoTaskMemFree(uri);
    CoTaskMemFree(title);
    free(u);
    free(t);
    seek_chrome_progress(1);
}

static wchar_t *js_string(const char *text) {
    wchar_t *wide = seek_widen(text ? text : "");
    if (!wide) return NULL;
    size_t n = wcslen(wide);
    wchar_t *out = (wchar_t *)malloc((n * 2 + 3) * sizeof(wchar_t));
    if (!out) {
        free(wide);
        return NULL;
    }
    size_t w = 0;
    out[w++] = L'"';
    for (size_t i = 0; i < n; i++) {
        wchar_t c = wide[i];
        if (c == L'\\' || c == L'"') {
            out[w++] = L'\\';
            out[w++] = c;
        } else if (c == L'\n') {
            out[w++] = L'\\';
            out[w++] = L'n';
        } else if (c == L'\r') {
            out[w++] = L'\\';
            out[w++] = L'r';
        } else {
            out[w++] = c;
        }
    }
    out[w++] = L'"';
    out[w] = 0;
    free(wide);
    return out;
}

static void apply_css(SeekPane *pane) {
    if (!pane || !pane->web) return;
    const char *site = pane->css ? pane->css : "";
    const char *extra = seek_shield_css();
    size_t n = strlen(site) + strlen(extra) + 8;
    char *all = (char *)malloc(n);
    if (!all) return;
    _snprintf(all, n, "%s\n%s", extra, site);
    wchar_t *quoted = js_string(all);
    free(all);
    if (!quoted) return;
    size_t jn = wcslen(quoted) + 180;
    wchar_t *js = (wchar_t *)malloc(jn * sizeof(wchar_t));
    if (js) {
        _snwprintf(js, jn,
            L"(function(){var s=document.getElementById('seek-css');"
            L"if(!s){s=document.createElement('style');s.id='seek-css';"
            L"(document.head||document.documentElement).appendChild(s);}s.textContent=%s;})()",
            quoted);
        exec_js(pane, js);
        free(js);
    }
    free(quoted);
}

BOX_QI(nav_qi, IID_ICoreWebView2NavigationCompletedEventHandler)
static HRESULT STDMETHODCALLTYPE nav_invoke(ICoreWebView2NavigationCompletedEventHandler *self, ICoreWebView2 *sender, ICoreWebView2NavigationCompletedEventArgs *args) {
    (void)args;
    SeekBox *box = (SeekBox *)self;
    emit_location(box->pane, sender);
    apply_css(pane_of(box->pane));
    return S_OK;
}
static const ICoreWebView2NavigationCompletedEventHandlerVtbl NAV_VT =
    SEEK_VT(ICoreWebView2NavigationCompletedEventHandler, nav_qi, nav_invoke);

BOX_QI(src_qi, IID_ICoreWebView2SourceChangedEventHandler)
static HRESULT STDMETHODCALLTYPE src_invoke(ICoreWebView2SourceChangedEventHandler *self, ICoreWebView2 *sender, ICoreWebView2SourceChangedEventArgs *args) {
    (void)args;
    emit_location(((SeekBox *)self)->pane, sender);
    return S_OK;
}
static const ICoreWebView2SourceChangedEventHandlerVtbl SRC_VT =
    SEEK_VT(ICoreWebView2SourceChangedEventHandler, src_qi, src_invoke);

BOX_QI(popup_qi, IID_ICoreWebView2NewWindowRequestedEventHandler)
static HRESULT STDMETHODCALLTYPE popup_invoke(ICoreWebView2NewWindowRequestedEventHandler *self, ICoreWebView2 *sender, ICoreWebView2NewWindowRequestedEventArgs *args) {
    (void)self;
    (void)sender;
    LPWSTR uri = NULL;
    ICoreWebView2NewWindowRequestedEventArgs_get_Uri(args, &uri);
    ICoreWebView2NewWindowRequestedEventArgs_put_Handled(args, TRUE);
    char *url = seek_narrow(uri ? uri : L"");
    int shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
    seek_set_event(shift ? SEEK_PEEK : SEEK_NEW, 0, shift, url ? url : "", "");
    CoTaskMemFree(uri);
    free(url);
    return S_OK;
}
static const ICoreWebView2NewWindowRequestedEventHandlerVtbl POPUP_VT =
    SEEK_VT(ICoreWebView2NewWindowRequestedEventHandler, popup_qi, popup_invoke);

BOX_QI(accel_qi, IID_ICoreWebView2AcceleratorKeyPressedEventHandler)
static HRESULT STDMETHODCALLTYPE accel_invoke(ICoreWebView2AcceleratorKeyPressedEventHandler *self, ICoreWebView2Controller *sender, ICoreWebView2AcceleratorKeyPressedEventArgs *args) {
    (void)self;
    (void)sender;
    COREWEBVIEW2_KEY_EVENT_KIND kind = COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN;
    UINT vk = 0;
    ICoreWebView2AcceleratorKeyPressedEventArgs_get_KeyEventKind(args, &kind);
    ICoreWebView2AcceleratorKeyPressedEventArgs_get_VirtualKey(args, &vk);
    if (kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN) {
        if (seek_accel((int)vk)) ICoreWebView2AcceleratorKeyPressedEventArgs_put_Handled(args, TRUE);
    }
    return S_OK;
}
static const ICoreWebView2AcceleratorKeyPressedEventHandlerVtbl ACCEL_VT =
    SEEK_VT(ICoreWebView2AcceleratorKeyPressedEventHandler, accel_qi, accel_invoke);

BOX_QI(block_qi, IID_ICoreWebView2WebResourceRequestedEventHandler)
static HRESULT STDMETHODCALLTYPE block_invoke(ICoreWebView2WebResourceRequestedEventHandler *self, ICoreWebView2 *sender, ICoreWebView2WebResourceRequestedEventArgs *args) {
    (void)self;
    if (!seek_shield_enabled() || !g_env) return S_OK;
    ICoreWebView2WebResourceRequest *req = NULL;
    if (FAILED(ICoreWebView2WebResourceRequestedEventArgs_get_Request(args, &req)) || !req) return S_OK;
    LPWSTR uri = NULL;
    ICoreWebView2WebResourceRequest_get_Uri(req, &uri);
    LPWSTR page = NULL;
    if (sender) ICoreWebView2_get_Source(sender, &page);
    char *u = seek_narrow(uri ? uri : L"");
    char *p = seek_narrow(page ? page : L"");
    int block = seek_shield_block(u ? u : "", p ? p : "");
    free(u);
    free(p);
    CoTaskMemFree(uri);
    CoTaskMemFree(page);
    ICoreWebView2WebResourceRequest_Release(req);
    if (!block) return S_OK;
    static const BYTE empty = 0;
    IStream *stream = SHCreateMemStream(&empty, 0);
    if (!stream) return S_OK;
    ICoreWebView2WebResourceResponse *resp = NULL;
    HRESULT hr = ICoreWebView2Environment_CreateWebResourceResponse(g_env, stream, 403, L"Blocked", L"Content-Type: text/plain\r\n", &resp);
    if (SUCCEEDED(hr) && resp) {
        ICoreWebView2WebResourceRequestedEventArgs_put_Response(args, resp);
        ICoreWebView2WebResourceResponse_Release(resp);
    }
    IStream_Release(stream);
    return S_OK;
}
static const ICoreWebView2WebResourceRequestedEventHandlerVtbl BLOCK_VT =
    SEEK_VT(ICoreWebView2WebResourceRequestedEventHandler, block_qi, block_invoke);

typedef struct SeekDownloadWatch {
    const void *lpVtbl;
    LONG ref;
    ICoreWebView2DownloadOperation *op;
    EventRegistrationToken token;
    char *path;
    char *name;
    int finished;
} SeekDownloadWatch;

static ULONG STDMETHODCALLTYPE watch_add(IUnknown *self) {
    return (ULONG)InterlockedIncrement(&((SeekDownloadWatch *)self)->ref);
}
static ULONG STDMETHODCALLTYPE watch_rel(IUnknown *self) {
    SeekDownloadWatch *watch = (SeekDownloadWatch *)self;
    LONG n = InterlockedDecrement(&watch->ref);
    if (n == 0) {
        if (watch->op) ICoreWebView2DownloadOperation_Release(watch->op);
        free(watch->path);
        free(watch->name);
        free(watch);
    }
    return (ULONG)n;
}
static HRESULT STDMETHODCALLTYPE watch_qi(IUnknown *self, REFIID riid, void **out) {
    if (!out) return E_POINTER;
    if (IsEqualIID(riid, &IID_ICoreWebView2StateChangedEventHandler) || IsEqualIID(riid, &IID_IUnknown)) {
        watch_add(self);
        *out = self;
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static void finish_download_watch(SeekDownloadWatch *watch, int ok) {
    if (!watch || watch->finished) return;
    watch->finished = 1;
    seek_set_event(SEEK_DOWNLOAD_DONE, 0, ok ? 1 : 0, watch->path ? watch->path : "", watch->name ? watch->name : "download");
}

static HRESULT STDMETHODCALLTYPE watch_invoke(ICoreWebView2StateChangedEventHandler *self, ICoreWebView2DownloadOperation *sender, IUnknown *args) {
    (void)args;
    SeekDownloadWatch *watch = (SeekDownloadWatch *)self;
    ICoreWebView2DownloadOperation *op = sender ? sender : watch->op;
    if (!op || watch->finished) return S_OK;
    COREWEBVIEW2_DOWNLOAD_STATE state = COREWEBVIEW2_DOWNLOAD_STATE_IN_PROGRESS;
    if (FAILED(ICoreWebView2DownloadOperation_get_State(op, &state))) return S_OK;
    if (state == COREWEBVIEW2_DOWNLOAD_STATE_COMPLETED) {
        finish_download_watch(watch, 1);
    } else if (state == COREWEBVIEW2_DOWNLOAD_STATE_INTERRUPTED) {
        COREWEBVIEW2_DOWNLOAD_INTERRUPT_REASON reason = COREWEBVIEW2_DOWNLOAD_INTERRUPT_REASON_NONE;
        ICoreWebView2DownloadOperation_get_InterruptReason(op, &reason);
        if (reason != COREWEBVIEW2_DOWNLOAD_INTERRUPT_REASON_USER_PAUSED) finish_download_watch(watch, 0);
    }
    return S_OK;
}
static const ICoreWebView2StateChangedEventHandlerVtbl WATCH_VT = {
    (HRESULT(STDMETHODCALLTYPE *)(ICoreWebView2StateChangedEventHandler *, REFIID, void **))watch_qi,
    (ULONG(STDMETHODCALLTYPE *)(ICoreWebView2StateChangedEventHandler *))watch_add,
    (ULONG(STDMETHODCALLTYPE *)(ICoreWebView2StateChangedEventHandler *))watch_rel,
    watch_invoke
};

static int watch_download(ICoreWebView2DownloadOperation *op, const char *path, const char *name) {
    if (!op) return 0;
    SeekDownloadWatch *watch = (SeekDownloadWatch *)calloc(1, sizeof(*watch));
    if (!watch) return 0;
    watch->lpVtbl = &WATCH_VT;
    watch->ref = 1;
    ICoreWebView2DownloadOperation_AddRef(op);
    watch->op = op;
    seek_copy(&watch->path, path ? path : "");
    seek_copy(&watch->name, name ? name : "download");
    if (FAILED(ICoreWebView2DownloadOperation_add_StateChanged(op, (ICoreWebView2StateChangedEventHandler *)watch, &watch->token))) {
        watch_rel((IUnknown *)watch);
        return 0;
    }
    COREWEBVIEW2_DOWNLOAD_STATE state = COREWEBVIEW2_DOWNLOAD_STATE_IN_PROGRESS;
    if (SUCCEEDED(ICoreWebView2DownloadOperation_get_State(op, &state))) {
        if (state == COREWEBVIEW2_DOWNLOAD_STATE_COMPLETED) finish_download_watch(watch, 1);
        else if (state == COREWEBVIEW2_DOWNLOAD_STATE_INTERRUPTED) finish_download_watch(watch, 0);
    }
    return 1;
}

BOX_QI(down_qi, IID_ICoreWebView2DownloadStartingEventHandler)
static HRESULT STDMETHODCALLTYPE down_invoke(ICoreWebView2DownloadStartingEventHandler *self, ICoreWebView2 *sender, ICoreWebView2DownloadStartingEventArgs *args) {
    (void)self;
    (void)sender;
    LPWSTR suggested = NULL;
    ICoreWebView2DownloadStartingEventArgs_get_ResultFilePath(args, &suggested);
    wchar_t dest[MAX_PATH];
    seek_unique_download(suggested, dest, MAX_PATH);
    if (dest[0]) ICoreWebView2DownloadStartingEventArgs_put_ResultFilePath(args, dest);
    ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
    char *path = seek_narrow(dest);
    const wchar_t *leaf = dest[0] ? PathFindFileNameW(dest) : L"download";
    char *name = seek_narrow(leaf);
    ICoreWebView2DownloadOperation *op = NULL;
    ICoreWebView2DownloadStartingEventArgs_get_DownloadOperation(args, &op);
    LPWSTR uri = NULL;
    if (op) ICoreWebView2DownloadOperation_get_Uri(op, &uri);
    char *source = seek_narrow(uri ? uri : L"");
    const char *url = (source && source[0]) ? source : (path ? path : "");
    const char *filename = (name && name[0]) ? name : "download";
    seek_set_event(SEEK_DOWNLOAD, 0, 0, url, filename);
    if (!watch_download(op, path ? path : "", filename)) {
        seek_set_event(SEEK_DOWNLOAD_DONE, 0, dest[0] ? 1 : 0, path ? path : "", filename);
    }
    if (op) ICoreWebView2DownloadOperation_Release(op);
    CoTaskMemFree(suggested);
    CoTaskMemFree(uri);
    free(path);
    free(name);
    free(source);
    return S_OK;
}
static const ICoreWebView2DownloadStartingEventHandlerVtbl DOWN_VT =
    SEEK_VT(ICoreWebView2DownloadStartingEventHandler, down_qi, down_invoke);

static SeekBox *make_box(const void *vt, int pane, int gen) {
    SeekBox *box = (SeekBox *)calloc(1, sizeof(*box));
    if (!box) return NULL;
    box->lpVtbl = vt;
    box->ref = 1;
    box->pane = pane;
    box->gen = gen;
    return box;
}

static void wire(SeekPane *pane, int index) {
    if (!pane->web || !pane->controller) return;
    EventRegistrationToken token;
    SeekBox *nav = make_box(&NAV_VT, index, 0);
    SeekBox *src = make_box(&SRC_VT, index, 0);
    SeekBox *pop = make_box(&POPUP_VT, index, 0);
    SeekBox *accel = make_box(&ACCEL_VT, index, 0);
    SeekBox *block = make_box(&BLOCK_VT, index, 0);
    if (nav) ICoreWebView2_add_NavigationCompleted(pane->web, (ICoreWebView2NavigationCompletedEventHandler *)nav, &token);
    if (src) ICoreWebView2_add_SourceChanged(pane->web, (ICoreWebView2SourceChangedEventHandler *)src, &token);
    if (pop) ICoreWebView2_add_NewWindowRequested(pane->web, (ICoreWebView2NewWindowRequestedEventHandler *)pop, &token);
    if (accel) ICoreWebView2Controller_add_AcceleratorKeyPressed(pane->controller, (ICoreWebView2AcceleratorKeyPressedEventHandler *)accel, &token);
    if (block) {
        ICoreWebView2_add_WebResourceRequested(pane->web, (ICoreWebView2WebResourceRequestedEventHandler *)block, &token);
        ICoreWebView2_AddWebResourceRequestedFilter(pane->web, L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        ICoreWebView2_AddWebResourceRequestedFilter(pane->web, L"http://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        ICoreWebView2_AddWebResourceRequestedFilter(pane->web, L"https://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
    }
    ICoreWebView2_4 *web4 = NULL;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(pane->web, &IID_ICoreWebView2_4, (void **)&web4)) && web4) {
        SeekBox *down = make_box(&DOWN_VT, index, 0);
        if (down) ICoreWebView2_4_add_DownloadStarting(web4, (ICoreWebView2DownloadStartingEventHandler *)down, &token);
        ICoreWebView2_4_Release(web4);
    }
    ICoreWebView2Settings *settings = NULL;
    if (SUCCEEDED(ICoreWebView2_get_Settings(pane->web, &settings)) && settings) {
        ICoreWebView2Settings_put_AreDevToolsEnabled(settings, TRUE);
        ICoreWebView2Settings_put_IsStatusBarEnabled(settings, FALSE);
        ICoreWebView2Settings_put_IsScriptEnabled(settings, g_javascript);
        ICoreWebView2Settings_Release(settings);
    }
    if (pane->controller) ICoreWebView2Controller_put_ZoomFactor(pane->controller, g_zoom);
}

static void apply_view_prefs(SeekPane *pane) {
    if (!pane) return;
    if (pane->controller) ICoreWebView2Controller_put_ZoomFactor(pane->controller, g_zoom);
    if (!pane->web) return;
    ICoreWebView2Settings *settings = NULL;
    if (SUCCEEDED(ICoreWebView2_get_Settings(pane->web, &settings)) && settings) {
        ICoreWebView2Settings_put_IsScriptEnabled(settings, g_javascript);
        ICoreWebView2Settings_Release(settings);
    }
}

void seek_web_set_zoom(int64_t percent) {
    if (percent < 80) percent = 80;
    if (percent > 150) percent = 150;
    g_zoom = (double)percent / 100.0;
    for (int i = 0; i < SEEK_PANE_MAX; i++) apply_view_prefs(&g_panes[i]);
    apply_view_prefs(&g_peek);
}

void seek_web_set_javascript(int enabled) {
    g_javascript = enabled ? TRUE : FALSE;
    for (int i = 0; i < SEEK_PANE_MAX; i++) apply_view_prefs(&g_panes[i]);
    apply_view_prefs(&g_peek);
}

static void load_now(SeekPane *pane, const wchar_t *url) {
    if (!pane->web || !url) return;
    if (wcscmp(url, L"about:blank") == 0 || url[0] == 0) {
        wchar_t html[48000];
        seek_blank_html(html, sizeof(html) / sizeof(html[0]));
        ICoreWebView2_NavigateToString(pane->web, html);
        return;
    }
    LPWSTR cur = NULL;
    if (SUCCEEDED(ICoreWebView2_get_Source(pane->web, &cur)) && cur && _wcsicmp(cur, url) == 0) {
        CoTaskMemFree(cur);
        return;
    }
    CoTaskMemFree(cur);
    seek_chrome_progress(0.08);
    ICoreWebView2_Navigate(pane->web, url);
}

static void remember(SeekPane *pane, const char *url) {
    wchar_t *wide = seek_widen(url && url[0] ? url : "about:blank");
    free(pane->wanted);
    pane->wanted = wide;
}

static void flush_wanted(SeekPane *pane) {
    if (pane->ready && pane->wanted) load_now(pane, pane->wanted);
}

static void create_controller(int pane);

BOX_QI(ctrl_qi, IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler)
static HRESULT STDMETHODCALLTYPE ctrl_invoke(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *self, HRESULT hr, ICoreWebView2Controller *controller) {
    SeekBox *box = (SeekBox *)self;
    SeekPane *pane = pane_of(box->pane);
    if (pane->generation != box->gen) return S_OK;
    pane->creating = 0;
    if (FAILED(hr) || !controller) {
        note_hr("WebView2 could not create a browser view", hr);
        return S_OK;
    }
    ICoreWebView2Controller_AddRef(controller);
    pane->controller = controller;
    ICoreWebView2 *web = NULL;
    if (SUCCEEDED(ICoreWebView2Controller_get_CoreWebView2(controller, &web)) && web) pane->web = web;
    pane->ready = pane->web != NULL;
    wire(pane, box->pane);
    ICoreWebView2Controller_put_IsVisible(controller, FALSE);
    flush_wanted(pane);
    seek_chrome_layout();
    return S_OK;
}
static const ICoreWebView2CreateCoreWebView2ControllerCompletedHandlerVtbl CTRL_VT =
    SEEK_VT(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, ctrl_qi, ctrl_invoke);

static void sanitize_profile(const char *store, wchar_t *out, size_t out_n) {
    const char *src = (store && store[0] && strcmp(store, "default") != 0) ? store : "Default";
    size_t w = 0;
    for (const char *p = src; *p && w + 1 < out_n && w < 64; p++) {
        char c = *p;
        int ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
        out[w++] = ok ? (wchar_t)c : L'_';
    }
    if (w == 0) {
        wcscpy_s(out, out_n, L"Default");
        return;
    }
    out[w] = 0;
}

static void create_controller(int pane) {
    if (!g_env || !g_host) return;
    SeekPane *target = pane_of(pane);
    if (target->controller || target->creating) return;
    SeekBox *box = make_box(&CTRL_VT, pane, target->generation);
    if (!box) return;
    target->creating = 1;
    wchar_t profile[80];
    sanitize_profile(target->store, profile, 80);
    ICoreWebView2Environment10 *env10 = NULL;
    if (SUCCEEDED(ICoreWebView2Environment_QueryInterface(g_env, &IID_ICoreWebView2Environment10, (void **)&env10)) && env10) {
        ICoreWebView2ControllerOptions *opt = NULL;
        if (SUCCEEDED(ICoreWebView2Environment10_CreateCoreWebView2ControllerOptions(env10, &opt)) && opt) {
            ICoreWebView2ControllerOptions_put_ProfileName(opt, profile);
            ICoreWebView2ControllerOptions_put_IsInPrivateModeEnabled(opt, target->priv ? TRUE : FALSE);
            HRESULT hr = ICoreWebView2Environment10_CreateCoreWebView2ControllerWithOptions(
                env10, g_host, opt, (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *)box);
            ICoreWebView2ControllerOptions_Release(opt);
            if (SUCCEEDED(hr)) {
                ICoreWebView2Environment10_Release(env10);
                return;
            }
        }
        ICoreWebView2Environment10_Release(env10);
    }
    if (FAILED(ICoreWebView2Environment_CreateCoreWebView2Controller(
            g_env, g_host, (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *)box))) {
        target->creating = 0;
    }
}

BOX_QI(env_qi, IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler)
static HRESULT STDMETHODCALLTYPE env_invoke(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *self, HRESULT hr, ICoreWebView2Environment *env) {
    (void)self;
    if (FAILED(hr) || !env) {
        g_env_failed = 1;
        note_hr("WebView2 runtime is unavailable", hr);
        return S_OK;
    }
    ICoreWebView2Environment_AddRef(env);
    g_env = env;
    if (!g_panes[0].store) seek_copy(&g_panes[0].store, "Default");
    create_controller(0);
    return S_OK;
}
static const ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandlerVtbl ENV_VT =
    SEEK_VT(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, env_qi, env_invoke);

static HMODULE load_loader(void) {
    wchar_t path[MAX_PATH];
    if (GetModuleFileNameW(NULL, path, MAX_PATH)) {
        wchar_t *slash = wcsrchr(path, L'\\');
        if (slash) {
            wcscpy_s(slash + 1, MAX_PATH - (size_t)(slash + 1 - path), L"WebView2Loader.dll");
            HMODULE mod = LoadLibraryW(path);
            if (mod) return mod;
        }
    }
    return LoadLibraryW(L"WebView2Loader.dll");
}

static void ensure_dir(const wchar_t *path) {
    if (!path || !path[0]) return;
    SHCreateDirectoryExW(NULL, path, NULL);
}

int seek_web_init(HWND hwnd) {
    g_host = hwnd;
    g_error[0] = 0;
    g_loader = load_loader();
    if (!g_loader) {
        _snprintf(g_error, sizeof(g_error),
            "WebView2Loader.dll was not found next to Seek.exe. Run build.ps1 to copy it.");
        g_env_failed = 1;
        return -1;
    }
    g_create_env = (CreateEnvFn)GetProcAddress(g_loader, "CreateCoreWebView2EnvironmentWithOptions");
    if (!g_create_env) {
        note_hr("WebView2Loader.dll is missing CreateCoreWebView2EnvironmentWithOptions", E_FAIL);
        g_env_failed = 1;
        return -1;
    }
    wchar_t folder[MAX_PATH];
    wchar_t *home = seek_widen(seek_home_path());
    if (home && home[0]) {
        ensure_dir(home);
        _snwprintf(folder, MAX_PATH, L"%s\\WebView2", home);
    } else {
        wcscpy_s(folder, MAX_PATH, L"SeekWebView2");
    }
    free(home);
    ensure_dir(folder);
    SeekBox *box = make_box(&ENV_VT, 0, 0);
    HRESULT hr = g_create_env(NULL, folder, NULL, (ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *)box);
    if (FAILED(hr)) {
        note_hr("CreateCoreWebView2EnvironmentWithOptions failed", hr);
        g_env_failed = 1;
        return -1;
    }
    return 0;
}

int seek_web_ready(void) { return g_panes[0].ready; }
const char *seek_web_error(void) { return g_error; }

static void show_pane(SeekPane *pane, RECT rect, int visible) {
    if (!pane->controller) return;
    ICoreWebView2Controller_put_IsVisible(pane->controller, visible ? TRUE : FALSE);
    if (visible) ICoreWebView2Controller_put_Bounds(pane->controller, rect);
}

void seek_web_apply_bounds(void) {
    int peek = g_ui.peek && g_ui.peek[0];
    for (int i = 0; i < SEEK_PANE_MAX; i++) {
        int visible = !peek && i < g_ui.pane_n;
        show_pane(&g_panes[i], g_ui.panes[i], visible);
    }
    if (peek) {
        if (!g_peek.store) seek_copy(&g_peek.store, g_panes[0].store ? g_panes[0].store : "Default");
        g_peek.priv = g_ui.private_mode;
        if (!g_peek.controller) create_controller(-1);
        show_pane(&g_peek, g_ui.peek_page, 1);
    } else {
        show_pane(&g_peek, g_ui.peek_page, 0);
    }
}

void seek_web_load(int pane, const char *url) {
    if (pane < 0 || pane >= SEEK_PANE_MAX) return;
    SeekPane *target = &g_panes[pane];
    remember(target, url);
    if (!target->controller && g_env) create_controller(pane);
    flush_wanted(target);
}

void seek_web_peek(const char *url) {
    if (!url || !url[0]) return;
    if (!g_peek.store) seek_copy(&g_peek.store, g_panes[0].store ? g_panes[0].store : "Default");
    remember(&g_peek, url);
    if (!g_peek.controller && g_env) create_controller(-1);
    flush_wanted(&g_peek);
}

static void exec_js(SeekPane *pane, const wchar_t *js) {
    if (!pane || !pane->web || !js) return;
    ICoreWebView2_ExecuteScript(pane->web, js, (ICoreWebView2ExecuteScriptCompletedHandler *)&g_script_box);
}

void seek_web_eval(int pane, const char *js) {
    wchar_t *wide = seek_widen(js ? js : "");
    exec_js(pane_of(pane), wide);
    free(wide);
}

void seek_web_back(int pane) {
    SeekPane *target = pane_of(pane < 0 ? 0 : pane);
    if (target->web) ICoreWebView2_GoBack(target->web);
}
void seek_web_forward(int pane) {
    SeekPane *target = pane_of(pane < 0 ? 0 : pane);
    if (target->web) ICoreWebView2_GoForward(target->web);
}
void seek_web_reload(int pane, int from_origin) {
    SeekPane *target = pane_of(pane < 0 ? 0 : pane);
    if (!target->web) return;
    if (from_origin) {
        HRESULT hr = ICoreWebView2_CallDevToolsProtocolMethod(
            target->web, L"Page.reload", L"{\"ignoreCache\":true}",
            (ICoreWebView2CallDevToolsProtocolMethodCompletedHandler *)&g_devtools_box);
        if (FAILED(hr)) ICoreWebView2_Reload(target->web);
    } else {
        ICoreWebView2_Reload(target->web);
    }
}
void seek_web_find(int pane, const char *text) {
    if (!text || !text[0]) return;
    wchar_t *quoted = js_string(text);
    if (!quoted) return;
    wchar_t js[2048];
    _snwprintf(js, 2048, L"window.find(%s,false,false,true,false,true,false)", quoted);
    exec_js(pane_of(pane < 0 ? 0 : pane), js);
    free(quoted);
}
void seek_web_css(int pane, const char *css) {
    SeekPane *target = pane_of(pane < 0 ? 0 : pane);
    seek_copy(&target->css, css ? css : "");
    apply_css(target);
}
void seek_web_devtools(int pane) {
    SeekPane *target = pane_of(pane < 0 ? 0 : pane);
    if (!target->web) return;
    ICoreWebView2Settings *settings = NULL;
    if (SUCCEEDED(ICoreWebView2_get_Settings(target->web, &settings)) && settings) {
        ICoreWebView2Settings_put_AreDevToolsEnabled(settings, TRUE);
        ICoreWebView2Settings_Release(settings);
    }
    ICoreWebView2_OpenDevToolsWindow(target->web);
}

static void drop_view(SeekPane *pane) {
    pane->generation++;
    pane->ready = 0;
    pane->creating = 0;
    if (pane->controller) {
        ICoreWebView2Controller_Close(pane->controller);
        ICoreWebView2Controller_Release(pane->controller);
        pane->controller = NULL;
    }
    if (pane->web) {
        ICoreWebView2_Release(pane->web);
        pane->web = NULL;
    }
}

void seek_web_store(int pane, const char *store, int private_mode) {
    if (pane < 0 || pane >= SEEK_PANE_MAX) return;
    SeekPane *target = &g_panes[pane];
    char clean[80];
    const char *src = (store && store[0]) ? store : "default";
    size_t n = 0;
    for (; src[n] && n + 1 < sizeof(clean); n++) clean[n] = src[n];
    clean[n] = 0;
    if (target->store && strcmp(target->store, clean) == 0 && target->priv == private_mode && target->web) return;
    seek_copy(&target->store, clean);
    target->priv = private_mode;
    drop_view(target);
    if (g_env) create_controller(pane);
}
