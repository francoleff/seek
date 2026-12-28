#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <Security/Security.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <sqlite3.h>
#import <objc/runtime.h>
#import "seek.h"

static const CGFloat kSide = 232;
static const CGFloat kStrip = 52;
static const CGFloat kGap = 10;
static const CGFloat kRadius = 10;
static const CGFloat kPin = 34;
static const CGFloat kRow = 32;
static const CGFloat kField = 32;

typedef struct {
    int kind;
    int64_t ident;
    int flag;
    char text[4096];
    char title[1024];
} SeekEvent;

static SeekEvent g_queue[32];
static int g_q_head = 0;
static int g_q_count = 0;
static SeekEvent g_cur = { SEEK_IDLE, 0, 0, "", "" };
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

static void copy_event_text(char *dst, size_t cap, NSString *value) {
    const char *raw = value.UTF8String ?: "";
    strncpy(dst, raw, cap - 1);
    dst[cap - 1] = 0;
}

static void set_event(int kind, int64_t ident, int flag, NSString *text, NSString *title) {
    if (g_q_count >= 32) {
        g_q_head = (g_q_head + 1) % 32;
        g_q_count--;
    }
    SeekEvent *slot = &g_queue[(g_q_head + g_q_count) % 32];
    memset(slot, 0, sizeof(*slot));
    slot->kind = kind;
    slot->ident = ident;
    slot->flag = flag;
    copy_event_text(slot->text, sizeof(slot->text), text);
    copy_event_text(slot->title, sizeof(slot->title), title);
    g_q_count++;
}

static int take_event(void) {
    if (g_q_count == 0) {
        g_cur.kind = SEEK_IDLE;
        g_cur.ident = 0;
        g_cur.flag = 0;
        g_cur.text[0] = 0;
        g_cur.title[0] = 0;
        return SEEK_IDLE;
    }
    g_cur = g_queue[g_q_head];
    g_q_head = (g_q_head + 1) % 32;
    g_q_count--;
    return g_cur.kind;
}

static BOOL seek_dark(NSView *view) {
    NSAppearance *appearance = view.effectiveAppearance ?: NSApp.effectiveAppearance;
    NSAppearanceName name = [appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    return [name isEqualToString:NSAppearanceNameDarkAqua];
}

static NSColor *seek_pair(CGFloat light, CGFloat dark, NSView *view) {
    CGFloat v = seek_dark(view) ? dark : light;
    return [NSColor colorWithWhite:v alpha:1];
}

static NSColor *seek_ink(NSView *view) { return seek_pair(0.09, 0.93, view); }
static NSColor *seek_muted(NSView *view) { return seek_pair(0.45, 0.62, view); }
static NSColor *seek_ground(NSView *view) { return seek_pair(1.0, 0.11, view); }
static NSColor *seek_frame(NSView *view) { return seek_pair(0.955, 0.075, view); }
static NSColor *seek_wash(NSView *view) {
    return seek_dark(view) ? [NSColor colorWithWhite:1 alpha:0.10] : [NSColor colorWithWhite:0 alpha:0.063];
}
static NSColor *seek_hover(NSView *view) {
    return seek_dark(view) ? [NSColor colorWithWhite:1 alpha:0.06] : [NSColor colorWithWhite:0 alpha:0.035];
}
static NSColor *seek_hairline(NSView *view) {
    return seek_dark(view) ? [NSColor colorWithWhite:1 alpha:0.10] : [NSColor colorWithWhite:0 alpha:0.09];
}
static NSColor *seek_amber(void) {
    return [NSColor colorWithSRGBRed:0.96 green:0.65 blue:0.14 alpha:1.0];
}

static NSColor *seek_accent(NSString *name) {
    NSString *key = name.lowercaseString ?: @"system";
    if ([key isEqualToString:@"blue"]) return [NSColor colorWithSRGBRed:0.20 green:0.45 blue:0.95 alpha:1];
    if ([key isEqualToString:@"teal"]) return [NSColor colorWithSRGBRed:0.10 green:0.62 blue:0.62 alpha:1];
    if ([key isEqualToString:@"green"]) return [NSColor colorWithSRGBRed:0.18 green:0.62 blue:0.34 alpha:1];
    if ([key isEqualToString:@"amber"]) return seek_amber();
    if ([key isEqualToString:@"red"]) return [NSColor colorWithSRGBRed:0.86 green:0.28 blue:0.28 alpha:1];
    if ([key isEqualToString:@"violet"]) return [NSColor colorWithSRGBRed:0.52 green:0.36 blue:0.86 alpha:1];
    if ([key hasPrefix:@"#"]) {
        NSColor *hex = hex_color(key);
        if (hex) return hex;
    }
    return [NSColor controlAccentColor];
}
static void *kSeekKVO = &kSeekKVO;

static NSColor *hex_color(NSString *hex) {
    if (hex.length < 7 || ![hex hasPrefix:@"#"]) return nil;
    unsigned int v = 0;
    [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 0xff) / 255.0
                               green:((v >> 8) & 0xff) / 255.0
                                blue:(v & 0xff) / 255.0
                               alpha:1];
}

static NSColor *space_colour(NSInteger colour, BOOL dark) {
    static const CGFloat light[][3] = {
        {0.55, 0.62, 0.78}, {0.42, 0.55, 0.86}, {0.62, 0.48, 0.82},
        {0.82, 0.48, 0.58}, {0.86, 0.64, 0.38}, {0.42, 0.68, 0.52}, {0.38, 0.66, 0.70}
    };
    static const CGFloat dim[][3] = {
        {0.28, 0.34, 0.48}, {0.22, 0.32, 0.58}, {0.38, 0.26, 0.52},
        {0.52, 0.26, 0.34}, {0.52, 0.36, 0.18}, {0.20, 0.40, 0.30}, {0.18, 0.38, 0.42}
    };
    NSInteger i = colour < 0 ? 0 : colour % 7;
    const CGFloat *c = dark ? dim[i] : light[i];
    return [NSColor colorWithSRGBRed:c[0] green:c[1] blue:c[2] alpha:1];
}

static NSImage *symbol(NSString *name, CGFloat size) {
    NSImage *img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:name];
    if (!img) return nil;
    NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium];
    return [img imageWithSymbolConfiguration:cfg];
}

static NSString *host_of(NSString *url) {
    NSURL *u = [NSURL URLWithString:url ?: @""];
    return u.host ?: @"";
}

static NSString *monogram(NSString *title, NSString *url) {
    NSString *src = title.length ? title : host_of(url);
    if (!src.length || [url isEqualToString:@"about:blank"]) return @"N";
    NSString *ch = [[src substringToIndex:1] uppercaseString];
    return ch.length ? ch : @"•";
}

static NSImage *image_from_data(NSData *data) {
    if (!data.length) return nil;
    NSImage *img = [[NSImage alloc] initWithData:data];
    if (img && img.size.width > 0 && img.size.height > 0) return img;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return nil;
    size_t count = CGImageSourceGetCount(src);
    CGImageRef best = NULL;
    size_t bestArea = 0;
    for (size_t i = 0; i < count; i++) {
        CGImageRef cg = CGImageSourceCreateImageAtIndex(src, i, NULL);
        if (!cg) continue;
        size_t area = CGImageGetWidth(cg) * CGImageGetHeight(cg);
        if (area >= bestArea) {
            if (best) CGImageRelease(best);
            best = cg;
            bestArea = area;
        } else {
            CGImageRelease(cg);
        }
    }
    CFRelease(src);
    if (!best) return nil;
    img = [[NSImage alloc] initWithCGImage:best size:NSMakeSize(CGImageGetWidth(best), CGImageGetHeight(best))];
    CGImageRelease(best);
    return img;
}

static NSString *html_escape(NSString *s) {
    if (!s.length) return @"";
    NSString *out = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    out = [out stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    out = [out stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    out = [out stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    return out;
}

static NSString *blank_page(BOOL dark, NSArray<NSDictionary *> *bookmarks, NSString *spaceName, NSInteger colour, NSInteger fontSize) {
    NSString *ink = dark ? @"#f0f0f2" : @"#161618";
    NSString *muted = dark ? @"#8e8e93" : @"#6e6e73";
    NSString *bg = dark ? @"#18181a" : @"#fafafb";
    NSString *card = dark ? @"rgba(255,255,255,0.05)" : @"rgba(0,0,0,0.03)";
    NSString *border = dark ? @"rgba(255,255,255,0.10)" : @"rgba(0,0,0,0.08)";
    NSString *hover = dark ? @"rgba(255,255,255,0.09)" : @"rgba(0,0,0,0.06)";
    NSColor *c = space_colour(colour, dark);
    NSString *glow = [NSString stringWithFormat:@"rgba(%d,%d,%d,%@)",
        (int)round(c.redComponent * 255),
        (int)round(c.greenComponent * 255),
        (int)round(c.blueComponent * 255),
        dark ? @"0.18" : @"0.14"];

    NSMutableString *bmHtml = [NSMutableString string];
    NSInteger shown = 0;
    for (NSDictionary *b in bookmarks) {
        if (shown >= 6) break;
        NSString *url = b[@"url"] ?: @"";
        if (!url.length || [url isEqualToString:@"about:blank"]) continue;
        NSString *title = b[@"title"] ?: host_of(url);
        NSString *host = host_of(url);
        NSString *letter = monogram(title, url);
        [bmHtml appendFormat:
            @"<a class='tile' href='%@'><span class='badge'>%@</span><span class='lbl'>%@</span></a>",
            html_escape(url), html_escape(letter), html_escape(title.length ? title : host)];
        shown++;
    }
    NSString *bmSection = bmHtml.length
        ? [NSString stringWithFormat:@"<section class='tiles'>%@</section>", bmHtml]
        : @"";
    NSString *spaceBadge = spaceName.length
        ? [NSString stringWithFormat:@"<div class='space'><span class='dot'></span>%@</div>", html_escape(spaceName)]
        : @"";

    return [NSString stringWithFormat:
        @"<!doctype html><html><head><meta charset='utf-8'><style>"
        "*{box-sizing:border-box}"
        "html,body{height:100%%;margin:0;background:%@;color:%@;font:%ldpx -apple-system,BlinkMacSystemFont,sans-serif;overflow:hidden}"
        "body{background-image:radial-gradient(ellipse 65%% 45%% at 50%% 20%%,%@,transparent 72%%)}"
        "main{height:100%%;display:flex;align-items:center;justify-content:center;padding:32px}"
        ".wrap{max-width:560px;width:100%%;text-align:center}"
        ".space{display:inline-flex;align-items:center;gap:6px;padding:4px 10px;border-radius:999px;background:%@;border:1px solid %@;font-size:11.5px;color:%@;margin-bottom:18px}"
        ".dot{width:7px;height:7px;border-radius:50%%;background:rgb(%d,%d,%d)}"
        "h1{font-size:32px;font-weight:600;letter-spacing:-0.035em;margin:0 0 8px}"
        ".sub{margin:0 0 28px;color:%@;font-size:14px}"
        ".tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:10px;margin:0 auto 28px}"
        ".tile{display:flex;align-items:center;gap:9px;padding:10px 12px;border-radius:11px;background:%@;border:1px solid %@;color:%@;text-decoration:none;transition:background .15s}"
        ".tile:hover{background:%@}"
        ".badge{width:24px;height:24px;border-radius:7px;background:%@;display:flex;align-items:center;justify-content:center;font-size:11px;font-weight:600;flex-shrink:0}"
        ".lbl{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:12.5px;text-align:left}"
        ".hints{display:flex;flex-wrap:wrap;gap:8px;justify-content:center;margin-top:8px}"
        ".hint{display:inline-flex;align-items:center;gap:5px;padding:4px 9px;border-radius:7px;background:%@;border:1px solid %@;color:%@;font-size:11.5px}"
        "kbd{font:11px -apple-system,sans-serif;font-weight:600;color:%@}"
        "</style></head><body><main><div class='wrap'>%@<h1>Seek</h1>"
        "<p class='sub'>Press <kbd>⌘L</kbd> to search or enter an address</p>%@"
        "<div class='hints'>"
        "<span class='hint'><kbd>⌘T</kbd> New Tab</span>"
        "<span class='hint'><kbd>⌘F</kbd> Find</span>"
        "<span class='hint'><kbd>⌥⌘N</kbd> Split View</span>"
        "<span class='hint'><kbd>⇧⌘S</kbd> Layout</span>"
        "</div></div></main></body></html>",
        bg, ink, (long)MAX(12, fontSize), glow,
        card, border, muted,
        (int)round(c.redComponent * 255), (int)round(c.greenComponent * 255), (int)round(c.blueComponent * 255),
        muted, card, border, ink, hover, hover,
        card, border, muted, ink,
        spaceBadge, bmSection];
}

@interface SeekPane : NSObject <WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate>
@property NSInteger index;
@property (strong) WKWebView *web;
@property (copy) NSString *storeId;
@property BOOL privateMode;
@property BOOL blankLoaded;
@property (copy) NSString *blankSig;
@property (strong) WKContentRuleList *appliedRule;
@end

@class SeekApp;

@interface SeekFlipped : NSView
@end

@interface SeekChrome : NSView
@end

@interface SeekIconButton : NSButton
@property BOOL hovering;
@end

@interface SeekAddressPill : NSView <NSTextFieldDelegate>
@property (strong) NSImageView *leadIcon;
@property (strong) NSTextField *field;
@property (strong) NSButton *starBtn;
@property (strong) NSView *progressBar;
@property (weak) SeekApp *app;
@property BOOL focused;
@property BOOL bookmarked;
@property BOOL secure;
@property BOOL hasURL;
@property double progress;
- (void)paint;
- (void)updateProgress:(double)p;
@end

@interface SeekTabRow : NSView
@property int64_t tabId;
@property (copy) NSString *titleText;
@property (copy) NSString *urlText;
@property BOOL selected;
@property BOOL hovering;
@property BOOL pinned;
@property BOOL horizontal;
@property (weak) SeekApp *app;
@property (strong) NSImage *favicon;
@end

@interface SeekPinTile : NSView
@property int64_t tabId;
@property (copy) NSString *titleText;
@property (copy) NSString *urlText;
@property BOOL selected;
@property BOOL hovering;
@property (weak) SeekApp *app;
@property (strong) NSImage *favicon;
@end

@interface SeekChip : NSView
@property (copy) NSString *label;
@property BOOL selected;
@property BOOL hovering;
@property NSInteger index;
@property NSInteger colour;
@property (weak) SeekApp *app;
@property BOOL profile;
@property BOOL addSpace;
@end

@interface SeekApp : NSObject <NSWindowDelegate, NSTextFieldDelegate>
@property (strong) NSWindow *window;
@property (strong) NSVisualEffectView *root;
@property (strong) NSView *tint;
@property (strong) NSView *sidebar;
@property (strong) NSView *topbar;
@property (strong) NSView *stage;
@property (strong) NSView *card;
@property (strong) NSView *splitDivV;
@property (strong) NSView *splitDivH;
@property (strong) NSView *sideDivider;
@property (strong) SeekAddressPill *addressPill;
@property (strong) NSScrollView *tabScroll;
@property (strong) SeekFlipped *tabDoc;
@property (strong) NSView *pinHost;
@property (strong) NSView *spaceHost;
@property (strong) SeekIconButton *backBtn;
@property (strong) SeekIconButton *fwdBtn;
@property (strong) SeekIconButton *reloadBtn;
@property (strong) SeekIconButton *foldBtn;
@property (strong) SeekIconButton *plusBtn;
@property (strong) SeekIconButton *splitBtn;
@property (strong) SeekIconButton *bmBtn;
@property (strong) SeekIconButton *histBtn;
@property (strong) SeekIconButton *downBtn;
@property (strong) SeekIconButton *devBtn;
@property (strong) SeekIconButton *gearBtn;
@property (strong) NSVisualEffectView *devBar;
@property (strong) NSVisualEffectView *findBar;
@property (strong) NSTextField *findField;
@property (strong) NSView *peekHost;
@property (strong) NSView *peekBar;
@property (strong) NSTextField *peekLabel;
@property (strong) WKWebView *peekWeb;
@property (strong) NSVisualEffectView *sheet;
@property (copy) NSString *sheetMode;
@property (strong) NSMutableArray<SeekPane *> *panes;
@property NSInteger activePaneCount;
@property (strong) NSMutableArray<NSDictionary *> *tabRows;
@property (strong) NSMutableArray<NSDictionary *> *spaceRows;
@property (strong) NSMutableArray<NSDictionary *> *profileRows;
@property (strong) NSMutableArray<NSDictionary *> *downloadRows;
@property (strong) NSMutableArray<NSDictionary *> *bookmarkRows;
@property (strong) NSMutableArray<NSDictionary *> *historyRows;
@property (strong) NSMutableArray<SeekTabRow *> *rowViews;
@property (strong) NSMutableArray<SeekPinTile *> *pinViews;
@property (strong) NSMutableDictionary<NSString *, id> *favicons;
@property (strong) WKContentRuleList *ruleList;
@property (strong) NSMutableDictionary<NSString *, WKWebsiteDataStore *> *stores;
@property BOOL sidebarLayout;
@property BOOL sidebarFolded;
@property BOOL shieldOn;
@property BOOL archiveOn;
@property BOOL developerOn;
@property BOOL devBarOpen;
@property BOOL bookmarked;
@property (copy) NSString *engineName;
@property int64_t selectedId;
@property NSInteger spaceIndex;
@property NSInteger colour;
@property (copy) NSString *currentURL;
@property (copy) NSString *gradStart;
@property (copy) NSString *gradEnd;
@property (copy) NSString *pendingCSS;
@property (copy) NSString *appearance;
@property (copy) NSString *accent;
@property (copy) NSString *homepage;
@property (copy) NSString *customEngine;
@property (copy) NSString *newTabMode;
@property (copy) NSString *tabPlace;
@property (copy) NSString *shieldLevel;
@property (copy) NSString *sheetSig;
@property BOOL compact;
@property BOOL vibrancyOn;
@property BOOL sidebarRight;
@property BOOL bookmarksBar;
@property BOOL statusBarOn;
@property BOOL javascriptOn;
@property BOOL restoreOn;
@property BOOL siteShield;
@property BOOL peekOn;
@property BOOL devLocal;
@property NSInteger fontSize;
@property NSInteger archiveHours;
@property NSInteger activePane;
@property double pageZoom;
@property (strong) NSView *bookmarkBar;
@property (strong) NSTextField *statusLabel;
- (void)layout;
- (void)rebuildChrome;
- (void)pickTab:(int64_t)tid;
- (void)closeTab:(int64_t)tid;
- (void)pinTab:(int64_t)tid;
- (void)duplicateURL:(NSString *)url;
- (void)pickSpace:(NSInteger)index;
- (void)promptNewSpace;
- (void)focusAddress;
- (void)showFind;
- (void)hideOverlays;
- (void)toggleSheet:(NSString *)mode;
- (void)openSheet:(NSString *)mode;
- (void)navigateTo:(NSString *)url;
- (void)updateNavState;
- (NSImage *)faviconFor:(NSString *)url;
- (void)fetchIcon:(NSString *)iconURL;
- (void)loadPane:(SeekPane *)p url:(NSString *)url;
- (void)placeLights;
@end

static SeekApp *g_app;

@implementation SeekFlipped
- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end

@implementation SeekChrome
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end

@implementation SeekIconButton
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    self.bordered = NO;
    self.imagePosition = NSImageOnly;
    self.wantsLayer = YES;
    self.layer.cornerRadius = 7;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    [self setButtonType:NSButtonTypeMomentaryChange];
    return self;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { self.hovering = YES; [self refresh]; }
- (void)mouseExited:(NSEvent *)event { self.hovering = NO; [self refresh]; }
- (void)refresh {
    self.layer.backgroundColor = (self.hovering ? seek_hover(self) : NSColor.clearColor).CGColor;
    self.contentTintColor = self.enabled ? seek_ink(self) : seek_muted(self);
}
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self refresh]; }
@end

@implementation SeekAddressPill
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    self.wantsLayer = YES;
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 1;
    self.layer.masksToBounds = YES;

    _leadIcon = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _leadIcon.imageScaling = NSImageScaleProportionallyDown;
    [self addSubview:_leadIcon];

    _field = [[NSTextField alloc] initWithFrame:NSZeroRect];
    _field.bezeled = NO;
    _field.bordered = NO;
    _field.drawsBackground = NO;
    _field.focusRingType = NSFocusRingTypeNone;
    _field.editable = YES;
    _field.selectable = YES;
    _field.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
    _field.placeholderString = @"Search or enter address";
    _field.delegate = self;
    _field.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_field];

    _starBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
    _starBtn.bordered = NO;
    _starBtn.imagePosition = NSImageOnly;
    [_starBtn setButtonType:NSButtonTypeMomentaryChange];
    _starBtn.target = self;
    _starBtn.action = @selector(toggleBookmark:);
    _starBtn.toolTip = @"Bookmark This Page (⇧⌘B)";
    [self addSubview:_starBtn];

    _progressBar = [[NSView alloc] initWithFrame:NSZeroRect];
    _progressBar.wantsLayer = YES;
    _progressBar.hidden = YES;
    [self addSubview:_progressBar];
    return self;
}
- (void)toggleBookmark:(id)sender {
    if (self.hasURL) set_event(SEEK_BOOKMARK, 0, 1, @"", @"");
}
- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    self.leadIcon.frame = NSMakeRect(9, (h - 13) / 2, 13, 13);
    BOOL showStar = self.hasURL && w > 120;
    self.starBtn.hidden = !showStar;
    self.starBtn.frame = NSMakeRect(w - 26, (h - 20) / 2, 20, 20);
    CGFloat rightPad = showStar ? 30 : 10;
    self.field.frame = NSMakeRect(27, 6, MAX(0, w - 27 - rightPad), 20);
    [self updateProgress:self.progress];
    [self paint];
}
- (void)updateProgress:(double)p {
    self.progress = p;
    BOOL show = (p > 0.01 && p < 0.99);
    self.progressBar.hidden = !show;
    if (show) {
        self.progressBar.frame = NSMakeRect(0, 0, MAX(4, self.bounds.size.width * p), 2);
        self.progressBar.layer.backgroundColor = seek_accent(self.app.accent).CGColor;
    }
}
- (void)paint {
    BOOL dark = seek_dark(self);
    self.layer.backgroundColor = (dark ? [NSColor colorWithWhite:1 alpha:0.08] : [NSColor colorWithWhite:0 alpha:0.045]).CGColor;
    self.layer.borderColor = (self.focused
        ? [seek_accent(self.app.accent) colorWithAlphaComponent:0.75]
        : seek_hairline(self)).CGColor;
    self.layer.borderWidth = self.focused ? 1.5 : 1.0;
    self.field.textColor = seek_ink(self);
    NSString *iconName = !self.hasURL ? @"magnifyingglass" : (self.secure ? @"lock.fill" : @"globe");
    self.leadIcon.image = symbol(iconName, 10.5);
    self.leadIcon.contentTintColor = self.secure ? (dark ? [NSColor colorWithWhite:0.78 alpha:1] : [NSColor colorWithWhite:0.35 alpha:1]) : seek_muted(self);
    self.starBtn.image = symbol(self.bookmarked ? @"star.fill" : @"star", 11.5);
    self.starBtn.contentTintColor = self.bookmarked ? seek_amber() : seek_muted(self);
}
- (void)controlTextDidBeginEditing:(NSNotification *)obj { self.focused = YES; [self paint]; }
- (void)controlTextDidEndEditing:(NSNotification *)obj {
    self.focused = NO;
    [self paint];
    (void)obj;
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (commandSelector == @selector(insertNewline:)) {
        set_event(SEEK_ADDRESS, 0, 0, self.field.stringValue, @"");
        [self.window makeFirstResponder:nil];
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        [self.window makeFirstResponder:nil];
        return YES;
    }
    return NO;
}
- (void)mouseDown:(NSEvent *)event { [self.window makeFirstResponder:self.field]; }
@end

