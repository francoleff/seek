#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <Security/Security.h>
#import <sqlite3.h>
#import "seek.h"

static int g_kind = SEEK_IDLE;
static int64_t g_id = 0;
static int g_flag = 0;
static char g_text[4096];
static char g_title[1024];
static char g_secret[1024];
static char g_home[1024];
static int g_started = 0;
static int g_quit = 0;
static int g_smoke = 0;
static NSTimeInterval g_smoke_until = 0;

static NSString *json_quote(NSString *s) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:@[s ?: @""] options:0 error:nil];
    NSString *arr = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (arr.length >= 2) return [arr substringWithRange:NSMakeRange(1, arr.length - 2)];
    return @"\"\"";
}

static void set_event(int kind, int64_t ident, int flag, NSString *text, NSString *title) {
    g_kind = kind;
    g_id = ident;
    g_flag = flag;
    const char *t = text.UTF8String ?: "";
    const char *n = title.UTF8String ?: "";
    strncpy(g_text, t, sizeof(g_text) - 1);
    g_text[sizeof(g_text) - 1] = 0;
    strncpy(g_title, n, sizeof(g_title) - 1);
    g_title[sizeof(g_title) - 1] = 0;
}

@interface SeekPane : NSObject <WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate>
@property NSInteger index;
@property (strong) WKWebView *web;
@property (copy) NSString *storeId;
@property BOOL privateMode;
@end

@interface SeekApp : NSObject <NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property (strong) NSWindow *window;
@property (strong) NSView *root;
@property (strong) NSView *sidebar;
@property (strong) NSView *topbar;
@property (strong) NSView *stage;
@property (strong) NSTextField *address;
@property (strong) NSTextField *status;
@property (strong) NSTableView *tabs;
@property (strong) NSPopUpButton *spaces;
@property (strong) NSPopUpButton *profiles;
@property (strong) NSButton *shieldBtn;
@property (strong) NSView *devBar;
@property (strong) NSView *peekHost;
@property (strong) WKWebView *peekWeb;
@property (strong) NSMutableArray<SeekPane *> *panes;
@property (strong) NSMutableArray<NSDictionary *> *tabRows;
@property (strong) WKContentRuleList *ruleList;
@property (strong) NSMutableDictionary<NSString *, WKWebsiteDataStore *> *stores;
@property BOOL sidebarLayout;
@property BOOL sidebarFolded;
@property BOOL shieldOn;
@property (copy) NSString *pendingCSS;
@end

static SeekApp *g_app;

