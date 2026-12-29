// Native adapter for LNReader's Blood-driven product lists and tabs.
// Host callback shapes and touch routing follow the MIT-licensed Blood v0.0.26
// pkg/ui/ios/BloodViewController.m. See upstream https://github.com/anomalyco/blood/blob/v0.0.26/LICENSE.
#import "BloodProductSurface.h"
#import "BloodApp.h"
#import "ui_abi.h"
#import <QuartzCore/CAMetalLayer.h>

enum { Tick = 1, Resize, Move, Down, Up, Scroll };
enum { WantsFrame = 1, Dragging = 16 };

@interface LNRBloodProductSurface ()
@property(nonatomic) uint64_t handle;
@property(nonatomic) UiMetal *renderer;
@property(nonatomic) BOOL inFlight, retry, dragging, controlDrag, closed;
@property(nonatomic) CGSize size;
@property(nonatomic) CGFloat scale;
@property(nonatomic, strong) NSMutableArray<NSDictionary<NSString *, id> *> *pendingData;
@property(nonatomic, strong) CADisplayLink *link;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *textures;
@property(nonatomic, strong) NSDictionary<NSNumber *, UIAccessibilityElement *> *elements;
@property(nonatomic) uint32_t imageSerial;
@property(nonatomic, weak) UITouch *finger;
@property(nonatomic) CGPoint origin, previous;
@property(nonatomic, strong) UILongPressGestureRecognizer *rowHold;
- (void)point:(uint32_t)kind at:(CGPoint)p;
- (BOOL)send:(uint32_t)kind mods:(uint32_t)mods a:(int32_t)a b:(int32_t)b;
@end

@interface LNRBloodElement : UIAccessibilityElement
@property(nonatomic) uint64_t node;
@property(nonatomic) BOOL adjustable;
@end

@implementation LNRBloodElement
- (BOOL)accessibilityActivate {
    if (!(self.accessibilityTraits & (UIAccessibilityTraitButton | UIAccessibilityTraitAdjustable)) ||
        (self.accessibilityTraits & UIAccessibilityTraitNotEnabled)) return NO;
    LNRBloodProductSurface *surface = self.accessibilityContainer;
    if (surface.elements[@(_node)] != self) return NO;
    return [surface send:UI_EV_A11Y_ACTION mods:UI_A11Y_ACT_PRESS a:(int32_t)_node b:(int32_t)(_node >> 32)];
}
- (void)adjust:(int32_t)key {
    if (!_adjustable || (self.accessibilityTraits & UIAccessibilityTraitNotEnabled)) return;
    LNRBloodProductSurface *s = self.accessibilityContainer;
    if (s.elements[@(_node)] != self) return;
    if ([s send:UI_EV_A11Y_ACTION mods:UI_A11Y_ACT_FOCUS a:(int32_t)_node b:(int32_t)(_node >> 32)]) {
        [s send:UI_EV_KEY mods:0 a:key b:0];
    }
}
- (void)accessibilityIncrement { [self adjust:UI_KEY_RIGHT]; }
- (void)accessibilityDecrement { [self adjust:UI_KEY_LEFT]; }
@end

// Only synchronous native callbacks can borrow a live surface. Handles are opaque
// Blood-owned integers, not cast native pointers.
static NSMapTable<NSNumber *, LNRBloodProductSurface *> *activeSurfaces(void) {
    static NSMapTable<NSNumber *, LNRBloodProductSurface *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ table = [NSMapTable strongToWeakObjectsMapTable]; });
    return table;
}
static LNRBloodProductSurface *surface(uint64_t h) {
    if (!h || !NSThread.isMainThread) return nil;
    LNRBloodProductSurface *s = [activeSurfaces() objectForKey:@(h)];
    return s && s.inFlight && s.handle == h ? s : nil;
}