static void draw_favicon(NSImage *img, NSRect mark) {
    if (!img) return;
    [img drawInRect:mark
           fromRect:NSZeroRect
          operation:NSCompositingOperationSourceOver
           fraction:1
     respectFlipped:YES
              hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
}

@implementation SeekTabRow
- (void)setFavicon:(NSImage *)favicon {
    _favicon = favicon;
    self.needsDisplay = YES;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { self.hovering = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { self.hovering = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (self.hovering && p.x > self.bounds.size.width - 26) {
        [self.app closeTab:self.tabId];
        return;
    }
    [self.app pickTab:self.tabId];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *pinItem = [[NSMenuItem alloc] initWithTitle:self.pinned ? @"Unpin Tab" : @"Pin Tab" action:@selector(ctxPin:) keyEquivalent:@""];
    pinItem.target = self;
    [menu addItem:pinItem];
    NSMenuItem *dupItem = [[NSMenuItem alloc] initWithTitle:@"Duplicate Tab" action:@selector(ctxDup:) keyEquivalent:@""];
    dupItem.target = self;
    [menu addItem:dupItem];
    if (self.urlText.length && ![self.urlText isEqualToString:@"about:blank"]) {
        NSMenuItem *copyItem = [[NSMenuItem alloc] initWithTitle:@"Copy Address" action:@selector(ctxCopy:) keyEquivalent:@""];
        copyItem.target = self;
        [menu addItem:copyItem];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *closeItem = [[NSMenuItem alloc] initWithTitle:@"Close Tab" action:@selector(ctxClose:) keyEquivalent:@""];
    closeItem.target = self;
    [menu addItem:closeItem];
    return menu;
}
- (void)ctxPin:(id)sender { [self.app pinTab:self.tabId]; }
- (void)ctxDup:(id)sender { [self.app duplicateURL:self.urlText]; }
- (void)ctxCopy:(id)sender {
    [[NSPasteboard generalPasteboard] clearContents];
    [[NSPasteboard generalPasteboard] setString:self.urlText ?: @"" forType:NSPasteboardTypeString];
}
- (void)ctxClose:(id)sender { [self.app closeTab:self.tabId]; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect r = NSInsetRect(self.bounds, self.horizontal ? 2 : 0, 1);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
    if (self.selected) {
        [seek_wash(self) setFill];
        [path fill];
        [seek_hairline(self) setStroke];
        path.lineWidth = 0.75;
        [path stroke];
    } else if (self.hovering) {
        [seek_hover(self) setFill];
        [path fill];
    }

    NSRect mark = NSMakeRect(self.horizontal ? 9 : 8, (self.bounds.size.height - 16) / 2, 16, 16);
    if (self.favicon) {
        draw_favicon(self.favicon, mark);
    } else {
        NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:mark xRadius:4 yRadius:4];
        [seek_hover(self) setFill];
        [tile fill];
        NSString *letter = monogram(self.titleText, self.urlText);
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:9 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: seek_muted(self)
        };
        NSSize sz = [letter sizeWithAttributes:attrs];
        [letter drawAtPoint:NSMakePoint(NSMidX(mark) - sz.width / 2, NSMidY(mark) - sz.height / 2) withAttributes:attrs];
    }

    NSString *title = self.titleText.length ? self.titleText : @"New Tab";
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:self.selected ? NSFontWeightMedium : NSFontWeightRegular],
        NSForegroundColorAttributeName: self.selected ? seek_ink(self) : seek_muted(self),
        NSParagraphStyleAttributeName: ps
    };
    CGFloat trail = self.hovering ? 26 : 10;
    [title drawInRect:NSMakeRect(30, (self.bounds.size.height - 18) / 2, MAX(0, self.bounds.size.width - 30 - trail), 18) withAttributes:attrs];

    if (self.hovering) {
        NSImage *x = [symbol(@"xmark", 9) copy];
        [x setTemplate:YES];
        NSRect xr = NSMakeRect(self.bounds.size.width - 22, (self.bounds.size.height - 14) / 2, 14, 14);
        [seek_muted(self) set];
        [x drawInRect:xr fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:0.9 respectFlipped:NO hints:nil];
    }
}
@end