@implementation SeekPane
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    NSString *url = webView.URL.absoluteString ?: @"";
    NSString *title = webView.title ?: @"";
    set_event(SEEK_NAVIGATED, self.index, 0, url, title);
    if (g_app.pendingCSS.length) {
        NSString *js = [NSString stringWithFormat:
            @"(function(){var s=document.getElementById('seek-css'); if(!s){s=document.createElement('style'); s.id='seek-css'; document.documentElement.appendChild(s);} s.textContent=%@;})()",
            json_quote(g_app.pendingCSS)];
        [webView evaluateJavaScript:js completionHandler:nil];
    }
}
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    if (action.modifierFlags & NSEventModifierFlagShift && action.navigationType == WKNavigationTypeLinkActivated) {
        NSString *url = action.request.URL.absoluteString ?: @"";
        set_event(SEEK_PEEK, self.index, 1, url, @"");
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    decisionHandler(WKNavigationActionPolicyAllow);
}
- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)windowFeatures {
    NSString *url = action.request.URL.absoluteString ?: @"";
    if (action.modifierFlags & NSEventModifierFlagShift) {
        set_event(SEEK_PEEK, self.index, 1, url, @"");
    } else {
        set_event(SEEK_NEW, 0, 0, url, @"");
    }
    return nil;
}
- (void)webView:(WKWebView *)webView navigationAction:(WKNavigationAction *)navigationAction didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}
- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response suggestedFilename:(NSString *)suggestedFilename completionHandler:(void (^)(NSURL *))completionHandler {
    NSURL *dir = [[NSFileManager defaultManager] URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dest = [dir URLByAppendingPathComponent:suggestedFilename ?: @"download"];
    set_event(SEEK_DOWNLOAD, 0, 0, dest.path, suggestedFilename);
    completionHandler(dest);
}
@end

@implementation SeekApp
- (instancetype)init {
    self = [super init];
    _panes = [NSMutableArray array];
    _tabRows = [NSMutableArray array];
    _stores = [NSMutableDictionary dictionary];
    _sidebarLayout = YES;
    _shieldOn = YES;
    _pendingCSS = @"";
    return self;
}

- (WKWebsiteDataStore *)storeFor:(NSString *)ident privateMode:(BOOL)priv {
    if (priv) return [WKWebsiteDataStore nonPersistentDataStore];
    if (ident.length == 0 || [ident isEqualToString:@"default"]) return [WKWebsiteDataStore defaultDataStore];
    WKWebsiteDataStore *found = self.stores[ident];
    if (found) return found;
    if (@available(macOS 14.0, *)) {
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:uuid_from(ident)];
        found = [WKWebsiteDataStore dataStoreForIdentifier:uuid];
    } else {
        found = [WKWebsiteDataStore defaultDataStore];
    }
    self.stores[ident] = found;
    return found;
}

static NSString *uuid_from(NSString *ident) {
    // Stable UUID-looking id from the store key.
    NSUInteger h = ident.hash;
    return [NSString stringWithFormat:@"00000000-0000-4000-8000-%012lx", (unsigned long)(h & 0xffffffffffff)];
}

- (SeekPane *)paneAt:(NSInteger)i store:(NSString *)store priv:(BOOL)priv {
    while ((NSInteger)self.panes.count <= i) {
        SeekPane *p = [SeekPane new];
        p.index = self.panes.count;
        p.storeId = store ?: @"default";
        p.privateMode = priv;
        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = [self storeFor:p.storeId privateMode:priv];
        if (self.ruleList && self.shieldOn) [cfg.userContentController addContentRuleList:self.ruleList];
        p.web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100) configuration:cfg];
        p.web.navigationDelegate = p;
        p.web.UIDelegate = p;
        p.web.allowsBackForwardNavigationGestures = YES;
        if (@available(macOS 13.3, *)) p.web.inspectable = YES;
        [self.panes addObject:p];
        [self.stage addSubview:p.web];
    }
    return self.panes[i];
}

