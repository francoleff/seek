#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <Security/Security.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <sqlite3.h>
#import "seek.h"

static const CGFloat kSide = 232;
static const CGFloat kStrip = 52;
static const CGFloat kGap = 10;
static const CGFloat kRadius = 10;
static const CGFloat kPin = 34;
static const CGFloat kRow = 32;
static const CGFloat kField = 32;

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

static NSString *blank_page(BOOL dark) {
    NSString *ink = dark ? @"#ededed" : @"#171717";
    NSString *muted = dark ? @"#9a9a9a" : @"#737373";
    NSString *bg = dark ? @"#1c1c1c" : @"#ffffff";
    return [NSString stringWithFormat:
        @"<!doctype html><html><head><meta charset='utf-8'><style>"
        "html,body{height:100%%;margin:0;background:%@;color:%@;font:15px -apple-system,BlinkMacSystemFont,sans-serif;}"
        "main{height:100%%;display:flex;align-items:center;justify-content:center;}"
        "div{text-align:center} h1{font-size:22px;font-weight:560;letter-spacing:-0.03em;margin:0 0 8px}"
        "p{margin:0;color:%@;font-size:13px}"
        "</style></head><body><main><div><h1>Seek</h1><p>Search or enter an address</p></div></main></body></html>",
        bg, ink, muted];
}

@interface SeekPane : NSObject <WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate>
@property NSInteger index;
@property (strong) WKWebView *web;
@property (copy) NSString *storeId;
@property BOOL privateMode;
@property BOOL blankLoaded;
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
@property (strong) NSTextField *field;
@property (weak) SeekApp *app;
@property BOOL focused;
- (void)paint;
@end

@interface SeekTabRow : NSView
@property int64_t tabId;
@property (copy) NSString *titleText;
@property (copy) NSString *urlText;
@property BOOL selected;
@property BOOL hovering;
@property BOOL pinned;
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
@property (weak) SeekApp *app;
@property BOOL profile;
@end