@implementation SeekPinTile
- (void)setFavicon:(NSImage *)favicon {
    _favicon = favicon;
    self.needsDisplay = YES;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { self.hovering = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { self.hovering = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)event { [self.app pickTab:self.tabId]; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *unpin = [[NSMenuItem alloc] initWithTitle:@"Unpin Tab" action:@selector(ctxUnpin:) keyEquivalent:@""];
    unpin.target = self;
    [menu addItem:unpin];
    NSMenuItem *dup = [[NSMenuItem alloc] initWithTitle:@"Duplicate Tab" action:@selector(ctxDup:) keyEquivalent:@""];
    dup.target = self;
    [menu addItem:dup];
    if (self.urlText.length && ![self.urlText isEqualToString:@"about:blank"]) {
        NSMenuItem *cp = [[NSMenuItem alloc] initWithTitle:@"Copy Address" action:@selector(ctxCopy:) keyEquivalent:@""];
        cp.target = self;
        [menu addItem:cp];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *cl = [[NSMenuItem alloc] initWithTitle:@"Close Tab" action:@selector(ctxClose:) keyEquivalent:@""];
    cl.target = self;
    [menu addItem:cl];
    return menu;
}
- (void)ctxUnpin:(id)sender { [self.app pinTab:self.tabId]; }
- (void)ctxDup:(id)sender { [self.app duplicateURL:self.urlText]; }
- (void)ctxCopy:(id)sender {
    [[NSPasteboard generalPasteboard] clearContents];
    [[NSPasteboard generalPasteboard] setString:self.urlText ?: @"" forType:NSPasteboardTypeString];
}
- (void)ctxClose:(id)sender { [self.app closeTab:self.tabId]; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:9 yRadius:9];
    if (self.selected) [seek_wash(self) setFill];
    else if (self.hovering) [seek_hover(self) setFill];
    else [(seek_dark(self) ? [NSColor colorWithWhite:1 alpha:0.06] : [NSColor colorWithWhite:0 alpha:0.04]) setFill];
    [path fill];
    if (self.selected) {
        [seek_hairline(self) setStroke];
        path.lineWidth = 1;
        [path stroke];
    }
    if (self.favicon) {
        draw_favicon(self.favicon, NSInsetRect(self.bounds, 7, 7));
    } else {
        NSString *letter = monogram(self.titleText, self.urlText);
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: seek_ink(self)
        };
        NSSize sz = [letter sizeWithAttributes:attrs];
        [letter drawAtPoint:NSMakePoint(NSMidX(self.bounds) - sz.width / 2, NSMidY(self.bounds) - sz.height / 2) withAttributes:attrs];
    }
}
@end

@implementation SeekChip
- (BOOL)isFlipped { return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { self.hovering = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { self.hovering = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)event {
    if (self.addSpace) [self.app promptNewSpace];
    else if (self.profile) set_event(SEEK_PROFILE, self.index, 0, self.label ?: @"", @"");
    else [self.app pickSpace:self.index];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:8 yRadius:8];
    if (self.selected) {
        [seek_wash(self) setFill];
        [path fill];
        [seek_hairline(self) setStroke];
        path.lineWidth = 0.75;
        [path stroke];
    } else if (self.hovering) {
        [seek_hover(self) setFill];
        [path fill];
    }
    if (self.addSpace) {
        NSImage *plus = [symbol(@"plus", 10) copy];
        [plus setTemplate:YES];
        NSRect pr = NSMakeRect((self.bounds.size.width - 10) / 2, (self.bounds.size.height - 10) / 2, 10, 10);
        [seek_muted(self) set];
        [plus drawInRect:pr fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:0.9 respectFlipped:NO hints:nil];
        return;
    }
    CGFloat textX = 8;
    if (!self.profile) {
        NSColor *dotColor = space_colour(self.colour, seek_dark(self));
        NSRect dot = NSMakeRect(7, (self.bounds.size.height - 7) / 2, 7, 7);
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        [dotColor setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        textX = 18;
    }
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11.5 weight:self.selected ? NSFontWeightMedium : NSFontWeightRegular],
        NSForegroundColorAttributeName: self.selected ? seek_ink(self) : seek_muted(self),
        NSParagraphStyleAttributeName: ps
    };
    [self.label drawInRect:NSMakeRect(textX, 4.5, MAX(0, self.bounds.size.width - textX - 6), 16) withAttributes:attrs];
}
@end

@implementation SeekPane
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    NSString *url = webView.URL.absoluteString ?: @"";
    NSString *title = webView.title ?: @"";
    if ([url hasPrefix:@"about:blank"] || url.length == 0) url = @"about:blank";
    set_event(SEEK_NAVIGATED, self.index, 0, url, title);
    if (g_app.pendingCSS.length) {
        NSString *js = [NSString stringWithFormat:
            @"(function(){var s=document.getElementById('seek-css'); if(!s){s=document.createElement('style'); s.id='seek-css'; document.documentElement.appendChild(s);} s.textContent=%@;})()",
            json_quote(g_app.pendingCSS)];
        [webView evaluateJavaScript:js completionHandler:nil];
    }
    [webView evaluateJavaScript:@"(document.querySelector('link[rel*=icon]')||{}).href||''" completionHandler:^(id result, NSError *error) {
        NSString *href = [result isKindOfClass:[NSString class]] ? result : @"";
        if (href.length && ![href hasPrefix:@"data:"]) [g_app faviconFor:href];
        (void)error;
    }];
}
- (void)webView:(WKWebView *)webView didStartProvisionalNavigation:(WKNavigation *)navigation {
    if (g_app) g_app.activePane = self.index;
    (void)navigation;
}
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action preferences:(WKWebpagePreferences *)preferences decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))decisionHandler API_AVAILABLE(macos(11.0)) {
    if (preferences) preferences.allowsContentJavaScript = g_app ? g_app.javascriptOn : YES;
    if (g_app.peekOn && (action.modifierFlags & NSEventModifierFlagShift) && action.navigationType == WKNavigationTypeLinkActivated) {
        NSString *url = action.request.URL.absoluteString ?: @"";
        set_event(SEEK_PEEK, self.index, 1, url, @"");
        decisionHandler(WKNavigationActionPolicyCancel, preferences);
        return;
    }
    if (@available(macOS 11.3, *)) {
        if (action.shouldPerformDownload) {
            decisionHandler(WKNavigationActionPolicyDownload, preferences);
            return;
        }
    }
    decisionHandler(WKNavigationActionPolicyAllow, preferences);
}
- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)response decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    BOOL attachment = NO;
    if ([response.response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSString *cd = [((NSHTTPURLResponse *)response.response) valueForHTTPHeaderField:@"Content-Disposition"] ?: @"";
        NSString *trimmed = [[cd lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmed hasPrefix:@"attachment"]) attachment = YES;
    }
    if (attachment || (response.isForMainFrame && !response.canShowMIMEType)) {
        decisionHandler(WKNavigationResponsePolicyDownload);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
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
- (void)webView:(WKWebView *)webView navigationResponse:(WKNavigationResponse *)navigationResponse didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}
- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response suggestedFilename:(NSString *)suggestedFilename completionHandler:(void (^)(NSURL *))completionHandler {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *dir = [fm URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *safeName = suggestedFilename.lastPathComponent ?: @"";
    if (safeName.length == 0 || [safeName isEqualToString:@"."] || [safeName isEqualToString:@".."]) safeName = @"download";
    NSURL *dest = [dir URLByAppendingPathComponent:safeName];
    if ([fm fileExistsAtPath:dest.path]) {
        NSString *base = safeName.stringByDeletingPathExtension;
        NSString *ext = safeName.pathExtension;
        for (NSInteger i = 1; i < 1000; i++) {
            NSString *candidate = ext.length
                ? [NSString stringWithFormat:@"%@ (%ld).%@", base, (long)i, ext]
                : [NSString stringWithFormat:@"%@ (%ld)", base, (long)i];
            NSURL *tryURL = [dir URLByAppendingPathComponent:candidate];
            if (![fm fileExistsAtPath:tryURL.path]) {
                dest = tryURL;
                safeName = candidate;
                break;
            }
        }
    }
    NSString *source = response.URL.absoluteString ?: dest.path;
    objc_setAssociatedObject(download, "seek.path", dest.path, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(download, "seek.name", safeName, OBJC_ASSOCIATION_COPY_NONATOMIC);
    set_event(SEEK_DOWNLOAD, 0, 0, source, safeName);
    completionHandler(dest);
}
- (void)downloadDidFinish:(WKDownload *)download {
    NSString *path = objc_getAssociatedObject(download, "seek.path") ?: @"";
    NSString *name = objc_getAssociatedObject(download, "seek.name") ?: @"";
    set_event(SEEK_DOWNLOAD_DONE, 0, 1, path, name);
}
- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)resumeData {
    NSString *path = objc_getAssociatedObject(download, "seek.path") ?: @"";
    NSString *name = objc_getAssociatedObject(download, "seek.name") ?: @"";
    set_event(SEEK_DOWNLOAD_DONE, 0, 0, path, name);
    (void)error; (void)resumeData;
}
@end

@implementation SeekApp
- (instancetype)init {
    self = [super init];
    _panes = [NSMutableArray array];
    _tabRows = [NSMutableArray array];
    _spaceRows = [NSMutableArray array];
    _profileRows = [NSMutableArray array];
    _downloadRows = [NSMutableArray array];
    _bookmarkRows = [NSMutableArray array];
    _historyRows = [NSMutableArray array];
    _rowViews = [NSMutableArray array];
    _pinViews = [NSMutableArray array];
    _favicons = [NSMutableDictionary dictionary];
    _stores = [NSMutableDictionary dictionary];
    _sidebarLayout = YES;
    _shieldOn = YES;
    _archiveOn = YES;
    _activePaneCount = 1;
    _engineName = @"duckduckgo";
    _currentURL = @"about:blank";
    _pendingCSS = @"";
    _appearance = @"system";
    _accent = @"system";
    _homepage = @"";
    _customEngine = @"";
    _newTabMode = @"page";
    _tabPlace = @"end";
    _shieldLevel = @"standard";
    _sheetSig = @"";
    _compact = NO;
    _vibrancyOn = YES;
    _sidebarRight = NO;
    _bookmarksBar = NO;
    _statusBarOn = NO;
    _javascriptOn = YES;
    _restoreOn = YES;
    _siteShield = NO;
    _peekOn = YES;
    _devLocal = YES;
    _fontSize = 16;
    _archiveHours = 12;
    _activePane = 0;
    _pageZoom = 1.0;
    _gradStart = @"";
    _gradEnd = @"";
    _sheetMode = @"";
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
    uint64_t h = 14695981039346656037ULL;
    NSData *bytes = [ident dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    const uint8_t *raw = bytes.bytes;
    for (NSUInteger i = 0; i < bytes.length; i++) {
        h ^= raw[i];
        h *= 1099511628211ULL;
    }
    uint32_t a = (uint32_t)(h >> 32);
    uint16_t b = (uint16_t)(h >> 16);
    uint64_t c = h & 0xffffffffffffULL;
    return [NSString stringWithFormat:@"%08x-%04x-4000-8000-%012llx", a, b, (unsigned long long)c];
}

- (SeekIconButton *)icon:(NSString *)name tip:(NSString *)tip action:(SEL)action {
    SeekIconButton *b = [[SeekIconButton alloc] initWithFrame:NSMakeRect(0, 0, 26, 26)];
    b.image = symbol(name, 12);
    b.toolTip = tip;
    b.target = self;
    b.action = action;
    return b;
}

- (CGFloat)chromeSide { return self.compact ? 220.0 : kSide; }
- (CGFloat)rowHeight { return self.compact ? 26.0 : kRow; }
- (CGFloat)fieldHeight { return self.compact ? 28.0 : kField; }

- (WKWebView *)makeWebForStore:(NSString *)store priv:(BOOL)priv delegate:(id)delegate {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.preferences.javaScriptEnabled = self.javascriptOn;
    cfg.websiteDataStore = [self storeFor:store privateMode:priv];
    if (self.ruleList && self.shieldOn) {
        [cfg.userContentController addContentRuleList:self.ruleList];
    }
    WKWebView *web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100) configuration:cfg];
    web.navigationDelegate = delegate;
    web.UIDelegate = delegate;
    web.allowsBackForwardNavigationGestures = YES;
    web.wantsLayer = YES;
    if (@available(macOS 11.0, *)) web.pageZoom = self.pageZoom > 0 ? self.pageZoom : 1.0;
    if (@available(macOS 13.3, *)) {
        if (getenv("SEEK_DEBUG")) web.inspectable = YES;
    }
    return web;
}

- (void)bindPane:(SeekPane *)p {
    if (p.index != 0 || !p.web) return;
    [p.web addObserver:self forKeyPath:@"canGoBack" options:NSKeyValueObservingOptionNew context:kSeekKVO];
    [p.web addObserver:self forKeyPath:@"canGoForward" options:NSKeyValueObservingOptionNew context:kSeekKVO];
    [p.web addObserver:self forKeyPath:@"estimatedProgress" options:NSKeyValueObservingOptionNew context:kSeekKVO];
}

- (void)unbindPane:(SeekPane *)p {
    if (p.index != 0 || !p.web) return;
    @try { [p.web removeObserver:self forKeyPath:@"canGoBack" context:kSeekKVO]; } @catch (__unused NSException *e) {}
    @try { [p.web removeObserver:self forKeyPath:@"canGoForward" context:kSeekKVO]; } @catch (__unused NSException *e) {}
    @try { [p.web removeObserver:self forKeyPath:@"estimatedProgress" context:kSeekKVO]; } @catch (__unused NSException *e) {}
}

- (void)retargetPane:(SeekPane *)p store:(NSString *)store priv:(BOOL)priv {
    NSString *next = store.length ? store : @"default";
    BOOL same = p.web && [p.storeId isEqualToString:next] && p.privateMode == priv;
    if (same) return;
    [self unbindPane:p];
    [p.web removeFromSuperview];
    p.storeId = next;
    p.privateMode = priv;
    p.blankLoaded = NO;
    p.blankSig = @"";
    p.appliedRule = (self.ruleList && self.shieldOn) ? self.ruleList : nil;
    p.web = [self makeWebForStore:next priv:priv delegate:p];
    [self bindPane:p];
    if (self.card) [self.card addSubview:p.web positioned:NSWindowBelow relativeTo:self.splitDivV];
}

- (SeekPane *)paneAt:(NSInteger)i store:(NSString *)store priv:(BOOL)priv {
    while ((NSInteger)self.panes.count <= i) {
        SeekPane *p = [SeekPane new];
        p.index = self.panes.count;
        [self.panes addObject:p];
        [self retargetPane:p store:store priv:priv];
    }
    SeekPane *existing = self.panes[i];
    [self retargetPane:existing store:store priv:priv];
    return existing;
}

- (WKWebView *)activeWeb {
    NSInteger i = self.activePane;
    if (i < 0 || i >= (NSInteger)self.panes.count) i = 0;
    return self.panes.count ? self.panes[i].web : nil;
}

- (void)refreshRules {
    for (SeekPane *p in self.panes) {
        if (!p.web) continue;
        WKUserContentController *uc = p.web.configuration.userContentController;
        if (p.appliedRule && p.appliedRule != self.ruleList) {
            [uc removeContentRuleList:p.appliedRule];
            p.appliedRule = nil;
        }
        if (self.shieldOn && self.ruleList) {
            if (p.appliedRule != self.ruleList) {
                [uc addContentRuleList:self.ruleList];
                p.appliedRule = self.ruleList;
            }
        } else if (p.appliedRule) {
            [uc removeContentRuleList:p.appliedRule];
            p.appliedRule = nil;
        }
    }
    if (self.peekWeb && self.ruleList && self.shieldOn) {
        WKUserContentController *uc = self.peekWeb.configuration.userContentController;
        @try { [uc removeContentRuleList:self.ruleList]; } @catch (__unused NSException *e) {}
        [uc addContentRuleList:self.ruleList];
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != kSeekKVO) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([keyPath isEqualToString:@"estimatedProgress"]) {
            WKWebView *web = [self activeWeb];
            if (web) [self.addressPill updateProgress:web.estimatedProgress];
        } else {
            [self updateNavState];
        }
    });
}

- (void)updateNavState {
    NSInteger i = 0;
    for (SeekPane *p in self.panes) {
        if (p.web && (self.window.firstResponder == p.web || [self.window.firstResponder isDescendantOf:p.web])) {
            self.activePane = i;
        }
        i++;
    }
    WKWebView *w = [self activeWeb];
    if (!w) return;
    self.backBtn.enabled = w.canGoBack;
    self.fwdBtn.enabled = w.canGoForward;
    [self.backBtn refresh];
    [self.fwdBtn refresh];
    if (self.statusLabel) {
        NSString *status = w.isLoading ? @"Loading…" : (self.currentURL ?: @"");
        self.statusLabel.stringValue = status ?: @"";
    }
}

- (void)placeLights {
    if (!self.window || (self.window.styleMask & NSWindowStyleMaskFullScreen)) return;
    NSButton *close = [self.window standardWindowButton:NSWindowCloseButton];
    NSButton *mini = [self.window standardWindowButton:NSWindowMiniaturizeButton];
    NSButton *zoom = [self.window standardWindowButton:NSWindowZoomButton];
    if (!close || !mini || !zoom) return;
    NSView *bar = close.superview;
    NSView *container = bar.superview;
    if (!bar || !container) return;
    NSRect frame = container.frame;
    CGFloat height = kStrip;
    if (frame.size.height != height || fabs(NSMaxY(frame) - self.window.frame.size.height) > 0.5) {
        frame.size.height = height;
        frame.origin.y = self.window.frame.size.height - height;
        container.frame = frame;
    }
    CGFloat spacing = mini.frame.origin.x - close.frame.origin.x;
    if (spacing < 16 || spacing > 32) spacing = 20;
    NSArray *buttons = @[close, mini, zoom];
    for (NSInteger i = 0; i < 3; i++) {
        NSButton *b = buttons[i];
        NSSize size = b.frame.size;
        NSPoint origin = NSMakePoint(26 - size.width / 2 + i * spacing,
                                     bar.bounds.size.height - kStrip / 2 - size.height / 2);
        if (!NSEqualPoints(b.frame.origin, origin)) [b setFrameOrigin:origin];
    }
}

- (void)applyAppearance {
    if ([self.appearance isEqualToString:@"light"]) NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    else if ([self.appearance isEqualToString:@"dark"]) NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    else NSApp.appearance = nil;
}

- (void)paintTint {
    BOOL dark = seek_dark(self.root);
    NSColor *base = space_colour(self.colour, dark);
    NSColor *end = hex_color(self.gradEnd) ?: base;
    NSColor *start = hex_color(self.gradStart) ?: base;
    self.tint.wantsLayer = YES;
    CAGradientLayer *g = nil;
    if ([self.tint.layer isKindOfClass:[CAGradientLayer class]]) g = (CAGradientLayer *)self.tint.layer;
    if (!g) {
        g = [CAGradientLayer layer];
        self.tint.layer = g;
    }
    CGFloat wash = self.colour == 0 && self.gradStart.length == 0 ? 0.10 : 0.22;
    if (dark) wash += 0.06;
    g.colors = @[
        (id)[start colorWithAlphaComponent:wash].CGColor,
        (id)[end colorWithAlphaComponent:wash * 0.65].CGColor
    ];
    g.startPoint = CGPointMake(0, 1);
    g.endPoint = CGPointMake(1, 0);
    if (self.vibrancyOn) {
        self.root.material = dark ? NSVisualEffectMaterialUnderWindowBackground : NSVisualEffectMaterialSidebar;
        self.root.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        self.root.state = NSVisualEffectStateActive;
    } else {
        self.root.material = NSVisualEffectMaterialContentBackground;
        self.root.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        self.root.state = NSVisualEffectStateInactive;
    }
    self.card.layer.backgroundColor = seek_ground(self.card).CGColor;
    self.card.layer.borderColor = seek_hairline(self.card).CGColor;
    [self.addressPill paint];
}