- (void)layout {
    NSRect b = self.root.bounds;
    CGFloat side = (self.sidebarLayout && !self.sidebarFolded) ? 240 : 0;
    CGFloat top = self.sidebarLayout ? 44 : 76;
    self.sidebar.hidden = side == 0;
    self.sidebar.frame = NSMakeRect(0, 0, side, b.size.height);
    self.topbar.frame = NSMakeRect(side, b.size.height - top, b.size.width - side, top);
    self.stage.frame = NSMakeRect(side, 0, b.size.width - side, b.size.height - top);
    self.address.frame = NSMakeRect(12, self.sidebarLayout ? 8 : 40, self.topbar.bounds.size.width - 24, 28);
    self.spaces.frame = NSMakeRect(8, self.sidebar.bounds.size.height - 36, 140, 26);
    self.profiles.frame = NSMakeRect(150, self.sidebar.bounds.size.height - 36, 80, 26);
    self.tabs.frame = NSMakeRect(0, 0, side, self.sidebar.bounds.size.height - 44);
    NSInteger n = MAX(1, (NSInteger)self.panes.count);
    NSRect sb = self.stage.bounds;
    if (n == 1) {
        self.panes[0].web.frame = sb;
    } else if (n == 2) {
        self.panes[0].web.frame = NSMakeRect(0, 0, sb.size.width / 2, sb.size.height);
        self.panes[1].web.frame = NSMakeRect(sb.size.width / 2, 0, sb.size.width / 2, sb.size.height);
    } else if (n == 3) {
        self.panes[0].web.frame = NSMakeRect(0, 0, sb.size.width / 2, sb.size.height);
        self.panes[1].web.frame = NSMakeRect(sb.size.width / 2, sb.size.height / 2, sb.size.width / 2, sb.size.height / 2);
        self.panes[2].web.frame = NSMakeRect(sb.size.width / 2, 0, sb.size.width / 2, sb.size.height / 2);
    } else {
        CGFloat w = sb.size.width / 2, h = sb.size.height / 2;
        self.panes[0].web.frame = NSMakeRect(0, h, w, h);
        self.panes[1].web.frame = NSMakeRect(w, h, w, h);
        self.panes[2].web.frame = NSMakeRect(0, 0, w, h);
        self.panes[3].web.frame = NSMakeRect(w, 0, w, h);
    }
    for (NSInteger i = n; i < (NSInteger)self.panes.count; i++) self.panes[i].web.hidden = YES;
    for (NSInteger i = 0; i < n && i < (NSInteger)self.panes.count; i++) self.panes[i].web.hidden = NO;
    self.peekHost.frame = NSInsetRect(self.stage.frame, 40, 40);
    self.peekWeb.frame = self.peekHost.bounds;
    self.devBar.frame = NSMakeRect(NSMaxX(self.stage.frame) - 280, 12, 268, 32);
}

- (void)build {
    NSRect frame = NSMakeRect(80, 80, 1200, 800);
    self.window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"Seek";
    self.window.delegate = self;
    self.root = [[NSView alloc] initWithFrame:frame];
    self.window.contentView = self.root;
    self.sidebar = [[NSView alloc] initWithFrame:NSZeroRect];
    self.topbar = [[NSView alloc] initWithFrame:NSZeroRect];
    self.stage = [[NSView alloc] initWithFrame:NSZeroRect];
    [self.root addSubview:self.sidebar];
    [self.root addSubview:self.topbar];
    [self.root addSubview:self.stage];

    self.spaces = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.profiles = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.spaces setTarget:self]; [self.spaces setAction:@selector(spaceChanged:)];
    [self.profiles setTarget:self]; [self.profiles setAction:@selector(profileChanged:)];
    [self.sidebar addSubview:self.spaces];
    [self.sidebar addSubview:self.profiles];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.tabs = [[NSTableView alloc] initWithFrame:NSZeroRect];
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"tab"];
    col.width = 220;
    [self.tabs addTableColumn:col];
    self.tabs.headerView = nil;
    self.tabs.dataSource = self;
    self.tabs.delegate = self;
    self.tabs.target = self;
    self.tabs.action = @selector(tabClicked:);
    scroll.documentView = self.tabs;
    scroll.hasVerticalScroller = YES;
    scroll.frame = NSMakeRect(0, 0, 240, 700);
    [self.sidebar addSubview:scroll];

    self.address = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.address.placeholderString = @"Search or enter address";
    self.address.delegate = self;
    [self.topbar addSubview:self.address];

    self.peekHost = [[NSView alloc] initWithFrame:NSZeroRect];
    self.peekHost.hidden = YES;
    self.peekHost.wantsLayer = YES;
    self.peekHost.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    WKWebViewConfiguration *pcfg = [WKWebViewConfiguration new];
    self.peekWeb = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:pcfg];
    [self.peekHost addSubview:self.peekWeb];
    [self.root addSubview:self.peekHost];

    self.devBar = [[NSView alloc] initWithFrame:NSZeroRect];
    self.devBar.hidden = YES;
    NSButton *insp = [NSButton buttonWithTitle:@"Inspector" target:self action:@selector(openInspector:)];
    NSButton *hard = [NSButton buttonWithTitle:@"Reload Origin" target:self action:@selector(reloadOrigin:)];
    insp.frame = NSMakeRect(4, 4, 100, 24);
    hard.frame = NSMakeRect(110, 4, 120, 24);
    [self.devBar addSubview:insp];
    [self.devBar addSubview:hard];
    [self.root addSubview:self.devBar];

    [self paneAt:0 store:@"default" priv:NO];
    [self layout];
    [self.window makeKeyAndOrderFront:nil];
    [self buildMenu];
}