@interface SeekApp : NSObject <NSWindowDelegate, NSTextFieldDelegate>
@property (strong) NSWindow *window;
@property (strong) NSVisualEffectView *root;
@property (strong) NSView *tint;
@property (strong) NSView *sidebar;
@property (strong) NSView *topbar;
@property (strong) NSView *stage;
@property (strong) NSView *card;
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
@property (strong) SeekIconButton *downBtn;
@property (strong) SeekIconButton *devBtn;
@property (strong) NSView *devBar;
@property (strong) NSView *peekHost;
@property (strong) WKWebView *peekWeb;
@property (strong) NSView *sheet;
@property (strong) NSMutableArray<SeekPane *> *panes;
@property (strong) NSMutableArray<NSDictionary *> *tabRows;
@property (strong) NSMutableArray<NSDictionary *> *spaceRows;
@property (strong) NSMutableArray<NSDictionary *> *profileRows;
@property (strong) NSMutableArray<NSDictionary *> *downloadRows;
@property (strong) NSMutableArray<SeekTabRow *> *rowViews;
@property (strong) NSMutableArray<SeekPinTile *> *pinViews;
@property (strong) NSMutableDictionary<NSString *, id> *favicons;
@property (strong) WKContentRuleList *ruleList;
@property (strong) NSMutableDictionary<NSString *, WKWebsiteDataStore *> *stores;
@property BOOL sidebarLayout;
@property BOOL sidebarFolded;
@property BOOL shieldOn;
@property BOOL developerOn;
@property int64_t selectedId;
@property NSInteger spaceIndex;
@property NSInteger colour;
@property (copy) NSString *gradStart;
@property (copy) NSString *gradEnd;
@property (copy) NSString *pendingCSS;
@property (copy) NSString *appearance;
- (void)layout;
- (void)rebuildChrome;
- (void)pickTab:(int64_t)tid;
- (void)closeTab:(int64_t)tid;
- (void)pickSpace:(NSInteger)index;
- (void)focusAddress;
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
    return self;
}
- (void)layout {
    [super layout];
    self.field.frame = NSMakeRect(10, 6, MAX(0, self.bounds.size.width - 20), 20);
    [self paint];
}
- (void)paint {
    BOOL dark = seek_dark(self);
    self.layer.backgroundColor = (dark ? [NSColor colorWithWhite:1 alpha:0.08] : [NSColor colorWithWhite:0 alpha:0.045]).CGColor;
    self.layer.borderColor = (self.focused ? [NSColor colorWithWhite:dark ? 1 : 0 alpha:0.22] : seek_hairline(self)).CGColor;
    self.field.textColor = seek_ink(self);
}
- (void)controlTextDidBeginEditing:(NSNotification *)obj { self.focused = YES; [self paint]; }
- (void)controlTextDidEndEditing:(NSNotification *)obj {
    self.focused = NO;
    [self paint];
    NSInteger move = [obj.userInfo[@"NSTextMovement"] integerValue];
    if (move == NSReturnTextMovement) set_event(SEEK_ADDRESS, 0, 0, self.field.stringValue, @"");
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (commandSelector == @selector(insertNewline:)) {
        set_event(SEEK_ADDRESS, 0, 0, self.field.stringValue, @"");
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
- (void)drawRect:(NSRect)dirtyRect {
    NSRect r = NSInsetRect(self.bounds, 0, 1);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
    if (self.selected) [seek_wash(self) setFill];
    else if (self.hovering) [seek_hover(self) setFill];
    else [[NSColor clearColor] setFill];
    [path fill];

    NSRect mark = NSMakeRect(8, (self.bounds.size.height - 16) / 2, 16, 16);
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
    if (self.profile) set_event(SEEK_PROFILE, self.index, 0, self.label ?: @"", @"");
    else [self.app pickSpace:self.index];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:8 yRadius:8];
    if (self.selected) [seek_wash(self) setFill];
    else if (self.hovering) [seek_hover(self) setFill];
    else [[NSColor clearColor] setFill];
    [path fill];
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11.5 weight:self.selected ? NSFontWeightMedium : NSFontWeightRegular],
        NSForegroundColorAttributeName: self.selected ? seek_ink(self) : seek_muted(self)
    };
    [self.label drawInRect:NSMakeRect(8, 5, self.bounds.size.width - 16, 16) withAttributes:attrs];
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
    _spaceRows = [NSMutableArray array];
    _profileRows = [NSMutableArray array];
    _downloadRows = [NSMutableArray array];
    _rowViews = [NSMutableArray array];
    _pinViews = [NSMutableArray array];
    _favicons = [NSMutableDictionary dictionary];
    _stores = [NSMutableDictionary dictionary];
    _sidebarLayout = YES;
    _shieldOn = YES;
    _pendingCSS = @"";
    _appearance = @"system";
    _gradStart = @"";
    _gradEnd = @"";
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
    NSUInteger h = ident.hash;
    return [NSString stringWithFormat:@"00000000-0000-4000-8000-%012lx", (unsigned long)(h & 0xffffffffffff)];
}

- (SeekIconButton *)icon:(NSString *)name tip:(NSString *)tip action:(SEL)action {
    SeekIconButton *b = [[SeekIconButton alloc] initWithFrame:NSMakeRect(0, 0, 26, 26)];
    b.image = symbol(name, 12);
    b.toolTip = tip;
    b.target = self;
    b.action = action;
    return b;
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
        p.web.wantsLayer = YES;
        if (@available(macOS 13.3, *)) p.web.inspectable = YES;
        [self.panes addObject:p];
        [self.card addSubview:p.web];
    }
    return self.panes[i];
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
    self.root.material = dark ? NSVisualEffectMaterialUnderWindowBackground : NSVisualEffectMaterialSidebar;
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
    CGFloat pinRoom = MAX(kPin, (self.sidebarLayout ? kSide : self.topbar.bounds.size.width) - 20);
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
    CGFloat rowW = MAX(80, self.tabScroll.bounds.size.width - 16);
    for (NSDictionary *t in tabs) {
        SeekTabRow *row = [[SeekTabRow alloc] initWithFrame:NSMakeRect(8, y, rowW, kRow)];
        row.tabId = [t[@"id"] longLongValue];
        row.titleText = t[@"title"] ?: t[@"url"] ?: @"Tab";
        row.urlText = t[@"url"] ?: @"";
        row.selected = [t[@"selected"] boolValue] || row.tabId == self.selectedId;
        row.app = self;
        row.favicon = [self faviconFor:row.urlText];
        [self.tabDoc addSubview:row];
        [self.rowViews addObject:row];
        y += kRow + 2;
    }
    self.tabDoc.frame = NSMakeRect(0, 0, self.tabScroll.bounds.size.width, MAX(y, self.tabScroll.bounds.size.height));

    CGFloat sx = 0;
    NSInteger i = 0;
    for (NSDictionary *s in self.spaceRows) {
        NSString *name = s[@"name"] ?: @"Space";
        CGFloat w = MIN(92, 16 + name.length * 7);
        SeekChip *chip = [[SeekChip alloc] initWithFrame:NSMakeRect(sx, 0, w, 24)];
        chip.label = name;
        chip.index = i;
        chip.selected = i == self.spaceIndex;
        chip.app = self;
        [self.spaceHost addSubview:chip];
        sx += w + 4;
        i++;
    }
    if (self.profileRows.count > 1) {
        NSDictionary *p = self.profileRows.firstObject;
        SeekChip *chip = [[SeekChip alloc] initWithFrame:NSMakeRect(sx + 4, 0, 72, 24)];
        chip.label = p[@"name"] ?: @"Profile";
        chip.profile = YES;
        chip.app = self;
        [self.spaceHost addSubview:chip];
    }
    [self layout];
}