- (void)fetchIcon:(NSString *)iconURL {
    if (!iconURL.length || self.favicons[iconURL]) return;
    self.favicons[iconURL] = [NSNull null];
    NSURL *u = [NSURL URLWithString:iconURL];
    if (!u) return;
    [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = 0;
        if ([resp isKindOfClass:[NSHTTPURLResponse class]]) code = [(NSHTTPURLResponse *)resp statusCode];
        NSImage *img = (code == 0 || (code >= 200 && code < 400)) ? image_from_data(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (img) {
                self.favicons[iconURL] = img;
                [self rebuildChrome];
            }
        });
        (void)err;
    }] resume];
}

- (NSImage *)faviconFor:(NSString *)url {
    if (!url.length || [url isEqualToString:@"about:blank"] || [url hasPrefix:@"data:"]) return nil;
    id hit = self.favicons[url];
    if ([hit isKindOfClass:[NSImage class]]) return hit;
    NSString *host = host_of(url);
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    if ([url hasPrefix:@"http"] && ([url containsString:@".ico"] || [url containsString:@".png"] || [url containsString:@"favicon"] || [url containsString:@"apple-touch"])) {
        [keys addObject:url];
    }
    if (host.length) {
        [keys addObject:[NSString stringWithFormat:@"https://%@/favicon.ico", host]];
        [keys addObject:[NSString stringWithFormat:@"https://%@/apple-touch-icon.png", host]];
        if ([host hasPrefix:@"www."]) {
            NSString *bare = [host substringFromIndex:4];
            [keys addObject:[NSString stringWithFormat:@"https://%@/favicon.ico", bare]];
        } else {
            [keys addObject:[NSString stringWithFormat:@"https://www.%@/favicon.ico", host]];
        }
    }
    for (NSString *key in keys) {
        hit = self.favicons[key];
        if ([hit isKindOfClass:[NSImage class]]) return hit;
    }
    for (NSString *key in keys) [self fetchIcon:key];
    return nil;
}

- (void)rebuildChrome {
    for (NSView *v in self.rowViews) [v removeFromSuperview];
    for (NSView *v in self.pinViews) [v removeFromSuperview];
    [self.rowViews removeAllObjects];
    [self.pinViews removeAllObjects];
    for (NSView *v in self.pinHost.subviews.copy) [v removeFromSuperview];
    for (NSView *v in self.spaceHost.subviews.copy) [v removeFromSuperview];

    NSMutableArray *pins = [NSMutableArray array];
    NSMutableArray *tabs = [NSMutableArray array];
    for (NSDictionary *t in self.tabRows) {
        if ([t[@"pinned"] boolValue]) [pins addObject:t];
        else [tabs addObject:t];
    }

    CGFloat pinX = 0, pinY = 0;
    CGFloat pinRoom = MAX(kPin, (self.sidebarLayout && !self.sidebarFolded ? [self chromeSide] : MAX(self.topbar.bounds.size.width, [self chromeSide])) - 20);
    for (NSDictionary *t in pins) {
        if (pinX + kPin > pinRoom && pinX > 0) { pinX = 0; pinY += kPin + 4; }
        SeekPinTile *tile = [[SeekPinTile alloc] initWithFrame:NSMakeRect(pinX, pinY, kPin, kPin)];
        tile.tabId = [t[@"id"] longLongValue];
        tile.titleText = t[@"title"] ?: @"";
        tile.urlText = t[@"url"] ?: @"";
        tile.selected = [t[@"selected"] boolValue] || tile.tabId == self.selectedId;
        tile.app = self;
        tile.favicon = [self faviconFor:tile.urlText];
        [self.pinHost addSubview:tile];
        [self.pinViews addObject:tile];
        pinX += kPin + 4;
    }
    CGFloat pinH = pins.count ? pinY + kPin : 0;
    self.pinHost.frame = NSMakeRect(10, 0, pinRoom, pinH);

    CGFloat y = 0;
    CGFloat x = 0;
    BOOL horizontal = !self.sidebarLayout || self.sidebarFolded;
    CGFloat rowW = MAX(80, self.tabScroll.bounds.size.width - 16);
    CGFloat rowH = [self rowHeight];
    for (NSDictionary *t in tabs) {
        NSString *title = t[@"title"] ?: t[@"url"] ?: @"Tab";
        SeekTabRow *row;
        if (horizontal) {
            CGFloat w = MIN(180, MAX(self.compact ? 88 : 104, 46 + title.length * (self.compact ? 5.6 : 6.5)));
            row = [[SeekTabRow alloc] initWithFrame:NSMakeRect(x, 2, w, self.compact ? 26 : 30)];
            row.horizontal = YES;
            x += w + 4;
        } else {
            row = [[SeekTabRow alloc] initWithFrame:NSMakeRect(8, y, rowW, rowH)];
            row.horizontal = NO;
            y += rowH + 2;
        }
        row.tabId = [t[@"id"] longLongValue];
        row.titleText = title;
        row.urlText = t[@"url"] ?: @"";
        row.selected = [t[@"selected"] boolValue] || row.tabId == self.selectedId;
        row.app = self;
        row.favicon = [self faviconFor:row.urlText];
        [self.tabDoc addSubview:row];
        [self.rowViews addObject:row];
    }
    if (horizontal) {
        self.tabScroll.hasVerticalScroller = NO;
        self.tabScroll.hasHorizontalScroller = YES;
        self.tabDoc.frame = NSMakeRect(0, 0, MAX(x, self.tabScroll.bounds.size.width), MAX(34, self.tabScroll.bounds.size.height));
    } else {
        self.tabScroll.hasVerticalScroller = YES;
        self.tabScroll.hasHorizontalScroller = NO;
        self.tabDoc.frame = NSMakeRect(0, 0, self.tabScroll.bounds.size.width, MAX(y, self.tabScroll.bounds.size.height));
    }

    CGFloat sx = 0;
    NSInteger i = 0;
    for (NSDictionary *s in self.spaceRows) {
        NSString *name = s[@"name"] ?: @"Space";
        CGFloat w = MIN(96, 26 + name.length * 6.8);
        if (sx + w > [self chromeSide] - 46 && i > 0) break;
        SeekChip *chip = [[SeekChip alloc] initWithFrame:NSMakeRect(sx, 0, w, 24)];
        chip.label = name;
        chip.index = i;
        chip.colour = [s[@"colour"] integerValue];
        chip.selected = i == self.spaceIndex;
        chip.app = self;
        [self.spaceHost addSubview:chip];
        sx += w + 4;
        i++;
    }
    SeekChip *addChip = [[SeekChip alloc] initWithFrame:NSMakeRect(sx, 0, 24, 24)];
    addChip.addSpace = YES;
    addChip.app = self;
    addChip.toolTip = @"New Space";
    [self.spaceHost addSubview:addChip];
    sx += 28;
    if (self.profileRows.count > 1 && sx + 64 < [self chromeSide] - 12) {
        NSDictionary *p = self.profileRows.firstObject;
        SeekChip *chip = [[SeekChip alloc] initWithFrame:NSMakeRect(sx, 0, 64, 24)];
        chip.label = p[@"name"] ?: @"Profile";
        chip.profile = YES;
        chip.app = self;
        [self.spaceHost addSubview:chip];
    }
    [self layout];
}

- (void)fillBookmarkBar {
    if (!self.bookmarkBar) return;
    for (NSView *v in self.bookmarkBar.subviews.copy) [v removeFromSuperview];
    if (!self.bookmarksBar) return;
    CGFloat x = 8;
    NSInteger shown = 0;
    for (NSDictionary *b in self.bookmarkRows) {
        if (shown >= 12) break;
        NSString *title = b[@"title"] ?: b[@"url"] ?: @"Bookmark";
        NSButton *btn = [NSButton buttonWithTitle:title target:self action:@selector(openBookmarkChip:)];
        btn.bezelStyle = NSBezelStyleRecessed;
        btn.controlSize = NSControlSizeSmall;
        btn.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
        btn.lineBreakMode = NSLineBreakByTruncatingTail;
        btn.tag = shown;
        CGFloat w = MIN(140, MAX(64, 24 + title.length * 6.2));
        btn.frame = NSMakeRect(x, 3, w, 22);
        [self.bookmarkBar addSubview:btn];
        x += w + 6;
        shown++;
    }
}

- (void)openBookmarkChip:(NSButton *)sender {
    if (sender.tag >= 0 && sender.tag < (NSInteger)self.bookmarkRows.count) {
        NSString *url = self.bookmarkRows[sender.tag][@"url"];
        if (url.length) [self navigateTo:url];
    }
}

- (void)layout {
    if (!self.root) return;
    [self placeLights];
    NSRect b = self.root.bounds;
    BOOL folded = self.sidebarFolded;
    BOOL side = self.sidebarLayout && !folded;
    CGFloat sideFull = [self chromeSide];
    CGFloat sideW = side ? sideFull : 0;
    CGFloat fieldH = [self fieldHeight];
    CGFloat pinH = self.pinViews.count ? self.pinHost.frame.size.height : 0;
    CGFloat topChrome = (self.compact ? 74.0 : 88.0) + (pinH > 0 ? pinH + 6.0 : 0);
    CGFloat topH = side ? 0 : topChrome;
    CGFloat bookH = self.bookmarksBar ? 30 : 0;
    CGFloat statusH = self.statusBarOn ? 22 : 0;
    BOOL right = side && self.sidebarRight;
    CGFloat sideX = right ? b.size.width - sideW : 0;
    CGFloat stageX = right ? 0 : sideW;

    self.tint.frame = b;
    self.sidebar.hidden = !side;
    self.sidebar.frame = NSMakeRect(sideX, 0, sideW, b.size.height);
    self.topbar.hidden = side;
    if (!side) {
        self.topbar.frame = NSMakeRect(0, b.size.height - topH, b.size.width, topH);
    }

    if (self.bookmarkBar) {
        self.bookmarkBar.hidden = !self.bookmarksBar;
        self.bookmarkBar.frame = NSMakeRect(stageX, b.size.height - topH - bookH, MAX(0, b.size.width - sideW), bookH);
    }
    if (self.statusLabel) {
        self.statusLabel.hidden = !self.statusBarOn;
        self.statusLabel.frame = NSMakeRect(stageX + 12, 4, MAX(40, b.size.width - sideW - 24), 16);
        self.statusLabel.textColor = seek_muted(self.root);
    }
    self.stage.frame = NSMakeRect(stageX, statusH, MAX(0, b.size.width - sideW), MAX(0, b.size.height - topH - statusH - bookH));
    self.card.frame = NSInsetRect(self.stage.bounds, kGap, kGap);
    [self fillBookmarkBar];

    if (side) {
        CGFloat y = b.size.height - (self.compact ? 46 : kStrip);
        CGFloat navX = right ? 12 : 96;
        NSButton *zoom = [self.window standardWindowButton:NSWindowZoomButton];
        if (zoom && !right) {
            NSRect z = [zoom convertRect:zoom.bounds toView:self.sidebar];
            navX = MAX(96, NSMaxX(z) + 14);
        }
        self.backBtn.frame = NSMakeRect(navX, y + 13, 26, 26);
        self.fwdBtn.frame = NSMakeRect(navX + 28, y + 13, 26, 26);
        self.reloadBtn.frame = NSMakeRect(navX + 56, y + 13, 26, 26);
        self.foldBtn.frame = NSMakeRect(sideFull - 36, y + 13, 26, 26);
        self.addressPill.frame = NSMakeRect(10, y - 8 - fieldH, sideFull - 20, fieldH);
        CGFloat pinTop = self.addressPill.frame.origin.y - 10;
        CGFloat pinH = self.pinViews.count ? self.pinHost.frame.size.height : 0;
        self.pinHost.frame = NSMakeRect(10, pinTop - pinH, sideFull - 20, pinH);
        self.spaceHost.frame = NSMakeRect(10, 12, sideFull - 20, 24);
        self.sideDivider.hidden = NO;
        self.sideDivider.frame = NSMakeRect(12, 76, sideFull - 24, 1);
        self.sideDivider.layer.backgroundColor = seek_hairline(self.sidebar).CGColor;
        CGFloat toolY = 44;
        NSArray *toolBtns = @[self.plusBtn, self.splitBtn, self.bmBtn, self.histBtn, self.downBtn, self.devBtn, self.gearBtn];
        CGFloat tx = 10;
        CGFloat step = self.compact ? 28 : 30;
        for (NSView *tb in toolBtns) {
            tb.frame = NSMakeRect(tx, toolY, 26, 26);
            tx += step;
        }
        CGFloat listTop = self.pinHost.frame.origin.y - 8;
        CGFloat listBot = 84;
        self.tabScroll.frame = NSMakeRect(0, listBot, sideFull, MAX(40, listTop - listBot));
        if (self.addressPill.superview != self.sidebar) {
            [self.addressPill removeFromSuperview];
            [self.sidebar addSubview:self.addressPill];
        }
        for (NSView *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.bmBtn, self.histBtn, self.downBtn, self.devBtn, self.gearBtn]) {
            if (btn.superview != self.sidebar) { [btn removeFromSuperview]; [self.sidebar addSubview:btn]; }
        }
        if (self.tabScroll.superview != self.sidebar) { [self.tabScroll removeFromSuperview]; [self.sidebar addSubview:self.tabScroll]; }
        if (self.pinHost.superview != self.sidebar) { [self.pinHost removeFromSuperview]; [self.sidebar addSubview:self.pinHost]; }
        if (self.spaceHost.superview != self.sidebar) { [self.spaceHost removeFromSuperview]; [self.sidebar addSubview:self.spaceHost]; }
    } else {
        self.sideDivider.hidden = YES;
        CGFloat y = self.topbar.bounds.size.height;
        CGFloat tw = self.topbar.bounds.size.width;
        CGFloat navX = 96;
        NSButton *zoom = [self.window standardWindowButton:NSWindowZoomButton];
        if (zoom) {
            NSRect z = [zoom convertRect:zoom.bounds toView:self.topbar];
            navX = MAX(96, NSMaxX(z) + 14);
        }
        self.backBtn.frame = NSMakeRect(navX, y - 39, 26, 26);
        self.fwdBtn.frame = NSMakeRect(navX + 28, y - 39, 26, 26);
        self.reloadBtn.frame = NSMakeRect(navX + 56, y - 39, 26, 26);
        NSArray *rightBtns = @[self.foldBtn, self.gearBtn, self.devBtn, self.downBtn, self.histBtn, self.bmBtn, self.splitBtn, self.plusBtn];
        CGFloat rx = tw - 36;
        for (NSView *rb in rightBtns) {
            rb.frame = NSMakeRect(rx, y - 39, 26, 26);
            rx -= 30;
        }
        CGFloat pillW = MAX(180, MIN(560, rx - (navX + 94)));
        self.addressPill.frame = NSMakeRect(navX + 94, y - 42, pillW, fieldH);
        CGFloat tabY = 8;
        if (pinH > 0) {
            self.pinHost.frame = NSMakeRect(12, tabY, MAX(40, tw - 24), pinH);
            tabY += pinH + 4;
        }
        self.tabScroll.frame = NSMakeRect(12, tabY, MAX(120, tw - 24), self.compact ? 28 : 34);
        if (self.addressPill.superview != self.topbar) {
            [self.addressPill removeFromSuperview];
            [self.topbar addSubview:self.addressPill];
        }
        for (NSView *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.bmBtn, self.histBtn, self.downBtn, self.devBtn, self.gearBtn]) {
            if (btn.superview != self.topbar) { [btn removeFromSuperview]; [self.topbar addSubview:btn]; }
        }
        if (self.tabScroll.superview != self.topbar) { [self.tabScroll removeFromSuperview]; [self.topbar addSubview:self.tabScroll]; }
        if (self.pinHost.superview != self.topbar) { [self.pinHost removeFromSuperview]; [self.topbar addSubview:self.pinHost]; }
    }

    if (self.panes.count > 0) {
    NSInteger n = MAX(1, MIN(self.activePaneCount, (NSInteger)self.panes.count));
    NSRect sb = self.card.bounds;
    self.splitDivV.hidden = YES;
    self.splitDivH.hidden = YES;
    self.splitDivV.layer.backgroundColor = seek_hairline(self.card).CGColor;
    self.splitDivH.layer.backgroundColor = seek_hairline(self.card).CGColor;
    if (n == 1) {
        self.panes[0].web.frame = sb;
    } else if (n == 2) {
        CGFloat mid = floor(sb.size.width / 2);
        self.panes[0].web.frame = NSMakeRect(0, 0, mid, sb.size.height);
        self.panes[1].web.frame = NSMakeRect(mid + 1, 0, MAX(0, sb.size.width - mid - 1), sb.size.height);
        self.splitDivV.frame = NSMakeRect(mid, 0, 1, sb.size.height);
        self.splitDivV.hidden = NO;
    } else if (n == 3) {
        CGFloat midX = floor(sb.size.width / 2);
        CGFloat midY = floor(sb.size.height / 2);
        self.panes[0].web.frame = NSMakeRect(0, 0, midX, sb.size.height);
        self.panes[1].web.frame = NSMakeRect(midX + 1, midY + 1, MAX(0, sb.size.width - midX - 1), MAX(0, sb.size.height - midY - 1));
        self.panes[2].web.frame = NSMakeRect(midX + 1, 0, MAX(0, sb.size.width - midX - 1), midY);
        self.splitDivV.frame = NSMakeRect(midX, 0, 1, sb.size.height);
        self.splitDivH.frame = NSMakeRect(midX + 1, midY, MAX(0, sb.size.width - midX - 1), 1);
        self.splitDivV.hidden = NO;
        self.splitDivH.hidden = NO;
    } else {
        CGFloat w = floor(sb.size.width / 2);
        CGFloat h = floor(sb.size.height / 2);
        self.panes[0].web.frame = NSMakeRect(0, h + 1, w, MAX(0, sb.size.height - h - 1));
        self.panes[1].web.frame = NSMakeRect(w + 1, h + 1, MAX(0, sb.size.width - w - 1), MAX(0, sb.size.height - h - 1));
        self.panes[2].web.frame = NSMakeRect(0, 0, w, h);
        self.panes[3].web.frame = NSMakeRect(w + 1, 0, MAX(0, sb.size.width - w - 1), h);
        self.splitDivV.frame = NSMakeRect(w, 0, 1, sb.size.height);
        self.splitDivH.frame = NSMakeRect(0, h, sb.size.width, 1);
        self.splitDivV.hidden = NO;
        self.splitDivH.hidden = NO;
    }
    for (NSInteger i = n; i < (NSInteger)self.panes.count; i++) self.panes[i].web.hidden = YES;
    for (NSInteger i = 0; i < n && i < (NSInteger)self.panes.count; i++) self.panes[i].web.hidden = NO;
    }

    NSRect peek = NSInsetRect(self.card.frame, 28, 28);
    peek.origin.x += self.stage.frame.origin.x;
    peek.origin.y += self.stage.frame.origin.y;
    self.peekHost.frame = peek;
    self.peekBar.frame = NSMakeRect(0, peek.size.height - 38, peek.size.width, 38);
    self.peekLabel.frame = NSMakeRect(14, 10, MAX(60, peek.size.width - 170), 18);
    for (NSView *sv in self.peekBar.subviews) {
        if ([sv isKindOfClass:[NSButton class]]) {
            if (sv.tag == 1) sv.frame = NSMakeRect(peek.size.width - 140, 6, 98, 26);
            else if (sv.tag == 2) sv.frame = NSMakeRect(peek.size.width - 34, 6, 26, 26);
        }
    }
    self.peekWeb.frame = NSMakeRect(0, 0, peek.size.width, MAX(0, peek.size.height - 38));

    self.devBar.frame = NSMakeRect(NSMaxX(self.stage.frame) - 246, 20, 226, 38);
    self.devBar.hidden = !(self.developerOn || self.devBarOpen);
    self.devBar.layer.borderColor = seek_hairline(self.devBar).CGColor;

    CGFloat findW = 300;
    self.findBar.frame = NSMakeRect(NSMaxX(self.stage.frame) - findW - 18, NSMaxY(self.stage.frame) - 56, findW, 38);
    self.findBar.layer.borderColor = seek_hairline(self.findBar).CGColor;

    CGFloat shW = [self.sheetMode isEqualToString:@"settings"] ? 360 : 310;
    CGFloat shH = [self.sheetMode isEqualToString:@"settings"] ? MIN(560, MAX(360, b.size.height - 80)) : 340;
    CGFloat sheetX = right ? 16 : MAX(12, sideW + 12);
    self.sheet.frame = NSMakeRect(sheetX, 84, shW, shH);
    if (!self.sidebarLayout || folded) {
        self.sheet.frame = NSMakeRect(NSMaxX(self.stage.frame) - shW - 16, NSMaxY(self.stage.frame) - shH - 16, shW, shH);
    }
    self.sheet.layer.borderColor = seek_hairline(self.sheet).CGColor;

    [self placeLights];
    [self paintTint];
    for (SeekIconButton *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.bmBtn, self.histBtn, self.downBtn, self.devBtn, self.gearBtn]) {
        [btn refresh];
    }
}