- (void)buildMenu {
    NSMenu *menubar = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [menubar addItem:appItem];
    NSMenu *appMenu = [NSMenu new];
    [appMenu addItemWithTitle:@"Quit Seek" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    NSMenuItem *fileItem = [NSMenuItem new];
    [menubar addItem:fileItem];
    NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
    [file addItemWithTitle:@"New Tab" action:@selector(menuNew:) keyEquivalent:@"t"];
    [file addItemWithTitle:@"Close Tab" action:@selector(menuClose:) keyEquivalent:@"w"];
    [file addItemWithTitle:@"Reopen Tab" action:@selector(menuReopen:) keyEquivalent:@"T"];
    fileItem.submenu = file;

    NSMenuItem *viewItem = [NSMenuItem new];
    [menubar addItem:viewItem];
    NSMenu *view = [[NSMenu alloc] initWithTitle:@"View"];
    [view addItemWithTitle:@"Toggle Layout" action:@selector(menuLayout:) keyEquivalent:@"S"];
    [view addItemWithTitle:@"Split View" action:@selector(menuSplit:) keyEquivalent:@"n"];
    [[view itemAtIndex:1] setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagOption];
    viewItem.submenu = view;

    NSMenuItem *histItem = [NSMenuItem new];
    [menubar addItem:histItem];
    NSMenu *hist = [[NSMenu alloc] initWithTitle:@"History"];
    [hist addItemWithTitle:@"Show History" action:@selector(menuHistory:) keyEquivalent:@"y"];
    histItem.submenu = hist;

    NSMenuItem *bmItem = [NSMenuItem new];
    [menubar addItem:bmItem];
    NSMenu *bm = [[NSMenu alloc] initWithTitle:@"Bookmarks"];
    [bm addItemWithTitle:@"Bookmark This Page" action:@selector(menuBookmark:) keyEquivalent:@"b"];
    [[bm itemAtIndex:0] setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagShift];
    bmItem.submenu = bm;

    [NSApp setMainMenu:menubar];
}

- (BOOL)windowShouldClose:(NSWindow *)sender { set_event(SEEK_QUIT, 0, 0, @"", @""); g_quit = 1; return YES; }
- (void)controlTextDidEndEditing:(NSNotification *)obj {
    if (obj.object == self.address) set_event(SEEK_ADDRESS, 0, 0, self.address.stringValue, @"");
}
- (void)tabClicked:(id)sender {
    NSInteger row = self.tabs.selectedRow;
    if (row >= 0 && row < (NSInteger)self.tabRows.count) {
        NSNumber *tid = self.tabRows[row][@"id"];
        set_event(SEEK_TAB, tid.longLongValue, 0, @"", @"");
    }
}
- (void)spaceChanged:(id)sender { set_event(SEEK_SPACE, self.spaces.indexOfSelectedItem, 0, self.spaces.titleOfSelectedItem ?: @"", @""); }
- (void)profileChanged:(id)sender { set_event(SEEK_PROFILE, self.profiles.indexOfSelectedItem, 0, self.profiles.titleOfSelectedItem ?: @"", @""); }
- (void)menuNew:(id)sender { set_event(SEEK_NEW, 0, 0, @"about:blank", @""); }
- (void)menuClose:(id)sender { set_event(SEEK_CLOSE, 0, 0, @"", @""); }
- (void)menuReopen:(id)sender { set_event(SEEK_REOPEN, 0, 0, @"", @""); }
- (void)menuLayout:(id)sender { set_event(SEEK_LAYOUT, 0, 0, @"", @""); }
- (void)menuSplit:(id)sender { set_event(SEEK_SPLIT, 0, 0, @"", @""); }
- (void)menuHistory:(id)sender { set_event(SEEK_SHORTCUT, 0, 0, @"history", @""); }
- (void)menuBookmark:(id)sender { set_event(SEEK_BOOKMARK, 0, 0, @"", @""); }
- (void)openInspector:(id)sender { set_event(SEEK_DEV, 0, 1, @"inspector", @""); }
- (void)reloadOrigin:(id)sender { set_event(SEEK_RELOAD, 0, 1, @"", @""); }

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.tabRows.count; }
- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    NSDictionary *t = self.tabRows[row];
    NSString *title = t[@"title"] ?: t[@"url"] ?: @"Tab";
    if ([t[@"pinned"] boolValue]) title = [@"★ " stringByAppendingString:title];
    return title;
}