- (void)layout {
    if (!self.root) return;
    [self placeLights];
    NSRect b = self.root.bounds;
    BOOL folded = self.sidebarFolded;
    BOOL side = self.sidebarLayout && !folded;
    CGFloat sideW = side ? kSide : 0;
    CGFloat topH = 0;

    self.tint.frame = b;
    self.sidebar.hidden = !side;
    self.sidebar.frame = NSMakeRect(0, 0, sideW, b.size.height);
    if (self.sidebarLayout && folded) {
        self.topbar.hidden = NO;
        self.topbar.frame = NSMakeRect(0, b.size.height - kStrip, b.size.width, kStrip);
        topH = kStrip;
    } else if (!self.sidebarLayout) {
        self.topbar.hidden = NO;
        self.topbar.frame = NSMakeRect(0, b.size.height - 88, b.size.width, 88);
        topH = 88;
    } else {
        self.topbar.hidden = YES;
        topH = 0;
    }

    CGFloat stageX = sideW;
    self.stage.frame = NSMakeRect(stageX, 0, b.size.width - stageX, b.size.height - topH);
    self.card.frame = NSInsetRect(self.stage.bounds, kGap, kGap);

    if (side) {
        CGFloat y = b.size.height - kStrip;
        CGFloat navX = 96;
        NSButton *zoom = [self.window standardWindowButton:NSWindowZoomButton];
        if (zoom) {
            NSRect z = [zoom convertRect:zoom.bounds toView:self.sidebar];
            navX = MAX(96, NSMaxX(z) + 14);
        }
        self.backBtn.frame = NSMakeRect(navX, y + 13, 26, 26);
        self.fwdBtn.frame = NSMakeRect(navX + 28, y + 13, 26, 26);
        self.reloadBtn.frame = NSMakeRect(navX + 56, y + 13, 26, 26);
        self.foldBtn.frame = NSMakeRect(kSide - 36, y + 13, 26, 26);
        self.addressPill.frame = NSMakeRect(10, y - 8 - kField, kSide - 20, kField);
        CGFloat pinTop = self.addressPill.frame.origin.y - 10;
        CGFloat pinH = self.pinViews.count ? self.pinHost.frame.size.height : 0;
        self.pinHost.frame = NSMakeRect(10, pinTop - pinH, kSide - 20, pinH);
        self.spaceHost.frame = NSMakeRect(10, 12, kSide - 20, 24);
        self.plusBtn.frame = NSMakeRect(10, 44, 26, 26);
        self.splitBtn.frame = NSMakeRect(40, 44, 26, 26);
        self.downBtn.frame = NSMakeRect(70, 44, 26, 26);
        self.devBtn.frame = NSMakeRect(100, 44, 26, 26);
        CGFloat listTop = self.pinHost.frame.origin.y - 8;
        CGFloat listBot = 80;
        self.tabScroll.frame = NSMakeRect(0, listBot, kSide, MAX(40, listTop - listBot));
        if (self.addressPill.superview != self.sidebar) {
            [self.addressPill removeFromSuperview];
            [self.sidebar addSubview:self.addressPill];
        }
        for (NSView *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.downBtn, self.devBtn]) {
            if (btn.superview != self.sidebar) { [btn removeFromSuperview]; [self.sidebar addSubview:btn]; }
        }
        if (self.tabScroll.superview != self.sidebar) { [self.tabScroll removeFromSuperview]; [self.sidebar addSubview:self.tabScroll]; }
        if (self.pinHost.superview != self.sidebar) { [self.pinHost removeFromSuperview]; [self.sidebar addSubview:self.pinHost]; }
        if (self.spaceHost.superview != self.sidebar) { [self.spaceHost removeFromSuperview]; [self.sidebar addSubview:self.spaceHost]; }
    } else {
        CGFloat y = self.topbar.bounds.size.height;
        CGFloat navX = 96;
        NSButton *zoom = [self.window standardWindowButton:NSWindowZoomButton];
        if (zoom) {
            NSRect z = [zoom convertRect:zoom.bounds toView:self.topbar];
            navX = MAX(96, NSMaxX(z) + 14);
        }
        self.backBtn.frame = NSMakeRect(navX, y - 39, 26, 26);
        self.fwdBtn.frame = NSMakeRect(navX + 28, y - 39, 26, 26);
        self.reloadBtn.frame = NSMakeRect(navX + 56, y - 39, 26, 26);
        self.foldBtn.frame = NSMakeRect(self.topbar.bounds.size.width - 36, y - 39, 26, 26);
        self.plusBtn.frame = NSMakeRect(self.topbar.bounds.size.width - 68, y - 39, 26, 26);
        self.splitBtn.frame = NSMakeRect(self.topbar.bounds.size.width - 100, y - 39, 26, 26);
        self.downBtn.frame = NSMakeRect(self.topbar.bounds.size.width - 132, y - 39, 26, 26);
        self.devBtn.frame = NSMakeRect(self.topbar.bounds.size.width - 164, y - 39, 26, 26);
        if (!self.sidebarLayout) {
            self.addressPill.frame = NSMakeRect(86, 10, MIN(560, self.topbar.bounds.size.width - 180), kField);
            self.tabScroll.frame = NSMakeRect(176, 46, MAX(80, self.topbar.bounds.size.width - 280), 36);
        } else {
            self.addressPill.frame = NSMakeRect(176, 10, MIN(560, self.topbar.bounds.size.width - 200), kField);
        }
        if (self.addressPill.superview != self.topbar) {
            [self.addressPill removeFromSuperview];
            [self.topbar addSubview:self.addressPill];
        }
        for (NSView *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.downBtn, self.devBtn]) {
            if (btn.superview != self.topbar) { [btn removeFromSuperview]; [self.topbar addSubview:btn]; }
        }
        if (!self.sidebarLayout) {
            if (self.tabScroll.superview != self.topbar) { [self.tabScroll removeFromSuperview]; [self.topbar addSubview:self.tabScroll]; }
        }
    }

    NSInteger n = MAX(1, (NSInteger)self.panes.count);
    NSRect sb = self.card.bounds;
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

    NSRect peek = NSInsetRect(self.card.frame, 28, 28);
    peek.origin.x += self.stage.frame.origin.x;
    peek.origin.y += self.stage.frame.origin.y;
    self.peekHost.frame = peek;
    self.peekWeb.frame = self.peekHost.bounds;
    self.devBar.frame = NSMakeRect(NSMaxX(self.stage.frame) - 220, 20, 200, 36);
    self.devBar.hidden = !self.developerOn;
    self.sheet.frame = NSMakeRect(NSMaxX(self.stage.frame) - 280, 64, 260, 180);
    [self placeLights];
    [self paintTint];
    for (SeekIconButton *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.downBtn, self.devBtn]) {
        [btn refresh];
    }
}