- (void)build {
    NSURLCache *smallCache = [[NSURLCache alloc] initWithMemoryCapacity:(4 * 1024 * 1024)
                                                           diskCapacity:(32 * 1024 * 1024)
                                                               diskPath:nil];
    [NSURLCache setSharedURLCache:smallCache];
    NSRect vis = NSScreen.mainScreen.visibleFrame;
    CGFloat ww = MIN(1180, MAX(860, vis.size.width - 48));
    CGFloat wh = MIN(760, MAX(560, vis.size.height - 36));
    NSRect frame = NSMakeRect(vis.origin.x + 24, vis.origin.y + 18, ww, wh);
    self.window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView)
        backing:NSBackingStoreBuffered defer:YES];
    self.window.title = @"Seek";
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    self.window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    self.window.delegate = self;
    self.window.movableByWindowBackground = NO;
    self.window.contentMinSize = NSMakeSize(720, 480);
    self.window.backgroundColor = seek_frame(nil);
    [self.window setFrame:frame display:YES];

    self.root = [[NSVisualEffectView alloc] initWithFrame:frame];
    self.root.material = NSVisualEffectMaterialSidebar;
    self.root.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    self.root.state = NSVisualEffectStateActive;
    self.root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.window.contentView = self.root;

    self.tint = [[NSView alloc] initWithFrame:self.root.bounds];
    self.tint.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.root addSubview:self.tint];

    self.sidebar = [[SeekChrome alloc] initWithFrame:NSZeroRect];
    self.topbar = [[SeekChrome alloc] initWithFrame:NSZeroRect];
    self.stage = [[NSView alloc] initWithFrame:NSZeroRect];
    self.stage.wantsLayer = YES;
    self.card = [[NSView alloc] initWithFrame:NSZeroRect];
    self.card.wantsLayer = YES;
    self.card.layer.cornerRadius = kRadius;
    self.card.layer.cornerCurve = kCACornerCurveContinuous;
    self.card.layer.masksToBounds = YES;
    self.card.layer.borderWidth = 1;
    self.splitDivV = [[NSView alloc] initWithFrame:NSZeroRect];
    self.splitDivV.wantsLayer = YES;
    self.splitDivV.hidden = YES;
    self.splitDivH = [[NSView alloc] initWithFrame:NSZeroRect];
    self.splitDivH.wantsLayer = YES;
    self.splitDivH.hidden = YES;
    [self.card addSubview:self.splitDivV];
    [self.card addSubview:self.splitDivH];
    [self.stage addSubview:self.card];

    self.sideDivider = [[NSView alloc] initWithFrame:NSZeroRect];
    self.sideDivider.wantsLayer = YES;
    [self.sidebar addSubview:self.sideDivider];

    [self.root addSubview:self.sidebar];
    [self.root addSubview:self.topbar];
    [self.root addSubview:self.stage];

    self.backBtn = [self icon:@"chevron.left" tip:@"Back (⌘[)" action:@selector(goBack:)];
    self.fwdBtn = [self icon:@"chevron.right" tip:@"Forward (⌘])" action:@selector(goForward:)];
    self.reloadBtn = [self icon:@"arrow.clockwise" tip:@"Reload (⌘R)" action:@selector(goReload:)];
    self.foldBtn = [self icon:@"sidebar.left" tip:@"Toggle Sidebar (⌘S)" action:@selector(toggleFold:)];
    self.plusBtn = [self icon:@"plus" tip:@"New Tab (⌘T)" action:@selector(menuNew:)];
    self.splitBtn = [self icon:@"rectangle.split.2x1" tip:@"Split View (⌥⌘N)" action:@selector(menuSplit:)];
    self.bmBtn = [self icon:@"bookmark" tip:@"Bookmarks" action:@selector(showBookmarks:)];
    self.histBtn = [self icon:@"clock" tip:@"History (⌘Y)" action:@selector(showHistory:)];
    self.downBtn = [self icon:@"arrow.down.circle" tip:@"Downloads (⇧⌘J)" action:@selector(showDownloads:)];
    self.devBtn = [self icon:@"wrench.and.screwdriver" tip:@"Developer Tools" action:@selector(toggleDev:)];
    self.gearBtn = [self icon:@"gearshape" tip:@"Settings (⌘,)" action:@selector(showSettings:)];

    self.addressPill = [[SeekAddressPill alloc] initWithFrame:NSZeroRect];
    self.addressPill.app = self;
    [self.sidebar addSubview:self.addressPill];

    self.pinHost = [[SeekFlipped alloc] initWithFrame:NSZeroRect];
    [self.sidebar addSubview:self.pinHost];
    self.spaceHost = [[SeekFlipped alloc] initWithFrame:NSZeroRect];
    [self.sidebar addSubview:self.spaceHost];

    self.tabScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.tabScroll.drawsBackground = NO;
    self.tabScroll.hasVerticalScroller = YES;
    self.tabScroll.autohidesScrollers = YES;
    self.tabScroll.borderType = NSNoBorder;
    self.tabDoc = [[SeekFlipped alloc] initWithFrame:NSZeroRect];
    self.tabScroll.documentView = self.tabDoc;
    [self.sidebar addSubview:self.tabScroll];

    for (NSView *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.bmBtn, self.histBtn, self.downBtn, self.devBtn, self.gearBtn]) {
        [self.sidebar addSubview:btn];
    }

    self.peekHost = [[NSView alloc] initWithFrame:NSZeroRect];
    self.peekHost.hidden = YES;
    self.peekHost.wantsLayer = YES;
    self.peekHost.layer.cornerRadius = 12;
    self.peekHost.layer.cornerCurve = kCACornerCurveContinuous;
    self.peekHost.layer.masksToBounds = YES;
    self.peekHost.layer.borderWidth = 1;
    self.peekBar = [[NSView alloc] initWithFrame:NSZeroRect];
    self.peekBar.wantsLayer = YES;
    self.peekLabel = [NSTextField labelWithString:@"Peek"];
    self.peekLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    self.peekLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    NSButton *keepBtn = [NSButton buttonWithTitle:@"Open in Tab" target:self action:@selector(keepPeek:)];
    keepBtn.bezelStyle = NSBezelStyleRounded;
    keepBtn.controlSize = NSControlSizeSmall;
    keepBtn.tag = 1;
    SeekIconButton *closePeek = [self icon:@"xmark" tip:@"Close Peek (Esc)" action:@selector(closePeek:)];
    closePeek.tag = 2;
    [self.peekBar addSubview:self.peekLabel];
    [self.peekBar addSubview:keepBtn];
    [self.peekBar addSubview:closePeek];
    WKWebViewConfiguration *pcfg = [WKWebViewConfiguration new];
    self.peekWeb = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:pcfg];
    [self.peekHost addSubview:self.peekWeb];
    [self.peekHost addSubview:self.peekBar];
    [self.root addSubview:self.peekHost];

    self.devBar = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    self.devBar.material = NSVisualEffectMaterialPopover;
    self.devBar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    self.devBar.state = NSVisualEffectStateActive;
    self.devBar.hidden = YES;
    self.devBar.wantsLayer = YES;
    self.devBar.layer.cornerRadius = 10;
    self.devBar.layer.cornerCurve = kCACornerCurveContinuous;
    self.devBar.layer.borderWidth = 1;
    self.devBar.layer.masksToBounds = YES;
    SeekIconButton *insp = [self icon:@"hammer" tip:@"Enable Inspector" action:@selector(openInspector:)];
    SeekIconButton *hard = [self icon:@"arrow.counterclockwise" tip:@"Reload from Origin (⇧⌘R)" action:@selector(reloadOrigin:)];
    SeekIconButton *devClose = [self icon:@"xmark" tip:@"Hide Developer Bar" action:@selector(closeDevBar:)];
    insp.frame = NSMakeRect(8, 6, 26, 26);
    hard.frame = NSMakeRect(38, 6, 26, 26);
    devClose.frame = NSMakeRect(192, 6, 26, 26);
    NSTextField *devLabel = [NSTextField labelWithString:@"Developer Mode"];
    devLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    devLabel.frame = NSMakeRect(72, 10, 114, 18);
    [self.devBar addSubview:insp];
    [self.devBar addSubview:hard];
    [self.devBar addSubview:devLabel];
    [self.devBar addSubview:devClose];
    [self.root addSubview:self.devBar];

    self.findBar = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    self.findBar.material = NSVisualEffectMaterialPopover;
    self.findBar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    self.findBar.state = NSVisualEffectStateActive;
    self.findBar.hidden = YES;
    self.findBar.wantsLayer = YES;
    self.findBar.layer.cornerRadius = 10;
    self.findBar.layer.cornerCurve = kCACornerCurveContinuous;
    self.findBar.layer.borderWidth = 1;
    self.findBar.layer.masksToBounds = YES;
    self.findField = [[NSTextField alloc] initWithFrame:NSMakeRect(12, 9, 224, 20)];
    self.findField.bezeled = NO;
    self.findField.bordered = NO;
    self.findField.drawsBackground = NO;
    self.findField.focusRingType = NSFocusRingTypeNone;
    self.findField.font = [NSFont systemFontOfSize:12.5];
    self.findField.placeholderString = @"Find in page…";
    self.findField.target = self;
    self.findField.action = @selector(runFind:);
    self.findField.delegate = self;
    SeekIconButton *findNext = [self icon:@"chevron.down" tip:@"Find Next" action:@selector(runFind:)];
    SeekIconButton *findClose = [self icon:@"xmark" tip:@"Close Find (Esc)" action:@selector(closeFind:)];
    findNext.frame = NSMakeRect(240, 6, 26, 26);
    findClose.frame = NSMakeRect(268, 6, 26, 26);
    [self.findBar addSubview:self.findField];
    [self.findBar addSubview:findNext];
    [self.findBar addSubview:findClose];
    [self.root addSubview:self.findBar];

    self.sheet = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    self.sheet.material = NSVisualEffectMaterialPopover;
    self.sheet.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    self.sheet.state = NSVisualEffectStateActive;
    self.sheet.hidden = YES;
    self.sheet.wantsLayer = YES;
    self.sheet.layer.cornerRadius = 12;
    self.sheet.layer.cornerCurve = kCACornerCurveContinuous;
    self.sheet.layer.borderWidth = 1;
    self.sheet.layer.masksToBounds = YES;
    [self.root addSubview:self.sheet];

    self.bookmarkBar = [[SeekFlipped alloc] initWithFrame:NSZeroRect];
    self.bookmarkBar.wantsLayer = YES;
    self.bookmarkBar.hidden = YES;
    [self.root addSubview:self.bookmarkBar];

    self.statusLabel = [NSTextField labelWithString:@""];
    self.statusLabel.font = [NSFont systemFontOfSize:11];
    self.statusLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    self.statusLabel.hidden = YES;
    [self.root addSubview:self.statusLabel];

    [self paneAt:0 store:@"default" priv:NO];
    [self layout];
    [self.window makeKeyAndOrderFront:nil];
    [self placeLights];
    [self buildMenu];
}