float blood_ui_measure_text(uint64_t h, const uint8_t *p, uint64_t n, float pt, uint64_t weight,
                            const uint8_t *family, uint64_t len) {
    UiMetal *renderer = surface(h).renderer;
    return renderer ? ui_metal_measure_text(renderer, p, n, pt, (uint32_t)weight, family, len) : 0;
}
uint64_t blood_ui_font_metrics(uint64_t h, float size_pt, uint64_t face, float *out, uint64_t cap) {
    UiMetal *renderer = surface(h).renderer;
    if (!renderer || !out || cap < 4 || face > UINT32_MAX) return 0;
    float m[4] = {0};
    if (!ui_metal_font_metrics(renderer, size_pt, (uint32_t)face, m)) return 0;
    memcpy(out, m, sizeof m);
    return 4;
}
uint64_t blood_ui_toggle_fullscreen(uint64_t h) { (void)h; return 0; }
uint64_t blood_ui_present_frame(uint64_t h, const QuadInst *q, uint64_t nq, const TriInst *tri, uint64_t nt,
    const IconRun *icons, uint64_t ni, const TextRun *runs, uint64_t nr, const uint8_t *bytes, uint64_t nb,
    const StrokeInst *lines, uint64_t nl, const ImageInst *images, uint64_t nm, const ClipRect *clips, uint64_t nc,
    uint64_t flags, uint64_t sidebar) {
    LNRBloodProductSurface *s = surface(h);
    const uint64_t known = 1uLL | 6uLL | UI_PRESENT_OFFSCREEN | UI_PRESENT_SYNC_TX;
    if (!s.renderer || (flags & ~known) || sidebar || (nq | nt | ni | nr | nl | nm | nc) > UINT32_MAX) return 0;
    uint64_t dropped = ui_metal_dropped_frames(s.renderer);
    uint64_t us = ui_metal_render_frame(s.renderer, q, (uint32_t)nq, tri, (uint32_t)nt, icons, (uint32_t)ni,
        runs, (uint32_t)nr, bytes, nb, lines, (uint32_t)nl, images, (uint32_t)nm, clips, (uint32_t)nc, 0,
        ((flags & UI_PRESENT_SYNC_TX) ? UI_METAL_FRAME_SYNC : 0) |
        ((flags & UI_PRESENT_OFFSCREEN) ? UI_METAL_FRAME_OFFSCREEN : 0));
    s.retry = ui_metal_dropped_frames(s.renderer) != dropped;
    return us;
}

static NSString *label(const uint8_t *p, uint64_t n, uint32_t start, uint32_t size) {
    if (!size || !p || start > n || size > n - start) return nil;
    return [[NSString alloc] initWithBytes:p + start length:size encoding:NSUTF8StringEncoding];
}
uint64_t blood_ui_a11y_update(uint64_t h, const UiA11yNode *nodes, uint64_t count,
    const uint64_t *removed, uint64_t removedCount, const uint8_t *p, uint64_t n,
    uint64_t focus, uint64_t focusChanged) {
    (void)removed; (void)removedCount; (void)focus; (void)focusChanged;
    LNRBloodProductSurface *s = surface(h);
    if (!s || count > UINT32_MAX || (count && !nodes) || (n && !p)) return 0;
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    NSMutableDictionary *next = [NSMutableDictionary dictionaryWithCapacity:(NSUInteger)count];
    for (uint64_t i = 0; i < count; i++) {
        const UiA11yNode *node = &nodes[i];
        NSNumber *key = @(node->id);
        LNRBloodElement *e = (LNRBloodElement *)s.elements[key] ?: [[LNRBloodElement alloc] initWithAccessibilityContainer:s];
        e.node = node->id;
        NSString *speech = label(p, n, node->label_at, node->label_len);
        NSString *rangePrefix = @"Adjustable control: ";
        e.adjustable = [speech hasPrefix:rangePrefix];
        e.accessibilityLabel = e.adjustable ? [speech substringFromIndex:rangePrefix.length] : speech;
        e.accessibilityValue = label(p, n, node->value_at, node->value_len);
        e.accessibilityFrameInContainerSpace = CGRectMake(node->x, node->y, node->w, node->h);
        UIAccessibilityTraits traits = UIAccessibilityTraitStaticText;
        switch (node->role) {
            case UI_A11Y_ROLE_BUTTON:
            case UI_A11Y_ROLE_RADIO_BUTTON:
            case UI_A11Y_ROLE_SWITCH:
            case UI_A11Y_ROLE_TEXT_FIELD:
                traits = UIAccessibilityTraitButton; break;
            case UI_A11Y_ROLE_HEADING: traits = UIAccessibilityTraitHeader; break;
            case UI_A11Y_ROLE_IMAGE: traits = UIAccessibilityTraitImage; break;
            default: break;
        }
        if (node->role == UI_A11Y_ROLE_SWITCH) e.accessibilityValue = (node->flags & UI_A11Y_FLAG_CHECKED) ? @"On" : @"Off";
        if (e.adjustable) traits = UIAccessibilityTraitAdjustable;
        if (node->flags & UI_A11Y_FLAG_DISABLED) traits |= UIAccessibilityTraitNotEnabled;
        if (node->flags & UI_A11Y_FLAG_SELECTED) traits |= UIAccessibilityTraitSelected;
        e.accessibilityTraits = traits;
        next[key] = e;
        [ordered addObject:e];
    }
    s.elements = next;
    s.accessibilityElements = ordered;
    return 1;
}
uint64_t blood_ui_a11y_announce(uint64_t h, const uint8_t *p, uint64_t n, uint64_t polite) {
    LNRBloodProductSurface *s = surface(h);
    if (!s || n > UINT32_MAX) return 0;
    NSString *msg = label(p, n, 0, (uint32_t)n);
    if (!msg.length) return 0;
    NSAttributedString *attr = [[NSAttributedString alloc] initWithString:msg
        attributes:@{UIAccessibilitySpeechAttributeQueueAnnouncement: @(polite != 0)}];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, attr);
    return 1;
}
// Text editing and system keyboards stay in the host's existing native toolbar/forms.
uint64_t blood_ui_set_ime_cursor(uint64_t h, const UiImeCursor *cursor, uint64_t count) {
    (void)cursor; (void)count; return surface(h) ? 1 : 0;
}