- (void)build {
    NSRect vis = NSScreen.mainScreen.visibleFrame;
    CGFloat ww = MIN(1180, MAX(860, vis.size.width - 48));
    CGFloat wh = MIN(760, MAX(560, vis.size.height - 36));
    NSRect frame = NSMakeRect(vis.origin.x + 24, vis.origin.y + 18, ww, wh);
    self.window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView)
        backing:NSBackingStoreBuffered defer:NO];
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
    [self.stage addSubview:self.card];
    [self.root addSubview:self.sidebar];
    [self.root addSubview:self.topbar];
    [self.root addSubview:self.stage];

    self.backBtn = [self icon:@"chevron.left" tip:@"Back" action:@selector(goBack:)];
    self.fwdBtn = [self icon:@"chevron.right" tip:@"Forward" action:@selector(goForward:)];
    self.reloadBtn = [self icon:@"arrow.clockwise" tip:@"Reload" action:@selector(goReload:)];
    self.foldBtn = [self icon:@"sidebar.left" tip:@"Hide Sidebar" action:@selector(toggleFold:)];
    self.plusBtn = [self icon:@"plus" tip:@"New Tab" action:@selector(menuNew:)];
    self.splitBtn = [self icon:@"rectangle.split.2x1" tip:@"Split View" action:@selector(menuSplit:)];
    self.downBtn = [self icon:@"arrow.down.circle" tip:@"Downloads" action:@selector(showDownloads:)];
    self.devBtn = [self icon:@"wrench.and.screwdriver" tip:@"Developer" action:@selector(toggleDev:)];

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

    for (NSView *btn in @[self.backBtn, self.fwdBtn, self.reloadBtn, self.foldBtn, self.plusBtn, self.splitBtn, self.downBtn, self.devBtn]) {
        [self.sidebar addSubview:btn];
    }

    self.peekHost = [[NSView alloc] initWithFrame:NSZeroRect];
    self.peekHost.hidden = YES;
    self.peekHost.wantsLayer = YES;
    self.peekHost.layer.cornerRadius = 12;
    self.peekHost.layer.cornerCurve = kCACornerCurveContinuous;
    self.peekHost.layer.masksToBounds = YES;
    self.peekHost.layer.borderWidth = 1;
    WKWebViewConfiguration *pcfg = [WKWebViewConfiguration new];
    self.peekWeb = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:pcfg];
    [self.peekHost addSubview:self.peekWeb];
    [self.root addSubview:self.peekHost];

    self.devBar = [[NSView alloc] initWithFrame:NSZeroRect];
    self.devBar.hidden = YES;
    self.devBar.wantsLayer = YES;
    self.devBar.layer.cornerRadius = 10;
    self.devBar.layer.cornerCurve = kCACornerCurveContinuous;
    SeekIconButton *insp = [self icon:@"hammer" tip:@"Inspector" action:@selector(openInspector:)];
    SeekIconButton *hard = [self icon:@"arrow.counterclockwise" tip:@"Reload from Origin" action:@selector(reloadOrigin:)];
    insp.frame = NSMakeRect(8, 5, 26, 26);
    hard.frame = NSMakeRect(40, 5, 26, 26);
    NSTextField *devLabel = [NSTextField labelWithString:@"Developer"];
    devLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    devLabel.frame = NSMakeRect(74, 8, 110, 18);
    [self.devBar addSubview:insp];
    [self.devBar addSubview:hard];
    [self.devBar addSubview:devLabel];
    [self.root addSubview:self.devBar];

    self.sheet = [[NSView alloc] initWithFrame:NSZeroRect];
    self.sheet.hidden = YES;
    self.sheet.wantsLayer = YES;
    self.sheet.layer.cornerRadius = 12;
    self.sheet.layer.cornerCurve = kCACornerCurveContinuous;
    [self.root addSubview:self.sheet];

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
    [view addItemWithTitle:@"Hide Sidebar" action:@selector(toggleFold:) keyEquivalent:@"s"];
    [view addItemWithTitle:@"Split View" action:@selector(menuSplit:) keyEquivalent:@"n"];
    [[view itemAtIndex:2] setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagOption];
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