- (void)buildMenu {
    NSMenu *menubar = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [menubar addItem:appItem];
    NSMenu *appMenu = [NSMenu new];
    [appMenu addItemWithTitle:@"About Seek" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit Seek" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    NSMenuItem *fileItem = [NSMenuItem new];
    [menubar addItem:fileItem];
    NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
    [file addItemWithTitle:@"New Tab" action:@selector(menuNew:) keyEquivalent:@"t"];
    [file addItemWithTitle:@"Close Tab" action:@selector(menuClose:) keyEquivalent:@"w"];
    [file addItemWithTitle:@"Reopen Closed Tab" action:@selector(menuReopen:) keyEquivalent:@"T"];
    [file addItem:[NSMenuItem separatorItem]];
    [file addItemWithTitle:@"Find in Page…" action:@selector(menuFind:) keyEquivalent:@"f"];
    fileItem.submenu = file;

    NSMenuItem *viewItem = [NSMenuItem new];
    [menubar addItem:viewItem];
    NSMenu *view = [[NSMenu alloc] initWithTitle:@"View"];
    [view addItemWithTitle:@"Toggle Layout" action:@selector(menuLayout:) keyEquivalent:@"S"];
    [view addItemWithTitle:@"Toggle Sidebar" action:@selector(toggleFold:) keyEquivalent:@"s"];
    [view addItemWithTitle:@"Reload" action:@selector(goReload:) keyEquivalent:@"r"];
    [view addItemWithTitle:@"Reload from Origin" action:@selector(reloadOrigin:) keyEquivalent:@"R"];
    [view addItem:[NSMenuItem separatorItem]];
    [view addItemWithTitle:@"Split View" action:@selector(menuSplit:) keyEquivalent:@"n"];
    [[view itemAtIndex:5] setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagOption];
    [view addItemWithTitle:@"Unsplit" action:@selector(menuUnsplit:) keyEquivalent:@""];
    viewItem.submenu = view;

    NSMenuItem *histItem = [NSMenuItem new];
    [menubar addItem:histItem];
    NSMenu *hist = [[NSMenu alloc] initWithTitle:@"History"];
    [hist addItemWithTitle:@"Show History" action:@selector(showHistory:) keyEquivalent:@"y"];
    [hist addItemWithTitle:@"Show Downloads" action:@selector(showDownloads:) keyEquivalent:@"J"];
    histItem.submenu = hist;

    NSMenuItem *bmItem = [NSMenuItem new];
    [menubar addItem:bmItem];
    NSMenu *bm = [[NSMenu alloc] initWithTitle:@"Bookmarks"];
    [bm addItemWithTitle:@"Bookmark This Page" action:@selector(menuBookmark:) keyEquivalent:@"b"];
    [[bm itemAtIndex:0] setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagShift];
    [bm addItemWithTitle:@"Show Bookmarks" action:@selector(showBookmarks:) keyEquivalent:@""];
    bmItem.submenu = bm;

    [NSApp setMainMenu:menubar];
}

- (void)windowDidResize:(NSNotification *)notification { [self layout]; }
- (void)windowDidBecomeKey:(NSNotification *)notification { [self placeLights]; }
- (void)windowDidResignKey:(NSNotification *)notification { [self placeLights]; }
- (BOOL)windowShouldClose:(NSWindow *)sender { set_event(SEEK_QUIT, 0, 0, @"", @""); g_quit = 1; return YES; }

- (void)pickTab:(int64_t)tid { set_event(SEEK_TAB, tid, 0, @"", @""); }
- (void)closeTab:(int64_t)tid { set_event(SEEK_CLOSE, tid, 0, @"", @""); }
- (void)pinTab:(int64_t)tid { set_event(SEEK_PIN, tid, 0, @"", @""); }
- (void)duplicateURL:(NSString *)url { set_event(SEEK_NEW, 0, 0, url.length ? url : @"about:blank", @""); }
- (void)navigateTo:(NSString *)url {
    self.sheet.hidden = YES;
    set_event(SEEK_ADDRESS, 0, 0, url ?: @"", @"");
}
- (void)pickSpace:(NSInteger)index {
    NSString *name = (index >= 0 && index < (NSInteger)self.spaceRows.count) ? self.spaceRows[index][@"name"] : @"";
    set_event(SEEK_SPACE, index, 0, name, @"");
}
- (void)promptNewSpace {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"New Space";
    alert.informativeText = @"Organize tabs and give this space its own tint.";
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 220, 24)];
    input.placeholderString = @"e.g. Work, Reading, Research";
    alert.accessoryView = input;
    [alert addButtonWithTitle:@"Create"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *name = [input.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!name.length) name = @"Space";
        NSInteger colour = (self.spaceRows.count % 6) + 1;
        set_event(SEEK_NEW_SPACE, 0, (int)colour, name, @"");
    }
}
- (void)focusAddress {
    [self.window makeFirstResponder:self.addressPill.field];
    [self.addressPill.field selectText:nil];
}
- (void)showFind {
    self.findBar.hidden = NO;
    [self.window makeFirstResponder:self.findField];
    [self.findField selectText:nil];
}
- (void)closeFind:(id)sender {
    self.findBar.hidden = YES;
    [self.window makeFirstResponder:nil];
}
- (void)runFind:(id)sender {
    NSString *q = self.findField.stringValue ?: @"";
    if (q.length) set_event(SEEK_FIND, 0, 0, q, @"");
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (control == self.findField && commandSelector == @selector(cancelOperation:)) {
        [self closeFind:nil];
        return YES;
    }
    return NO;
}
- (void)hideOverlays {
    if (!self.peekHost.hidden) { [self closePeek:nil]; return; }
    if (!self.findBar.hidden) { [self closeFind:nil]; return; }
    if (!self.sheet.hidden) { self.sheet.hidden = YES; return; }
}
- (void)closeSheet:(id)sender { self.sheet.hidden = YES; }
- (void)goBack:(id)sender { set_event(SEEK_BACK, 0, 0, @"", @""); }
- (void)goForward:(id)sender { set_event(SEEK_FORWARD, 0, 0, @"", @""); }
- (void)goReload:(id)sender { set_event(SEEK_RELOAD, 0, 0, @"", @""); }
- (void)toggleFold:(id)sender { set_event(SEEK_SHORTCUT, 0, 0, @"s", @""); }
- (void)toggleDev:(id)sender {
    self.devBarOpen = !self.devBarOpen;
    self.devBar.hidden = !(self.developerOn || self.devBarOpen);
    set_event(SEEK_DEV, 0, 1, @"inspector", @"");
}
- (void)closeDevBar:(id)sender {
    self.devBarOpen = NO;
    self.devBar.hidden = YES;
}
- (void)keepPeek:(id)sender { set_event(SEEK_KEEP_PEEK, 0, 0, @"", @""); }
- (void)closePeek:(id)sender { set_event(SEEK_CLOSE_PEEK, 0, 0, @"", @""); }

- (void)showDownloads:(id)sender { [self toggleSheet:@"downloads"]; }
- (void)showBookmarks:(id)sender { [self toggleSheet:@"bookmarks"]; }
- (void)showHistory:(id)sender { [self toggleSheet:@"history"]; }
- (void)showSettings:(id)sender { [self toggleSheet:@"settings"]; }

- (void)toggleSheet:(NSString *)mode {
    if (!self.sheet.hidden && [self.sheetMode isEqualToString:mode]) {
        self.sheet.hidden = YES;
        return;
    }
    [self openSheet:mode];
}

- (void)openSheet:(NSString *)mode {
    self.sheetMode = mode;
    self.sheetSig = [self currentSheetSig];
    self.sheet.hidden = NO;
    [self layout];
    for (NSView *v in self.sheet.subviews.copy) [v removeFromSuperview];

    CGFloat w = self.sheet.bounds.size.width;
    CGFloat h = self.sheet.bounds.size.height;
    NSString *title = @"Panel";
    if ([mode isEqualToString:@"downloads"]) title = @"Downloads";
    else if ([mode isEqualToString:@"bookmarks"]) title = @"Bookmarks";
    else if ([mode isEqualToString:@"history"]) title = @"History";
    else if ([mode isEqualToString:@"settings"]) title = @"Settings";

    NSTextField *head = [NSTextField labelWithString:title];
    head.font = [NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold];
    head.textColor = seek_ink(self.sheet);
    head.frame = NSMakeRect(16, h - 32, w - 60, 20);
    [self.sheet addSubview:head];

    SeekIconButton *xBtn = [self icon:@"xmark" tip:@"Close (Esc)" action:@selector(closeSheet:)];
    xBtn.frame = NSMakeRect(w - 34, h - 34, 24, 24);
    [self.sheet addSubview:xBtn];

    NSView *div = [[NSView alloc] initWithFrame:NSMakeRect(0, h - 42, w, 1)];
    div.wantsLayer = YES;
    div.layer.backgroundColor = seek_hairline(self.sheet).CGColor;
    [self.sheet addSubview:div];

    if ([mode isEqualToString:@"settings"]) {
        [self buildSettingsForm:w height:h];
        return;
    }

    NSArray *items = [mode isEqualToString:@"downloads"] ? self.downloadRows
        : ([mode isEqualToString:@"bookmarks"] ? self.bookmarkRows : self.historyRows);
    if (items.count == 0) {
        NSString *emptyMsg = [mode isEqualToString:@"downloads"] ? @"No downloads yet"
            : ([mode isEqualToString:@"bookmarks"] ? @"No bookmarks yet — press ⇧⌘B" : @"No history yet");
        NSTextField *empty = [NSTextField labelWithString:emptyMsg];
        empty.font = [NSFont systemFontOfSize:12.5];
        empty.textColor = seek_muted(self.sheet);
        empty.alignment = NSTextAlignmentCenter;
        empty.frame = NSMakeRect(16, h / 2 - 20, w - 32, 20);
        [self.sheet addSubview:empty];
        return;
    }

    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 8, w, h - 54)];
    sc.drawsBackground = NO;
    sc.hasVerticalScroller = YES;
    sc.autohidesScrollers = YES;
    sc.borderType = NSNoBorder;
    SeekFlipped *doc = [[SeekFlipped alloc] initWithFrame:NSMakeRect(0, 0, w, MAX(items.count * 44 + 8, h - 54))];
    CGFloat ry = 4;
    NSInteger idx = 0;
    for (NSDictionary *item in items) {
        NSString *primary = [mode isEqualToString:@"downloads"] ? (item[@"filename"] ?: @"download") : (item[@"title"] ?: item[@"url"] ?: @"");
        NSString *secondary = [mode isEqualToString:@"downloads"] ? (item[@"path"] ?: @"") : (item[@"url"] ?: @"");
        NSButton *row = [[NSButton alloc] initWithFrame:NSMakeRect(8, ry, w - 16 - ([mode isEqualToString:@"bookmarks"] ? 26 : 0), 40)];
        row.bordered = NO;
        row.wantsLayer = YES;
        row.layer.cornerRadius = 8;
        row.title = @"";
        row.tag = idx;
        row.target = self;
        row.action = [mode isEqualToString:@"downloads"] ? @selector(revealDownload:) : @selector(openSheetURL:);
        NSTextField *t1 = [NSTextField labelWithString:primary];
        t1.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
        t1.textColor = seek_ink(self.sheet);
        t1.lineBreakMode = NSLineBreakByTruncatingTail;
        t1.frame = NSMakeRect(10, 20, row.bounds.size.width - 18, 16);
        NSTextField *t2 = [NSTextField labelWithString:secondary];
        t2.font = [NSFont systemFontOfSize:10.5];
        t2.textColor = seek_muted(self.sheet);
        t2.lineBreakMode = NSLineBreakByTruncatingMiddle;
        t2.frame = NSMakeRect(10, 4, row.bounds.size.width - 18, 14);
        [row addSubview:t1];
        [row addSubview:t2];
        [doc addSubview:row];
        if ([mode isEqualToString:@"bookmarks"]) {
            SeekIconButton *del = [self icon:@"trash" tip:@"Remove Bookmark" action:@selector(deleteBookmarkRow:)];
            del.tag = [item[@"id"] integerValue];
            del.frame = NSMakeRect(w - 32, ry + 8, 24, 24);
            [doc addSubview:del];
        }
        ry += 42;
        idx++;
    }
    doc.frame = NSMakeRect(0, 0, w, MAX(ry + 6, h - 54));
    sc.documentView = doc;
    [self.sheet addSubview:sc];
}

- (void)openSheetURL:(NSButton *)sender {
    NSArray *items = [self.sheetMode isEqualToString:@"bookmarks"] ? self.bookmarkRows : self.historyRows;
    if (sender.tag >= 0 && sender.tag < (NSInteger)items.count) {
        NSString *url = items[sender.tag][@"url"];
        if (url.length) [self navigateTo:url];
    }
}
- (void)revealDownload:(NSButton *)sender {
    if (sender.tag >= 0 && sender.tag < (NSInteger)self.downloadRows.count) {
        NSString *path = self.downloadRows[sender.tag][@"path"];
        if (path.length) [[NSWorkspace sharedWorkspace] selectFile:path inFileViewerRootedAtPath:@""];
    }
}
- (void)deleteBookmarkRow:(NSButton *)sender {
    if (sender.tag > 0) set_event(SEEK_DELETE_BOOKMARK, sender.tag, 0, @"", @"");
}
- (CGFloat)settingsSection:(NSString *)title y:(CGFloat)y width:(CGFloat)width in:(NSView *)doc {
    NSTextField *head = [NSTextField labelWithString:title];
    head.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
    head.textColor = seek_muted(self.sheet);
    head.frame = NSMakeRect(16, y, width - 32, 16);
    [doc addSubview:head];
    return y + 22;
}

- (CGFloat)settingsLabel:(NSString *)title y:(CGFloat)y in:(NSView *)doc {
    NSTextField *label = [NSTextField labelWithString:title];
    label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    label.textColor = seek_ink(self.sheet);
    label.frame = NSMakeRect(16, y + 2, 108, 18);
    [doc addSubview:label];
    return y;
}

- (NSPopUpButton *)settingsPopup:(NSArray<NSString *> *)titles frame:(NSRect)frame action:(SEL)action {
    NSPopUpButton *pop = [[NSPopUpButton alloc] initWithFrame:frame pullsDown:NO];
    pop.controlSize = NSControlSizeSmall;
    [pop addItemsWithTitles:titles];
    pop.target = self;
    pop.action = action;
    return pop;
}

- (NSTextField *)settingsField:(NSString *)value placeholder:(NSString *)placeholder frame:(NSRect)frame action:(SEL)action {
    NSTextField *field = [[NSTextField alloc] initWithFrame:frame];
    field.font = [NSFont systemFontOfSize:12];
    field.placeholderString = placeholder;
    field.stringValue = value ?: @"";
    field.target = self;
    field.action = action;
    field.delegate = self;
    return field;
}