- (void)applyJSON:(NSString *)json {
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return;
    self.sidebarLayout = ![obj[@"layout"] isEqual:@"top"];
    self.sidebarFolded = [obj[@"folded"] boolValue];
    NSString *addr = obj[@"address"] ?: @"";
    if (![self.address currentEditor]) self.address.stringValue = addr;
    self.window.title = obj[@"title"] ?: @"Seek";
    [self.tabRows removeAllObjects];
    for (NSDictionary *t in obj[@"tabs"] ?: @[]) [self.tabRows addObject:t];
    [self.tabs reloadData];
    [self.spaces removeAllItems];
    for (NSDictionary *s in obj[@"spaces"] ?: @[]) [self.spaces addItemWithTitle:s[@"name"] ?: @"Space"];
    NSInteger si = [obj[@"space_index"] integerValue];
    if (si >= 0 && si < self.spaces.numberOfItems) [self.spaces selectItemAtIndex:si];
    [self.profiles removeAllItems];
    for (NSDictionary *p in obj[@"profiles"] ?: @[]) [self.profiles addItemWithTitle:p[@"name"] ?: @"Profile"];
    NSArray *panes = obj[@"panes"] ?: @[];
    NSString *store = obj[@"store"] ?: @"default";
    BOOL priv = [obj[@"private"] boolValue];
    NSInteger i = 0;
    for (NSDictionary *pane in panes) {
        SeekPane *p = [self paneAt:i store:store priv:priv];
        NSString *url = pane[@"url"] ?: @"about:blank";
        if (![p.web.URL.absoluteString isEqualToString:url] && url.length) {
            NSURL *u = [NSURL URLWithString:url];
            if (u) [p.web loadRequest:[NSURLRequest requestWithURL:u]];
            else [p.web loadHTMLString:@"<html><body></body></html>" baseURL:nil];
        }
        i++;
    }
    if (panes.count == 0) {
        SeekPane *p = [self paneAt:0 store:store priv:priv];
        if (!p.web.URL) [p.web loadHTMLString:@"<html><body style='font:14px -apple-system;padding:40px'>Seek</body></html>" baseURL:nil];
    }
    NSString *peek = obj[@"peek"];
    if ([peek isKindOfClass:[NSString class]] && peek.length) {
        self.peekHost.hidden = NO;
        [self.peekWeb loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:peek]]];
    } else {
        self.peekHost.hidden = YES;
    }
    self.devBar.hidden = ![obj[@"developer"] boolValue];
    self.pendingCSS = obj[@"css"] ?: @"";
    [self layout];
}
@end

static sqlite3 *g_db = NULL;
static sqlite3_stmt *g_stmt = NULL;
static NSMutableArray<NSArray<NSString *> *> *g_rows;