- (void)windowDidResize:(NSNotification *)notification { [self layout]; }
- (void)windowDidBecomeKey:(NSNotification *)notification { [self placeLights]; }
- (void)windowDidResignKey:(NSNotification *)notification { [self placeLights]; }
- (BOOL)windowShouldClose:(NSWindow *)sender { set_event(SEEK_QUIT, 0, 0, @"", @""); g_quit = 1; return YES; }

- (void)pickTab:(int64_t)tid { set_event(SEEK_TAB, tid, 0, @"", @""); }
- (void)closeTab:(int64_t)tid { set_event(SEEK_CLOSE, tid, 0, @"", @""); }
- (void)pickSpace:(NSInteger)index {
    NSString *name = (index >= 0 && index < (NSInteger)self.spaceRows.count) ? self.spaceRows[index][@"name"] : @"";
    set_event(SEEK_SPACE, index, 0, name, @"");
}
- (void)focusAddress {
    [self.window makeFirstResponder:self.addressPill.field];
    [self.addressPill.field selectText:nil];
}
- (void)goBack:(id)sender { set_event(SEEK_BACK, 0, 0, @"", @""); }
- (void)goForward:(id)sender { set_event(SEEK_FORWARD, 0, 0, @"", @""); }
- (void)goReload:(id)sender { set_event(SEEK_RELOAD, 0, 0, @"", @""); }
- (void)toggleFold:(id)sender { set_event(SEEK_SHORTCUT, 0, 0, @"s", @""); }
- (void)toggleDev:(id)sender { set_event(SEEK_DEV, 0, 1, @"inspector", @""); }
- (void)showDownloads:(id)sender {
    self.sheet.hidden = !self.sheet.hidden;
    for (NSView *v in self.sheet.subviews.copy) [v removeFromSuperview];
    self.sheet.layer.backgroundColor = seek_ground(self.sheet).CGColor;
    self.sheet.layer.borderWidth = 1;
    self.sheet.layer.borderColor = seek_hairline(self.sheet).CGColor;
    NSTextField *head = [NSTextField labelWithString:@"Downloads"];
    head.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    head.textColor = seek_ink(self.sheet);
    head.frame = NSMakeRect(14, 148, 200, 18);
    [self.sheet addSubview:head];
    if (self.downloadRows.count == 0) {
        NSTextField *empty = [NSTextField labelWithString:@"No downloads yet"];
        empty.font = [NSFont systemFontOfSize:12];
        empty.textColor = seek_muted(self.sheet);
        empty.frame = NSMakeRect(14, 118, 220, 18);
        [self.sheet addSubview:empty];
    } else {
        CGFloat y = 118;
        for (NSDictionary *d in self.downloadRows) {
            NSTextField *row = [NSTextField labelWithString:d[@"filename"] ?: @"download"];
            row.font = [NSFont systemFontOfSize:12];
            row.textColor = seek_ink(self.sheet);
            row.frame = NSMakeRect(14, y, 230, 18);
            [self.sheet addSubview:row];
            y -= 22;
        }
    }
}
- (void)menuNew:(id)sender { set_event(SEEK_NEW, 0, 0, @"about:blank", @""); }
- (void)menuClose:(id)sender { set_event(SEEK_CLOSE, 0, 0, @"", @""); }
- (void)menuReopen:(id)sender { set_event(SEEK_REOPEN, 0, 0, @"", @""); }
- (void)menuLayout:(id)sender { set_event(SEEK_LAYOUT, 0, 0, @"", @""); }
- (void)menuSplit:(id)sender { set_event(SEEK_SPLIT, 0, 0, @"", @""); }
- (void)menuHistory:(id)sender { set_event(SEEK_SHORTCUT, 0, 0, @"history", @""); }
- (void)menuBookmark:(id)sender { set_event(SEEK_BOOKMARK, 0, 0, @"", @""); }
- (void)openInspector:(id)sender { set_event(SEEK_DEV, 0, 1, @"inspector", @""); }
- (void)reloadOrigin:(id)sender { set_event(SEEK_RELOAD, 0, 1, @"", @""); }