- (void)buildSettingsForm:(CGFloat)width height:(CGFloat)height {
    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 8, width, MAX(80, height - 54))];
    sc.drawsBackground = NO;
    sc.hasVerticalScroller = YES;
    sc.autohidesScrollers = YES;
    sc.borderType = NSNoBorder;
    SeekFlipped *doc = [[SeekFlipped alloc] initWithFrame:NSZeroRect];
    CGFloat y = 10;
    CGFloat cx = 128;
    CGFloat cw = MAX(120, width - cx - 18);

    y = [self settingsSection:@"Appearance" y:y width:width in:doc];
    [self settingsLabel:@"Theme" y:y in:doc];
    NSSegmentedControl *appSeg = [NSSegmentedControl segmentedControlWithLabels:@[@"System", @"Light", @"Dark"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(settingsAppearance:)];
    appSeg.controlSize = NSControlSizeSmall;
    appSeg.selectedSegment = [self.appearance isEqualToString:@"light"] ? 1 : ([self.appearance isEqualToString:@"dark"] ? 2 : 0);
    appSeg.frame = NSMakeRect(cx, y, cw, 24);
    [doc addSubview:appSeg];
    y += 32;

    [self settingsLabel:@"Accent" y:y in:doc];
    NSArray *accents = @[@"System", @"Blue", @"Teal", @"Green", @"Amber", @"Red", @"Violet"];
    NSArray *accentKeys = @[@"system", @"blue", @"teal", @"green", @"amber", @"red", @"violet"];
    NSPopUpButton *accentPop = [self settingsPopup:accents frame:NSMakeRect(cx, y, cw, 24) action:@selector(settingsAccent:)];
    NSUInteger aidx = [accentKeys indexOfObject:self.accent ?: @"system"];
    [accentPop selectItemAtIndex:aidx == NSNotFound ? 0 : aidx];
    [doc addSubview:accentPop];
    y += 32;

    [self settingsLabel:@"Density" y:y in:doc];
    NSSegmentedControl *density = [NSSegmentedControl segmentedControlWithLabels:@[@"Regular", @"Compact"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(settingsDensity:)];
    density.controlSize = NSControlSizeSmall;
    density.selectedSegment = self.compact ? 1 : 0;
    density.frame = NSMakeRect(cx, y, cw, 24);
    [doc addSubview:density];
    y += 32;

    [self settingsLabel:@"Zoom" y:y in:doc];
    NSArray *zooms = @[@"80%", @"90%", @"100%", @"110%", @"125%", @"150%"];
    NSPopUpButton *zoomPop = [self settingsPopup:zooms frame:NSMakeRect(cx, y, cw, 24) action:@selector(settingsZoom:)];
    NSArray *zoomVals = @[@80, @90, @100, @110, @125, @150];
    NSUInteger zidx = [zoomVals indexOfObject:@(self.pageZoom > 0 ? (NSInteger)lround(self.pageZoom * 100.0) : 100)];
    [zoomPop selectItemAtIndex:zidx == NSNotFound ? 2 : zidx];
    [doc addSubview:zoomPop];
    y += 32;

    [self settingsLabel:@"New tab text" y:y in:doc];
    NSArray *fonts = @[@"13", @"14", @"16", @"18", @"20", @"22"];
    NSPopUpButton *fontPop = [self settingsPopup:fonts frame:NSMakeRect(cx, y, cw, 24) action:@selector(settingsFont:)];
    NSUInteger fidx = [fonts indexOfObject:[NSString stringWithFormat:@"%ld", (long)self.fontSize]];
    [fontPop selectItemAtIndex:fidx == NSNotFound ? 2 : fidx];
    [doc addSubview:fontPop];
    y += 34;

    NSButton *vibrancy = [NSButton checkboxWithTitle:@"Translucent window" target:self action:@selector(settingsVibrancy:)];
    vibrancy.state = self.vibrancyOn ? NSControlStateValueOn : NSControlStateValueOff;
    vibrancy.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:vibrancy];
    y += 36;

    y = [self settingsSection:@"Browsing" y:y width:width in:doc];
    [self settingsLabel:@"Search" y:y in:doc];
    NSArray *engines = @[@"DuckDuckGo", @"Google", @"Brave", @"Kagi", @"Startpage", @"Ecosia", @"Bing", @"Qwant", @"Custom"];
    NSArray *engKeys = @[@"duckduckgo", @"google", @"brave", @"kagi", @"startpage", @"ecosia", @"bing", @"qwant", @"custom"];
    NSPopUpButton *engPop = [self settingsPopup:engines frame:NSMakeRect(cx, y, cw, 24) action:@selector(settingsEngine:)];
    NSUInteger eidx = [engKeys indexOfObject:self.engineName ?: @"duckduckgo"];
    [engPop selectItemAtIndex:eidx == NSNotFound ? 0 : eidx];
    [doc addSubview:engPop];
    y += 32;

    [self settingsLabel:@"Custom URL" y:y in:doc];
    NSTextField *custom = [self settingsField:self.customEngine placeholder:@"https://example.com/search?q=%s" frame:NSMakeRect(cx, y, cw, 22) action:@selector(settingsCustomEngine:)];
    [doc addSubview:custom];
    y += 32;

    [self settingsLabel:@"Homepage" y:y in:doc];
    NSTextField *home = [self settingsField:self.homepage placeholder:@"https://example.com" frame:NSMakeRect(cx, y, cw, 22) action:@selector(settingsHomepage:)];
    [doc addSubview:home];
    y += 32;

    [self settingsLabel:@"New tab" y:y in:doc];
    NSPopUpButton *tabPop = [self settingsPopup:@[@"New tab page", @"Homepage", @"Blank page"] frame:NSMakeRect(cx, y, cw, 24) action:@selector(settingsNewTab:)];
    NSInteger nidx = [self.newTabMode isEqualToString:@"homepage"] ? 1 : ([self.newTabMode isEqualToString:@"blank"] ? 2 : 0);
    [tabPop selectItemAtIndex:nidx];
    [doc addSubview:tabPop];
    y += 32;

    [self settingsLabel:@"Open tabs" y:y in:doc];
    NSSegmentedControl *place = [NSSegmentedControl segmentedControlWithLabels:@[@"At end", @"After current"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(settingsTabPlace:)];
    place.controlSize = NSControlSizeSmall;
    place.selectedSegment = [self.tabPlace isEqualToString:@"after"] ? 1 : 0;
    place.frame = NSMakeRect(cx, y, cw, 24);
    [doc addSubview:place];
    y += 34;

    NSButton *restore = [NSButton checkboxWithTitle:@"Restore previous session" target:self action:@selector(settingsRestore:)];
    restore.state = self.restoreOn ? NSControlStateValueOn : NSControlStateValueOff;
    restore.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:restore];
    y += 28;
    NSButton *peekChk = [NSButton checkboxWithTitle:@"Shift-click opens Peek" target:self action:@selector(settingsPeek:)];
    peekChk.state = self.peekOn ? NSControlStateValueOn : NSControlStateValueOff;
    peekChk.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:peekChk];
    y += 36;

    y = [self settingsSection:@"Interface" y:y width:width in:doc];
    [self settingsLabel:@"Sidebar" y:y in:doc];
    NSSegmentedControl *side = [NSSegmentedControl segmentedControlWithLabels:@[@"Left", @"Right"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(settingsSide:)];
    side.controlSize = NSControlSizeSmall;
    side.selectedSegment = self.sidebarRight ? 1 : 0;
    side.frame = NSMakeRect(cx, y, cw, 24);
    [doc addSubview:side];
    y += 34;
    NSButton *bar = [NSButton checkboxWithTitle:@"Show bookmarks bar" target:self action:@selector(settingsBookmarksBar:)];
    bar.state = self.bookmarksBar ? NSControlStateValueOn : NSControlStateValueOff;
    bar.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:bar];
    y += 28;
    NSButton *status = [NSButton checkboxWithTitle:@"Show status bar" target:self action:@selector(settingsStatusBar:)];
    status.state = self.statusBarOn ? NSControlStateValueOn : NSControlStateValueOff;
    status.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:status];
    y += 34;
    NSButton *layBtn = [NSButton buttonWithTitle:self.sidebarLayout ? @"Switch to Top Bar" : @"Switch to Sidebar" target:self action:@selector(menuLayout:)];
    layBtn.bezelStyle = NSBezelStyleRounded;
    layBtn.controlSize = NSControlSizeSmall;
    layBtn.frame = NSMakeRect(16, y, width - 32, 26);
    [doc addSubview:layBtn];
    y += 40;

    y = [self settingsSection:@"Privacy" y:y width:width in:doc];
    NSButton *shieldChk = [NSButton checkboxWithTitle:@"Ad and tracker shield" target:self action:@selector(settingsShield:)];
    shieldChk.state = self.shieldOn ? NSControlStateValueOn : NSControlStateValueOff;
    shieldChk.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:shieldChk];
    y += 30;
    [self settingsLabel:@"Shield" y:y in:doc];
    NSSegmentedControl *level = [NSSegmentedControl segmentedControlWithLabels:@[@"Standard", @"Strict"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(settingsShieldLevel:)];
    level.controlSize = NSControlSizeSmall;
    level.selectedSegment = [self.shieldLevel isEqualToString:@"strict"] ? 1 : 0;
    level.frame = NSMakeRect(cx, y, cw, 24);
    [doc addSubview:level];
    y += 34;
    NSButton *js = [NSButton checkboxWithTitle:@"Enable JavaScript" target:self action:@selector(settingsJavascript:)];
    js.state = self.javascriptOn ? NSControlStateValueOn : NSControlStateValueOff;
    js.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:js];
    y += 28;
    NSButton *siteShield = [NSButton checkboxWithTitle:@"Pause shield on this site" target:self action:@selector(settingsSiteShield:)];
    siteShield.state = self.siteShield ? NSControlStateValueOn : NSControlStateValueOff;
    siteShield.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:siteShield];
    y += 28;
    NSButton *devLocal = [NSButton checkboxWithTitle:@"Developer tools on localhost" target:self action:@selector(settingsDevLocal:)];
    devLocal.state = self.devLocal ? NSControlStateValueOn : NSControlStateValueOff;
    devLocal.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:devLocal];
    y += 36;

    y = [self settingsSection:@"Tabs" y:y width:width in:doc];
    NSString *archiveTitle = [NSString stringWithFormat:@"Auto-archive inactive tabs (%ldh)", (long)MAX(1, self.archiveHours)];
    NSButton *archChk = [NSButton checkboxWithTitle:archiveTitle target:self action:@selector(settingsArchive:)];
    archChk.state = self.archiveOn ? NSControlStateValueOn : NSControlStateValueOff;
    archChk.frame = NSMakeRect(16, y, width - 32, 20);
    [doc addSubview:archChk];
    y += 30;
    [self settingsLabel:@"Archive after" y:y in:doc];
    NSPopUpButton *hours = [self settingsPopup:@[@"6 hours", @"12 hours", @"24 hours", @"48 hours", @"72 hours"] frame:NSMakeRect(cx, y, cw, 24) action:@selector(settingsArchiveHours:)];
    NSArray *hourVals = @[@6, @12, @24, @48, @72];
    NSUInteger hidx = [hourVals indexOfObject:@(self.archiveHours)];
    [hours selectItemAtIndex:hidx == NSNotFound ? 1 : hidx];
    [doc addSubview:hours];
    y += 28;

    doc.frame = NSMakeRect(0, 0, width, y + 12);
    sc.documentView = doc;
    [self.sheet addSubview:sc];
}

- (void)settingsAppearance:(NSSegmentedControl *)sender {
    set_event(SEEK_SETTINGS, 0, (int)sender.selectedSegment, @"appearance", @"");
}
- (void)settingsEngine:(NSPopUpButton *)sender {
    set_event(SEEK_SETTINGS, 0, (int)sender.indexOfSelectedItem, @"engine", @"");
}
- (void)settingsShield:(NSButton *)sender {
    int on = sender.state == NSControlStateValueOn ? 1 : 0;
    self.shieldOn = on != 0;
    set_event(SEEK_SETTINGS, 0, on, @"shield", @"");
}
- (void)settingsArchive:(NSButton *)sender {
    int on = sender.state == NSControlStateValueOn ? 1 : 0;
    self.archiveOn = on != 0;
    set_event(SEEK_SETTINGS, 0, on, @"archive", @"");
}
- (void)settingsAccent:(NSPopUpButton *)sender {
    NSArray *keys = @[@"system", @"blue", @"teal", @"green", @"amber", @"red", @"violet"];
    NSInteger i = sender.indexOfSelectedItem;
    NSString *name = (i >= 0 && i < (NSInteger)keys.count) ? keys[i] : @"system";
    self.accent = name;
    set_event(SEEK_SETTINGS, 0, (int)i, @"accent", name);
}
- (void)settingsDensity:(NSSegmentedControl *)sender {
    self.compact = sender.selectedSegment == 1;
    set_event(SEEK_SETTINGS, 0, (int)sender.selectedSegment, @"density", @"");
}
- (void)settingsVibrancy:(NSButton *)sender {
    self.vibrancyOn = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.vibrancyOn ? 1 : 0, @"vibrancy", @"");
}
- (void)settingsZoom:(NSPopUpButton *)sender {
    NSArray *vals = @[@80, @90, @100, @110, @125, @150];
    NSInteger i = sender.indexOfSelectedItem;
    int percent = (i >= 0 && i < (NSInteger)vals.count) ? [vals[i] intValue] : 100;
    self.pageZoom = percent / 100.0;
    set_event(SEEK_SETTINGS, 0, percent, @"zoom", @"");
}
- (void)settingsFont:(NSPopUpButton *)sender {
    int size = sender.titleOfSelectedItem.intValue;
    if (size <= 0) size = 16;
    self.fontSize = size;
    set_event(SEEK_SETTINGS, 0, size, @"font_size", @"");
}
- (void)settingsCustomEngine:(NSTextField *)sender {
    set_event(SEEK_SETTINGS, 0, 8, @"custom_engine", sender.stringValue ?: @"");
}
- (void)settingsHomepage:(NSTextField *)sender {
    set_event(SEEK_SETTINGS, 0, 0, @"homepage", sender.stringValue ?: @"");
}
- (void)settingsNewTab:(NSPopUpButton *)sender {
    self.newTabMode = sender.indexOfSelectedItem == 1 ? @"homepage" : (sender.indexOfSelectedItem == 2 ? @"blank" : @"page");
    set_event(SEEK_SETTINGS, 0, (int)sender.indexOfSelectedItem, @"new_tab", @"");
}
- (void)settingsTabPlace:(NSSegmentedControl *)sender {
    self.tabPlace = sender.selectedSegment == 1 ? @"after" : @"end";
    set_event(SEEK_SETTINGS, 0, (int)sender.selectedSegment, @"tab_place", @"");
}
- (void)settingsRestore:(NSButton *)sender {
    self.restoreOn = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.restoreOn ? 1 : 0, @"restore", @"");
}
- (void)settingsPeek:(NSButton *)sender {
    self.peekOn = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.peekOn ? 1 : 0, @"peek", @"");
}
- (void)settingsSide:(NSSegmentedControl *)sender {
    self.sidebarRight = sender.selectedSegment == 1;
    set_event(SEEK_SETTINGS, 0, self.sidebarRight ? 1 : 0, @"sidebar_side", @"");
}
- (void)settingsBookmarksBar:(NSButton *)sender {
    self.bookmarksBar = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.bookmarksBar ? 1 : 0, @"bookmarks_bar", @"");
}
- (void)settingsStatusBar:(NSButton *)sender {
    self.statusBarOn = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.statusBarOn ? 1 : 0, @"status_bar", @"");
}
- (void)settingsShieldLevel:(NSSegmentedControl *)sender {
    self.shieldLevel = sender.selectedSegment == 1 ? @"strict" : @"standard";
    set_event(SEEK_SETTINGS, 0, (int)sender.selectedSegment, @"shield_level", @"");
}
- (void)settingsJavascript:(NSButton *)sender {
    self.javascriptOn = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.javascriptOn ? 1 : 0, @"javascript", @"");
}
- (void)settingsSiteShield:(NSButton *)sender {
    self.siteShield = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.siteShield ? 1 : 0, @"site_shield", @"");
}
- (void)settingsDevLocal:(NSButton *)sender {
    self.devLocal = sender.state == NSControlStateValueOn;
    set_event(SEEK_SETTINGS, 0, self.devLocal ? 1 : 0, @"developer_local", @"");
}
- (void)settingsArchiveHours:(NSPopUpButton *)sender {
    NSArray *vals = @[@6, @12, @24, @48, @72];
    NSInteger i = sender.indexOfSelectedItem;
    int hours = (i >= 0 && i < (NSInteger)vals.count) ? [vals[i] intValue] : 12;
    self.archiveHours = hours;
    set_event(SEEK_SETTINGS, 0, hours, @"archive_hours", @"");
}