int seek_start(void) {
    @autoreleasepool {
        g_smoke = getenv("SEEK_SMOKE") != NULL;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        g_app = [SeekApp new];
        [g_app build];
        [NSApp finishLaunching];
        [NSApp activateIgnoringOtherApps:YES];
        g_started = 1;
        if (g_smoke) g_smoke_until = [NSDate date].timeIntervalSince1970 + 1.2;
        const char *home = getenv("HOME");
        strncpy(g_home, home ? home : "/tmp", sizeof(g_home) - 1);
    }
    return 0;
}

int seek_poll(void) {
    if (!g_started) return SEEK_QUIT;
    @autoreleasepool {
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:0.02];
        while (true) {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
            if (!ev) break;
            if (ev.type == NSEventTypeKeyDown) {
                NSEventModifierFlags f = ev.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
                NSString *chars = ev.charactersIgnoringModifiers.lowercaseString ?: @"";
                if ((f & NSEventModifierFlagCommand) && chars.length) {
                    int flag = 0;
                    if (f & NSEventModifierFlagShift) flag |= 1;
                    if (f & NSEventModifierFlagOption) flag |= 2;
                    if (f & NSEventModifierFlagControl) flag |= 4;
                    set_event(SEEK_SHORTCUT, 0, flag, chars, @"");
                }
            }
            [NSApp sendEvent:ev];
        }
        [NSApp updateWindows];
        if (g_quit) return SEEK_QUIT;
        if (g_smoke && [NSDate date].timeIntervalSince1970 >= g_smoke_until) return SEEK_QUIT;
        int kind = g_kind;
        g_kind = SEEK_IDLE;
        return kind;
    }
}

int64_t seek_event_id(void) { return g_id; }
int seek_event_flag(void) { return g_flag; }
const char *seek_event_text(void) { return g_text; }
const char *seek_event_title(void) { return g_title; }

void seek_render(const char *json) {
    if (!g_app || !json) return;
    @autoreleasepool { [g_app applyJSON:[NSString stringWithUTF8String:json]]; }
}

void seek_load(int pane, const char *url) {
    if (!g_app || !url) return;
    SeekPane *p = [g_app paneAt:pane store:@"default" priv:NO];
    NSURL *u = [NSURL URLWithString:[NSString stringWithUTF8String:url]];
    if (u) [p.web loadRequest:[NSURLRequest requestWithURL:u]];
}

void seek_eval(int pane, const char *js) {
    if (!g_app || !js) return;
    SeekPane *p = [g_app paneAt:pane store:@"default" priv:NO];
    [p.web evaluateJavaScript:[NSString stringWithUTF8String:js] completionHandler:nil];
}
void seek_back(int pane) { if (g_app) [[g_app paneAt:pane store:@"default" priv:NO].web goBack]; }
void seek_forward(int pane) { if (g_app) [[g_app paneAt:pane store:@"default" priv:NO].web goForward]; }
void seek_reload(int pane, int from_origin) {
    if (!g_app) return;
    WKWebView *w = [g_app paneAt:pane store:@"default" priv:NO].web;
    if (from_origin) [w reloadFromOrigin]; else [w reload];
}
void seek_find(int pane, const char *text) {
    if (!g_app || !text) return;
    WKWebView *w = [g_app paneAt:pane store:@"default" priv:NO].web;
    if (@available(macOS 13.0, *)) {
        [w findString:[NSString stringWithUTF8String:text] withConfiguration:[WKFindConfiguration new] completionHandler:^(WKFindResult *r) { (void)r; }];
    }
}
void seek_set_shield(const char *json, int enabled) {
    if (!g_app || !json) return;
    g_app.shieldOn = enabled;
    NSString *ident = @"seek.shield";
    NSString *src = [NSString stringWithUTF8String:json];
    [[WKContentRuleListStore defaultStore] compileContentRuleListForIdentifier:ident encodedContentRuleList:src completionHandler:^(WKContentRuleList *list, NSError *error) {
        if (list) g_app.ruleList = list;
        (void)error;
    }];
}
void seek_apply_css(int pane, const char *css) {
    if (!g_app) return;
    g_app.pendingCSS = css ? [NSString stringWithUTF8String:css] : @"";
    SeekPane *p = [g_app paneAt:pane store:@"default" priv:NO];
    NSString *js = [NSString stringWithFormat:
        @"(function(){var s=document.getElementById('seek-css'); if(!s){s=document.createElement('style'); s.id='seek-css'; document.documentElement.appendChild(s);} s.textContent=%@;})()",
        json_quote(g_app.pendingCSS)];
    [p.web evaluateJavaScript:js completionHandler:nil];
}
void seek_set_store(int pane, const char *store_id, int private_mode) {
    (void)pane; (void)store_id; (void)private_mode;
}
void seek_inspector(int pane) {
    if (!g_app) return;
    WKWebView *w = [g_app paneAt:pane store:@"default" priv:NO].web;
    if (@available(macOS 13.3, *)) w.inspectable = YES;
}
void seek_quit(void) { g_quit = 1; }