- (void)loadPane:(SeekPane *)p url:(NSString *)url {
    if (!url.length || [url isEqualToString:@"about:blank"]) {
        if (!p.blankLoaded) {
            p.blankLoaded = YES;
            [p.web loadHTMLString:blank_page(seek_dark(self.root)) baseURL:[NSURL URLWithString:@"about:blank"]];
        }
        return;
    }
    p.blankLoaded = NO;
    if (![p.web.URL.absoluteString isEqualToString:url]) {
        NSURL *u = [NSURL URLWithString:url];
        if (u) [p.web loadRequest:[NSURLRequest requestWithURL:u]];
        else [p.web loadHTMLString:blank_page(seek_dark(self.root)) baseURL:nil];
    }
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
    [self applyAppearance];
    NSString *addr = obj[@"address"] ?: @"";
    if (![self.addressPill.field currentEditor]) {
        self.addressPill.field.stringValue = [addr isEqualToString:@"about:blank"] ? @"" : addr;
    }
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
    NSArray *panes = obj[@"panes"] ?: @[];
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
        [self.peekWeb loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:peek]]];
    } else {
        self.peekHost.hidden = YES;
    }
    self.developerOn = [obj[@"developer"] boolValue];
    self.devBar.layer.backgroundColor = seek_ground(self.devBar).CGColor;
    self.pendingCSS = obj[@"css"] ?: @"";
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
                NSEventModifierFlags f = ev.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
                NSString *chars = ev.charactersIgnoringModifiers.lowercaseString ?: @"";
                if ((f & NSEventModifierFlagCommand) && chars.length) {
                    if ([chars isEqualToString:@"l"] && !(f & NSEventModifierFlagShift) && !(f & NSEventModifierFlagOption)) {
                        [g_app focusAddress];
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
    [g_app loadPane:p url:[NSString stringWithUTF8String:url]];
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