- (void)menuNew:(id)sender { set_event(SEEK_NEW, 0, 0, @"about:blank", @""); }
- (void)menuClose:(id)sender { set_event(SEEK_CLOSE, 0, 0, @"", @""); }
- (void)menuReopen:(id)sender { set_event(SEEK_REOPEN, 0, 0, @"", @""); }
- (void)menuLayout:(id)sender { set_event(SEEK_LAYOUT, 0, 0, @"", @""); }
- (void)menuSplit:(id)sender { set_event(SEEK_SPLIT, 0, 0, @"", @""); }
- (void)menuUnsplit:(id)sender { set_event(SEEK_UNSPLIT, 0, 0, @"", @""); }
- (void)menuFind:(id)sender { [self showFind]; }
- (void)menuHistory:(id)sender { [self showHistory:sender]; }
- (void)menuBookmark:(id)sender { set_event(SEEK_BOOKMARK, 0, 1, @"", @""); }
- (void)openInspector:(id)sender { set_event(SEEK_DEV, 0, 1, @"inspector", @""); }
- (void)reloadOrigin:(id)sender { set_event(SEEK_RELOAD, 0, 1, @"", @""); }

- (NSString *)currentSpaceName {
    if (self.spaceIndex >= 0 && self.spaceIndex < (NSInteger)self.spaceRows.count) {
        return self.spaceRows[self.spaceIndex][@"name"] ?: @"";
    }
    return @"";
}

- (NSString *)blankSignature {
    NSMutableArray *parts = [NSMutableArray arrayWithObjects:seek_dark(self.root) ? @"d" : @"l",
        [NSString stringWithFormat:@"%ld", (long)self.colour],
        [self currentSpaceName] ?: @"",
        [NSString stringWithFormat:@"%ld", (long)self.fontSize],
        self.newTabMode ?: @"page", nil];
    NSInteger shown = 0;
    for (NSDictionary *b in self.bookmarkRows) {
        if (shown >= 8) break;
        [parts addObject:b[@"url"] ?: @""];
        shown++;
    }
    return [parts componentsJoinedByString:@"|"];
}

- (void)loadPane:(SeekPane *)p url:(NSString *)url {
    if (!p.web) return;
    if (@available(macOS 11.0, *)) p.web.pageZoom = self.pageZoom > 0 ? self.pageZoom : 1.0;
    if (!url.length || [url isEqualToString:@"about:blank"]) {
        NSString *sig = [self blankSignature];
        if (p.blankLoaded && [p.blankSig isEqualToString:sig]) return;
        p.blankLoaded = YES;
        p.blankSig = sig;
        NSString *html = [self.newTabMode isEqualToString:@"blank"]
            ? [NSString stringWithFormat:@"<!doctype html><html><head><meta charset='utf-8'><style>html,body{height:100%%;margin:0;background:%@}</style></head><body></body></html>", seek_dark(self.root) ? @"#18181a" : @"#fafafb"]
            : blank_page(seek_dark(self.root), self.bookmarkRows, [self currentSpaceName], self.colour, self.fontSize);
        [p.web loadHTMLString:html baseURL:[NSURL URLWithString:@"about:blank"]];
        return;
    }
    p.blankLoaded = NO;
    p.blankSig = @"";
    if (![p.web.URL.absoluteString isEqualToString:url]) {
        NSURL *u = [NSURL URLWithString:url];
        if (u) [p.web loadRequest:[NSURLRequest requestWithURL:u]];
        else [self loadPane:p url:@"about:blank"];
    }
}

- (NSString *)currentSheetSig {
    return [NSString stringWithFormat:@"%@|%lu|%lu|%lu|%@|%@|%d|%d|%d|%d|%d|%@|%d|%ld",
        self.sheetMode ?: @"",
        (unsigned long)self.bookmarkRows.count,
        (unsigned long)self.downloadRows.count,
        (unsigned long)self.historyRows.count,
        self.appearance ?: @"",
        self.engineName ?: @"",
        self.shieldOn, self.compact, self.sidebarRight, self.bookmarksBar, self.statusBarOn,
        self.accent ?: @"",
        self.siteShield, (long)self.archiveHours];
}

- (void)applyJSON:(NSString *)json {
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return;
    self.sidebarLayout = ![obj[@"layout"] isEqual:@"top"];
    self.sidebarFolded = [obj[@"folded"] boolValue];
    self.selectedId = [obj[@"selected"] longLongValue];
    self.colour = [obj[@"colour"] integerValue];
    self.gradStart = obj[@"grad_start"] ?: @"";
    self.gradEnd = obj[@"grad_end"] ?: @"";
    self.appearance = obj[@"appearance"] ?: @"system";
    self.accent = obj[@"accent"] ?: @"system";
    self.compact = [obj[@"density"] isEqual:@"compact"];
    self.vibrancyOn = obj[@"vibrancy"] ? [obj[@"vibrancy"] boolValue] : YES;
    self.pageZoom = [obj[@"zoom"] doubleValue] > 0 ? [obj[@"zoom"] doubleValue] / 100.0 : 1.0;
    self.fontSize = [obj[@"font_size"] integerValue] > 0 ? [obj[@"font_size"] integerValue] : 16;
    self.homepage = obj[@"homepage"] ?: @"";
    self.newTabMode = obj[@"new_tab"] ?: @"page";
    self.restoreOn = obj[@"restore"] ? [obj[@"restore"] boolValue] : YES;
    self.tabPlace = obj[@"tab_place"] ?: @"end";
    self.sidebarRight = [obj[@"sidebar_side"] isEqual:@"right"];
    self.bookmarksBar = [obj[@"bookmarks_bar"] boolValue];
    self.statusBarOn = [obj[@"status_bar"] boolValue];
    self.shieldLevel = obj[@"shield_level"] ?: @"standard";
    self.javascriptOn = obj[@"javascript"] ? [obj[@"javascript"] boolValue] : YES;
    self.customEngine = obj[@"custom_engine"] ?: @"";
    self.archiveHours = [obj[@"archive_hours"] integerValue] > 0 ? [obj[@"archive_hours"] integerValue] : 12;
    self.peekOn = obj[@"peek_on"] ? [obj[@"peek_on"] boolValue] : YES;
    self.devLocal = obj[@"dev_local"] ? [obj[@"dev_local"] boolValue] : YES;
    self.siteShield = [obj[@"site_shield"] boolValue];
    self.shieldOn = obj[@"shield"] ? [obj[@"shield"] boolValue] : YES;
    self.archiveOn = obj[@"archive_on"] ? [obj[@"archive_on"] boolValue] : YES;
    self.engineName = obj[@"engine"] ?: @"duckduckgo";
    self.bookmarked = [obj[@"bookmarked"] boolValue];
    [self applyAppearance];

    NSString *addr = obj[@"address"] ?: @"";
    self.currentURL = addr;
    BOOL hasURL = addr.length > 0 && ![addr isEqualToString:@"about:blank"];
    self.addressPill.hasURL = hasURL;
    self.addressPill.secure = [addr hasPrefix:@"https://"];
    self.addressPill.bookmarked = self.bookmarked;
    if (![self.addressPill.field currentEditor]) {
        self.addressPill.field.stringValue = hasURL ? addr : @"";
    }
    [self.addressPill setNeedsLayout:YES];
    [self.addressPill paint];

    self.window.title = obj[@"title"] ?: @"Seek";
    [self.tabRows removeAllObjects];
    for (NSDictionary *t in obj[@"tabs"] ?: @[]) [self.tabRows addObject:t];
    [self.spaceRows removeAllObjects];
    for (NSDictionary *s in obj[@"spaces"] ?: @[]) [self.spaceRows addObject:s];
    self.spaceIndex = [obj[@"space_index"] integerValue];
    [self.profileRows removeAllObjects];
    for (NSDictionary *p in obj[@"profiles"] ?: @[]) [self.profileRows addObject:p];
    [self.downloadRows removeAllObjects];
    for (NSDictionary *d in obj[@"downloads"] ?: @[]) [self.downloadRows addObject:d];
    [self.bookmarkRows removeAllObjects];
    for (NSDictionary *b in obj[@"bookmarks"] ?: @[]) [self.bookmarkRows addObject:b];
    [self.historyRows removeAllObjects];
    for (NSDictionary *h in obj[@"history"] ?: @[]) [self.historyRows addObject:h];

    NSArray *panes = obj[@"panes"] ?: @[];
    self.activePaneCount = MAX(1, (NSInteger)panes.count);
    NSString *store = obj[@"store"] ?: @"default";
    BOOL priv = [obj[@"private"] boolValue];
    NSInteger i = 0;
    for (NSDictionary *pane in panes) {
        SeekPane *p = [self paneAt:i store:store priv:priv];
        [self loadPane:p url:pane[@"url"] ?: @"about:blank"];
        i++;
    }
    if (panes.count == 0) {
        SeekPane *p = [self paneAt:0 store:store priv:priv];
        [self loadPane:p url:@"about:blank"];
    }
    NSString *peek = obj[@"peek"];
    if ([peek isKindOfClass:[NSString class]] && peek.length) {
        self.peekHost.hidden = NO;
        self.peekHost.layer.backgroundColor = seek_ground(self.peekHost).CGColor;
        self.peekHost.layer.borderColor = seek_hairline(self.peekHost).CGColor;
        self.peekBar.layer.backgroundColor = seek_frame(self.peekBar).CGColor;
        NSString *h = host_of(peek);
        self.peekLabel.stringValue = h.length ? h : peek;
        self.peekLabel.textColor = seek_ink(self.peekBar);
        if (![self.peekWeb.URL.absoluteString isEqualToString:peek]) {
            [self.peekWeb loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:peek]]];
        }
    } else {
        self.peekHost.hidden = YES;
    }
    self.developerOn = [obj[@"developer"] boolValue];
    self.devBar.hidden = !(self.developerOn || self.devBarOpen);
    self.pendingCSS = obj[@"css"] ?: @"";
    if (!self.sheet.hidden && self.sheetMode.length) {
        BOOL editing = NO;
        if ([self.window.firstResponder isKindOfClass:[NSTextView class]]) {
            editing = [(NSTextView *)self.window.firstResponder isDescendantOf:self.sheet];
        }
        NSString *sig = [self currentSheetSig];
        if (!editing && ![sig isEqualToString:self.sheetSig]) {
            self.sheetSig = sig;
            [self openSheet:self.sheetMode];
        }
    }
    [self updateNavState];
    [self rebuildChrome];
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
                if (ev.keyCode == 53) {
                    [g_app hideOverlays];
                }
                NSEventModifierFlags f = ev.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
                NSString *chars = ev.charactersIgnoringModifiers.lowercaseString ?: @"";
                if ((f & NSEventModifierFlagCommand) && chars.length) {
                    if (([chars isEqualToString:@"l"] || [chars isEqualToString:@"k"]) && !(f & NSEventModifierFlagShift) && !(f & NSEventModifierFlagOption)) {
                        [g_app focusAddress];
                    } else if ([chars isEqualToString:@"f"] && !(f & NSEventModifierFlagShift) && !(f & NSEventModifierFlagOption)) {
                        [g_app showFind];
                    } else if ([chars isEqualToString:@","] && !(f & NSEventModifierFlagShift)) {
                        [g_app showSettings:nil];
                    } else if ([chars isEqualToString:@"y"] && !(f & NSEventModifierFlagShift)) {
                        [g_app showHistory:nil];
                    } else if ([chars isEqualToString:@"j"] && (f & NSEventModifierFlagShift)) {
                        [g_app showDownloads:nil];
                    }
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
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
        [g_app placeLights];
        if (g_quit) return SEEK_QUIT;
        if (g_smoke && [NSDate date].timeIntervalSince1970 >= g_smoke_until) return SEEK_QUIT;
        return take_event();
    }
}

int64_t seek_event_id(void) { return g_cur.ident; }
int seek_event_flag(void) { return g_cur.flag; }
const char *seek_event_text(void) { return g_cur.text; }
const char *seek_event_title(void) { return g_cur.title; }

void seek_render(const char *json) {
    if (!g_app || !json) return;
    @autoreleasepool { [g_app applyJSON:[NSString stringWithUTF8String:json]]; }
}

void seek_load(int pane, const char *url) {
    if (!g_app || !url) return;
    SeekPane *p = [g_app paneAt:pane store:@"default" priv:NO];
    [g_app loadPane:p url:[NSString stringWithUTF8String:url]];
}

void seek_eval(int pane, const char *js) {
    if (!g_app || !js) return;
    SeekPane *p = [g_app paneAt:pane store:@"default" priv:NO];
    [p.web evaluateJavaScript:[NSString stringWithUTF8String:js] completionHandler:nil];
}
static WKWebView *web_at(int pane) {
    if (!g_app || g_app.panes.count == 0) return nil;
    if (pane >= 0 && pane < (int)g_app.panes.count && g_app.panes[pane].web) return g_app.panes[pane].web;
    return [g_app activeWeb];
}
void seek_back(int pane) { [web_at(pane) goBack]; }
void seek_forward(int pane) { [web_at(pane) goForward]; }
void seek_reload(int pane, int from_origin) {
    WKWebView *w = web_at(pane);
    if (!w) return;
    if (from_origin) [w reloadFromOrigin]; else [w reload];
}
void seek_find(int pane, const char *text) {
    if (!text) return;
    WKWebView *w = web_at(pane);
    if (!w) return;
    if (@available(macOS 13.0, *)) {
        [w findString:[NSString stringWithUTF8String:text] withConfiguration:[WKFindConfiguration new] completionHandler:^(WKFindResult *r) { (void)r; }];
    }
}
static NSString *g_ruleSource = nil;
void seek_set_shield(const char *json, int enabled) {
    if (!g_app || !json) return;
    g_app.shieldOn = enabled != 0;
    NSString *src = [NSString stringWithUTF8String:json] ?: @"[]";
    if (g_ruleSource && [g_ruleSource isEqualToString:src] && g_app.ruleList) {
        [g_app refreshRules];
        return;
    }
    g_ruleSource = [src copy];
    NSString *ident = enabled ? @"seek.shield.strict" : @"seek.shield";
    if ([src containsString:@"third-party"]) ident = @"seek.shield";
    [[WKContentRuleListStore defaultStore] compileContentRuleListForIdentifier:ident encodedContentRuleList:src completionHandler:^(WKContentRuleList *list, NSError *error) {
        if (list) {
            g_app.ruleList = list;
            [g_app refreshRules];
        }
        (void)error;
    }];
}
void seek_set_zoom(int64_t percent) {
    if (!g_app) return;
    if (percent < 50) percent = 50;
    if (percent > 200) percent = 200;
    g_app.pageZoom = percent / 100.0;
    if (@available(macOS 11.0, *)) {
        for (SeekPane *p in g_app.panes) {
            if (p.web) p.web.pageZoom = g_app.pageZoom;
        }
        if (g_app.peekWeb) g_app.peekWeb.pageZoom = g_app.pageZoom;
    }
}
void seek_set_javascript(int enabled) {
    if (!g_app) return;
    g_app.javascriptOn = enabled != 0;
    for (SeekPane *p in g_app.panes) {
        if (p.web) p.web.configuration.preferences.javaScriptEnabled = g_app.javascriptOn;
    }
}
void seek_apply_css(int pane, const char *css) {
    if (!g_app) return;
    g_app.pendingCSS = css ? [NSString stringWithUTF8String:css] : @"";
    if (pane < 0 || pane >= (int)g_app.panes.count || !g_app.panes[pane].web) return;
    SeekPane *p = g_app.panes[pane];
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
    WKWebView *w = web_at(pane);
    if (!w) return;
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