int seek_keychain_save(const char *host, const char *user, const char *password) {
    if (!host || !user || !password) return -1;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassInternetPassword,
        (__bridge id)kSecAttrServer: [NSString stringWithUTF8String:host],
        (__bridge id)kSecAttrAccount: [NSString stringWithUTF8String:user],
        (__bridge id)kSecAttrLabel: @"Seek",
        (__bridge id)kSecValueData: [[NSString stringWithUTF8String:password] dataUsingEncoding:NSUTF8StringEncoding],
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
    return SecItemAdd((__bridge CFDictionaryRef)query, NULL) == errSecSuccess ? 0 : -1;
}

const char *seek_keychain_get(const char *host, const char *user) {
    g_secret[0] = 0;
    if (!host || !user) return g_secret;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassInternetPassword,
        (__bridge id)kSecAttrServer: [NSString stringWithUTF8String:host],
        (__bridge id)kSecAttrAccount: [NSString stringWithUTF8String:user],
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef out = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &out) == errSecSuccess && out) {
        NSData *data = CFBridgingRelease(out);
        NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
        strncpy(g_secret, s.UTF8String ?: "", sizeof(g_secret) - 1);
    }
    return g_secret;
}

int seek_sqlite_history(const char *path, const char *sql) {
    seek_sqlite_close();
    g_rows = [NSMutableArray array];
    if (!path || !sql) return 0;
    if (sqlite3_open_v2(path, &g_db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) return 0;
    if (sqlite3_prepare_v2(g_db, sql, -1, &g_stmt, NULL) != SQLITE_OK) return 0;
    while (sqlite3_step(g_stmt) == SQLITE_ROW) {
        int cols = sqlite3_column_count(g_stmt);
        NSMutableArray *row = [NSMutableArray array];
        for (int c = 0; c < cols; c++) {
            const unsigned char *t = sqlite3_column_text(g_stmt, c);
            [row addObject:t ? [NSString stringWithUTF8String:(const char *)t] : @""];
        }
        [g_rows addObject:row];
    }
    return (int)g_rows.count;
}
const char *seek_sqlite_text(int row, int col) {
    static char buf[2048];
    buf[0] = 0;
    if (!g_rows || row < 0 || row >= (int)g_rows.count) return buf;
    NSArray *r = g_rows[row];
    if (col < 0 || col >= (int)r.count) return buf;
    strncpy(buf, [r[col] UTF8String] ?: "", sizeof(buf) - 1);
    return buf;
}
int seek_sqlite_rows(void) { return g_rows ? (int)g_rows.count : 0; }
void seek_sqlite_close(void) {
    if (g_stmt) { sqlite3_finalize(g_stmt); g_stmt = NULL; }
    if (g_db) { sqlite3_close(g_db); g_db = NULL; }
    g_rows = nil;
}
const char *seek_home(void) { return g_home; }
int seek_smoke(void) { return g_smoke; }