static int32_t fixed(CGFloat x) { return (int32_t)lrint(x * 16); }
static BOOL runtimeReady(void) {
    static BOOL ready;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ ready = lnr_product_ui_thread_enter() == 0 && lnr_product_ui_abi() == 1; });
    return ready;
}
static BOOL trapped(void) {
    if (lnr_product_ui_last_trap_code() == 0) return NO;
    NSLog(@"Blood product UI: %s", lnr_product_ui_last_trap_msg());
    return YES;
}

@implementation LNRBloodProductSurface
+ (Class)layerClass { return CAMetalLayer.class; }
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.isAccessibilityElement = NO;
    self.clipsToBounds = YES;
    _textures = [NSMutableDictionary dictionary];
    _pendingData = [NSMutableArray array];
    _rowHold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(heldRow:)];
    _rowHold.minimumPressDuration = 0.45;
    _rowHold.allowableMovement = 7;
    _rowHold.cancelsTouchesInView = NO;
    _rowHold.enabled = NO;
    [self addGestureRecognizer:_rowHold];
    return self;
}
- (BOOL)holdForOptions { return _rowHold.enabled; }
- (void)setHoldForOptions:(BOOL)enabled {
    if (_rowHold.enabled != enabled) _rowHold.enabled = enabled;
}
// Reuse the actual pressed Blood node, not coordinates mapped back to an
// estimated Swift row. Consuming this touch prevents the release from opening
// the title as the options/migration sheet appears. Scrolls never select.
- (void)heldRow:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || !_finger || _dragging || _controlDrag) return;
    CGPoint point = [_finger locationInView:self];
    _finger = nil;
    [self point:UI_EV_BLUR at:point];
    // UI_EV_DOWN with a secondary button invokes the toolkit's confirmed
    // on_right_click route. It cannot dispatch the primary navigation action.
    const uint32_t right = UI_BUTTON_RIGHT << UI_BUTTON_SHIFT;
    [self send:Down mods:right a:(int32_t)lrint(point.x * 16) b:(int32_t)lrint(point.y * 16)];
    [self send:Up mods:right a:(int32_t)lrint(point.x * 16) b:(int32_t)lrint(point.y * 16)];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        [_link invalidate]; _link = nil;
        _finger = nil; _dragging = NO; _controlDrag = NO;
    } else if (!_closed) {
        if (!_link) {
            _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
            _link.paused = YES;
            [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
        _size = CGSizeZero;
        [self setNeedsLayout];
    }
}
- (void)fail {
    void (^handler)(void) = _failureHandler;
    [self shutdown];
    if (handler) dispatch_async(dispatch_get_main_queue(), handler);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = CGSizeMake(floor(self.bounds.size.width), floor(self.bounds.size.height));
    CGFloat scale = self.window.screen.scale;
    if (_closed || !self.window || size.width < 1 || size.height < 1 || scale <= 0) return;
    if (_handle && _renderer && CGSizeEqualToSize(size, _size) && scale == _scale) {
        if (_retry) [self tick:nil];
        return;
    }
    if (!_handle) {
        if (!runtimeReady()) { [self fail]; return; }
        _handle = lnr_product_open();
        if (trapped() || !_handle) { _handle = 0; [self fail]; return; }
        for (NSDictionary *pending in _pendingData) {
            NSData *topic = pending[@"topic"], *data = pending[@"data"];
            BOOL ok = lnr_product_data(_handle, topic.bytes, topic.length, data.bytes, data.length);
            if (trapped() || !ok) { [self fail]; return; }
        }
        [_pendingData removeAllObjects];
    }
    if (!_renderer) _renderer = ui_metal_create((__bridge void *)self.layer, size.width, size.height, scale, false);
    else ui_metal_resize(_renderer, size.width, size.height, scale);
    if (!_renderer) { [self fail]; return; }
    _size = size; _scale = scale;
    [self send:Resize mods:0 a:fixed(size.width) b:fixed(size.height)];
}
- (void)tick:(CADisplayLink *)link {
    (void)link;
    [self send:_retry ? Resize : Tick mods:0 a:fixed(_size.width) b:fixed(_size.height)];
}
- (BOOL)send:(uint32_t)kind mods:(uint32_t)mods a:(int32_t)a b:(int32_t)b {
    if (_closed || !_renderer || !_handle || !self.window || _inFlight || !NSThread.isMainThread) return NO;
    _inFlight = YES;
    uint64_t h = _handle;
    [activeSurfaces() setObject:self forKey:@(h)];
    uint32_t requests = lnr_product_event(h, kind, mods, a, b, (uint64_t)(CACurrentMediaTime() * 1e9), UIAccessibilityIsReduceMotionEnabled());
    BOOL failed = trapped();
    [activeSurfaces() removeObjectForKey:@(h)];
    _inFlight = NO;
    _link.paused = failed || (!_retry && !(requests & WantsFrame));
    if (failed) { [self fail]; return NO; }
    if (kind == Down && _finger) _controlDrag = (requests & Dragging) != 0;
    lnreader_productui_Action action;
    // Blood has bounded visible-row demand plus user actions. Deliver outside the
    // borrowed frame, on the next main-loop turn, so Swift can navigate safely.
    for (;;) {
        BOOL got = lnr_product_action(h, &action);
        if (trapped()) { [self fail]; return NO; }
        if (!got) break;
        uint32_t type = action.kind;
        uint64_t rowID = action.id;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LNRBloodProductSurface *s = weakSelf;
            if (s && !s.closed && s.handle == h && s.actionHandler) s.actionHandler(type, rowID);
        });
    }
	// Strings are copied out of Blood before any UIKit/Swift callback. Delivery
    // is deferred exactly like artwork requests; no runtime reentrancy.
    for (;;) {
        uint64_t needed = lnr_product_command(h, NULL, 0);
        if (trapped()) { [self fail]; return NO; }
        if (!needed) break;
        if (needed > 16 * 1024 * 1024) { [self fail]; return NO; }
        NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)needed];
        if (lnr_product_command(h, data.mutableBytes, needed) != needed || trapped()) {
            [self fail]; return NO;
        }
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LNRBloodProductSurface *s = weakSelf;
            if (s && !s.closed && s.handle == h && s.commandHandler) s.commandHandler(data);
        });
    }
    return YES;
}
- (BOOL)applyTopic:(NSString *)topic data:(NSData *)data {
    if (_closed || !topic.length || data.length > 16 * 1024 * 1024) return NO;
    NSData *key = [topic dataUsingEncoding:NSUTF8StringEncoding];
    if (_handle) {
        BOOL ok = lnr_product_data(_handle, key.bytes, key.length, data.bytes, data.length);
        if (trapped() || !ok) return NO;
    } else {
        [_pendingData addObject:@{@"topic":key, @"data":[data copy]}];
    }
    if (_renderer) _link.paused = NO;
    return YES;
}
- (BOOL)applyArtwork:(UIImage *)image rowID:(uint64_t)rowID {
    if (_closed || !_renderer || !_handle) return NO;
    NSNumber *key = @(rowID);
    NSNumber *old = _textures[key];
    if (!image) {
        BOOL ok = lnr_product_artwork(_handle, rowID, 0, 0, 0);
        if (trapped() || !ok) return NO;
        if (old) { ui_metal_release_image(_renderer, old.unsignedIntValue); [_textures removeObjectForKey:key]; }
        _link.paused = NO;
        return YES;
    }
    if (_imageSerial == UINT32_MAX || image.size.width <= 0 || image.size.height <= 0) return NO;
    CGFloat fit = MIN(1.0, 512.0 / MAX(image.size.width, image.size.height));
    size_t w = MAX(1, (size_t)ceil(image.size.width * fit));
    size_t h = MAX(1, (size_t)ceil(image.size.height * fit));
    NSMutableData *pixels = [NSMutableData dataWithLength:w * h * 4];
    CGColorSpaceRef color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(pixels.mutableBytes, w, h, 8, w * 4, color,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(color);
    if (!ctx) return NO;
    UIGraphicsPushContext(ctx);
    CGContextTranslateCTM(ctx, 0, h); CGContextScaleCTM(ctx, 1, -1);
    [image drawInRect:CGRectMake(0, 0, w, h)];
    UIGraphicsPopContext();
    CGContextRelease(ctx);
    uint32_t texture = ++_imageSerial;
    if (!ui_metal_upload_image(_renderer, texture, pixels.bytes, pixels.length, (uint32_t)w, (uint32_t)h)) return NO;
    BOOL ok = lnr_product_artwork(_handle, rowID, texture, (uint32_t)w, (uint32_t)h);
    if (trapped() || !ok) { ui_metal_release_image(_renderer, texture); return NO; }
    if (old) ui_metal_release_image(_renderer, old.unsignedIntValue);
    _textures[key] = @(texture);
    _link.paused = NO;
    return YES;
}
- (void)point:(uint32_t)kind at:(CGPoint)p { [self send:kind mods:0 a:fixed(p.x) b:fixed(p.y)]; }
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event; if (_finger) return;
    _finger = touches.anyObject; _origin = _previous = [_finger locationInView:self];
    _dragging = _controlDrag = NO;
    [self point:Down at:_origin];
}
- (void)track:(UITouch *)touch {
    CGPoint p = [touch locationInView:self];
    if (_controlDrag) { _previous = p; [self point:Move at:p]; return; }
    if (!_dragging && hypot(p.x - _origin.x, p.y - _origin.y) > 7) {
        _dragging = YES; [self point:UI_EV_BLUR at:_origin];
    }
    if (_dragging) {
        [self send:Scroll mods:0 a:0 b:fixed(p.y - _previous.y)];
        _previous = p;
    }
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event; if (_finger && [touches containsObject:_finger]) [self track:_finger];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event; UITouch *touch = _finger;
    if (!touch || ![touches containsObject:touch]) return;
    [self track:touch]; BOOL wasDragging = _dragging;
    _finger = nil; _dragging = _controlDrag = NO;
    if (!wasDragging) [self point:Up at:[touch locationInView:self]];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event; if (!_finger || (touches && ![touches containsObject:_finger])) return;
    _finger = nil; _dragging = _controlDrag = NO; [self point:UI_EV_BLUR at:_origin];
}
- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction {
    if (direction != UIAccessibilityScrollDirectionDown && direction != UIAccessibilityScrollDirectionUp) return NO;
    [self point:Move at:CGPointMake(_size.width / 2, _size.height / 2)];
    CGFloat delta = _size.height * 0.8 * (direction == UIAccessibilityScrollDirectionDown ? -1 : 1);
    BOOL result = [self send:Scroll mods:0 a:0 b:fixed(delta)];
    if (result) UIAccessibilityPostNotification(UIAccessibilityPageScrolledNotification, nil);
    return result;
}
- (void)shutdown {
    if (_closed) return;
    _closed = YES;
    [_link invalidate]; _link = nil; _actionHandler = nil; _failureHandler = nil;
    if (_handle) { lnr_product_close(_handle); _handle = 0; }
    if (_renderer) { ui_metal_destroy(_renderer); _renderer = NULL; }
    [_textures removeAllObjects];
}
- (void)dealloc { [self shutdown]; }
@end
