#import "BetterCCVPNContentViewController.h"
#import "VPNStore.h"
#import <objc/runtime.h>
#import <objc/message.h>

// Layout metrics measured from the system Wi-Fi menu in Control Center.
static const CGFloat kHeaderHeight = 97.0;
static const CGFloat kRowHeight = 52.0;
static const CGFloat kFooterHeight = 52.0;
static const CGFloat kRowTextInset = 45.0;   // where the row title starts
static const CGFloat kMaxExpandedHeight = 440.0;

static const void *kBCVRowEntryKey = &kBCVRowEntryKey;

static BOOL BCVIsRussian(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject;
    return [lang hasPrefix: @"ru"];
}

// Control Center always draws its own platter (the system "module material")
// under this module, both for the tile and for the expanded menu. So:
//  - the tile and the menu's header/footer are left transparent and show that
//    platter exactly like the system ones do;
//  - the list area of the menu is that same platter, darkened by a constant
//    amount, and a held tile is that same platter lightened by a constant
//    amount (both measured from the system Wi-Fi / Screen Recording menus
//    and the system tiles).
static const CGFloat kListSubtract = 14.0 / 255.0;   // how much darker the list area is
// Visual effects: tile/footer press highlights and list darkening are enabled.
static const BOOL kEnableTileHighlight = YES;     // lighter tile while it is held
static const BOOL kEnableFooterHighlight = YES;   // highlight of the "VPN settings..." button
static const BOOL kEnableListDarkening = YES;     // darker band behind the VPN names (part of the menu itself)
static const BOOL kUseExactListTone = NO;         // fade an exact-tone backdrop over it when settled (causes a late tone change)
static const CGFloat kListFallbackAlpha = 0.40;      // list darkening that is part of the menu itself (tuned for dark wallpapers)
static const CGFloat kPressedAdd = 50.0 / 255.0;     // how much lighter a held tile gets
static const CGFloat kPressedFallbackAlpha = 0.19;   // used only if the backdrop filter is unavailable
static const CGFloat kTileCornerRadius = 22.0;
static const CGFloat kPressedOutset = 0.0;           // held layer = exactly the tile (22 pt continuous, measured identical to the platter)
static const CGFloat kPanelCornerRadius = 32.0;      // expanded platter: continuous corner, radius 32 (used for the clip window)
static const CGFloat kFooterBottomExtra = 0.8;       // test adjustment: extend the footer highlight 0.8 pt below the button
static const CGFloat kClipMargin = 2.0;              // clip window is a little larger than the menu so nothing at the edges is cut
// Platter corner measured from screenshots: superellipse |x/a|^n + |y/a|^n = 1 with a = 48.7 pt, n = 2.6 (fit error 0.4 px).
static const CGFloat kPanelCornerA = 48.7;
static const CGFloat kPanelCornerN = 2.6;

static UIColor *BCVSeparatorColor(void) {
    return [UIColor colorWithWhite: 1.0 alpha: 0.22];
}

// Explicit Core Animation helpers. Control Center calls the transition callbacks
// from inside its own animation setup, where UIView animation blocks are applied
// instantly. Explicit layer animations are not affected by that.
static id BCVCurrentValue(CALayer *layer, NSString *keyPath) {
    CALayer *presentation = layer.presentationLayer;
    id value = [(presentation ?: layer) valueForKeyPath: keyPath];
    return value;
}

static void BCVAnimateLayer(CALayer *layer, NSString *keyPath, id from, id to,
                            BOOL spring, CFTimeInterval duration, CFTimeInterval delay) {
    CABasicAnimation *animation;
    if (spring) {
        CASpringAnimation *springAnimation = [CASpringAnimation animationWithKeyPath: keyPath];
        springAnimation.mass = 1.0;
        springAnimation.stiffness = 250.0;
        springAnimation.damping = 2.0 * 0.88 * sqrt(250.0);
        springAnimation.initialVelocity = 0.0;
        springAnimation.duration = springAnimation.settlingDuration;
        animation = springAnimation;
    } else {
        animation = [CABasicAnimation animationWithKeyPath: keyPath];
        animation.duration = duration;
        animation.timingFunction = [CAMediaTimingFunction functionWithName: kCAMediaTimingFunctionEaseOut];
    }
    animation.fromValue = from;
    animation.toValue = to;
    animation.beginTime = CACurrentMediaTime() + delay;
    animation.fillMode = kCAFillModeBackwards;
    [layer addAnimation: animation forKey: [@"bcv." stringByAppendingString: keyPath]];
}

static CGFloat BCVHairline(void) {
    return 1.0 / [UIScreen mainScreen].scale;
}

// A view that shifts whatever is behind it by a constant amount (out = in + shift;
// negative shift = darker, positive = lighter), done with a backdrop layer + colour
// matrix like system materials do. Falls back to a plain translucent colour layer
// if those private classes are missing.
typedef struct {
    float m11, m12, m13, m14, m15;
    float m21, m22, m23, m24, m25;
    float m31, m32, m33, m34, m35;
    float m41, m42, m43, m44, m45;
} BCVColorMatrix;

@interface BCVSubtractView : UIView
- (instancetype)initWithShift:(CGFloat)shift fallbackColor:(UIColor *)fallbackColor;
@end

@implementation BCVSubtractView

+ (Class)layerClass {
    Class backdrop = NSClassFromString(@"CABackdropLayer");
    return backdrop ?: [CALayer class];
}

- (instancetype)initWithShift:(CGFloat)shift fallbackColor:(UIColor *)fallbackColor {
    self = [super initWithFrame: CGRectZero];
    if (!self) {
        return nil;
    }
    self.userInteractionEnabled = NO;

    BOOL configured = NO;
    Class backdropClass = NSClassFromString(@"CABackdropLayer");
    Class filterClass = NSClassFromString(@"CAFilter");
    SEL filterSel = NSSelectorFromString(@"filterWithType:");

    if (backdropClass && [self.layer isKindOfClass: backdropClass] &&
        filterClass && [filterClass respondsToSelector: filterSel]) {
        id filter = ((id (*)(id, SEL, id))objc_msgSend)(filterClass, filterSel, @"colorMatrix");
        if (filter) {
            float a = (float)shift;
            BCVColorMatrix matrix = {
                1, 0, 0, 0, a,
                0, 1, 0, 0, a,
                0, 0, 1, 0, a,
                0, 0, 0, 1, 0,
            };
            NSValue *value = [NSValue valueWithBytes: &matrix objCType: "{CAColorMatrix=ffffffffffffffffffff}"];
            @try {
                [filter setValue: value forKey: @"inputColorMatrix"];
                [self.layer setValue: @[filter] forKey: @"filters"];
                if ([self.layer respondsToSelector: NSSelectorFromString(@"setScale:")]) {
                    [self.layer setValue: @1.0 forKey: @"scale"];
                }
                if ([self.layer respondsToSelector: NSSelectorFromString(@"setEnabled:")]) {
                    [self.layer setValue: @YES forKey: @"enabled"];
                }
                configured = YES;
            } @catch (NSException *exception) {
                configured = NO;
            }
        }
    }

    if (!configured) {
        self.backgroundColor = fallbackColor;
    }
    return self;
}

@end

// Footer touch highlight drawn with the exact platter corner shape (the bottom
// corners follow the measured superellipse) instead of relying on CALayer corner curves.
@interface BCVFooterShapeView : UIView
- (void)setHighlighted:(BOOL)highlighted;
@end

@implementation BCVFooterShapeView

+ (Class)layerClass {
    return [CAShapeLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame: frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        ((CAShapeLayer *)self.layer).fillColor = nil;
    }
    return self;
}

- (void)setHighlighted:(BOOL)highlighted {
    ((CAShapeLayer *)self.layer).fillColor = highlighted
        ? [UIColor colorWithWhite: 1.0 alpha: 0.14].CGColor
        : nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat a = MIN(kPanelCornerA, MIN(w / 2.0, h));
    const int steps = 28;

    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint: CGPointMake(0, 0)];
    [path addLineToPoint: CGPointMake(w, 0)];
    // Down the right side and around the bottom-right corner to the bottom edge.
    for (int i = 0; i <= steps; i++) {
        double theta = (M_PI / 2.0) * ((double)i / (double)steps);
        double px = pow(cos(theta), 2.0 / kPanelCornerN);   // (a - u) / a
        double py = pow(sin(theta), 2.0 / kPanelCornerN);   // (a - v) / a
        [path addLineToPoint: CGPointMake(w - (CGFloat)(a * (1.0 - px)), h - (CGFloat)(a * (1.0 - py)))];
    }
    // Along the bottom edge and up around the bottom-left corner.
    for (int i = steps; i >= 0; i--) {
        double theta = (M_PI / 2.0) * ((double)i / (double)steps);
        double px = pow(cos(theta), 2.0 / kPanelCornerN);
        double py = pow(sin(theta), 2.0 / kPanelCornerN);
        [path addLineToPoint: CGPointMake((CGFloat)(a * (1.0 - px)), h - (CGFloat)(a * (1.0 - py)))];
    }
    [path closePath];
    ((CAShapeLayer *)self.layer).path = path.CGPath;
}

@end

// Collapsed tile that reports "being held" so it can show the pressed colour.
@interface BCVTileView : UIView
@property (nonatomic, readonly) BOOL pressed;
@property (nonatomic, copy) void (^pressHandler)(BOOL pressed);
- (void)bcv_endPress;
@end

@implementation BCVTileView

- (void)bcv_setPressed:(BOOL)pressed {
    if (_pressed == pressed) {
        return;
    }
    _pressed = pressed;
    if (self.pressHandler) {
        self.pressHandler(pressed);
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan: touches withEvent: event];
    [self bcv_setPressed: YES];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded: touches withEvent: event];
    [self bcv_endPress];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled: touches withEvent: event];
    [self bcv_endPress];
}

- (void)bcv_endPress {
    [self bcv_setPressed: NO];
}

@end

@interface BetterCCVPNContentViewController ()
@property (nonatomic, strong) BCVTileView *tileBackgroundView;
@property (nonatomic, strong) UIView *pressedOverlay;
@property (nonatomic, strong) UIImageView *glyphView;
@property (nonatomic, strong) UIView *expandedClipView;
@property (nonatomic, strong) UIView *listBackdropView;
@property (nonatomic, strong) UIView *listInlineView;
@property (nonatomic, strong) UIView *menuSnapshotView;
@property (nonatomic, strong) UIView *expandedContainer;
@property (nonatomic, assign) CGSize collapsedSize;
@property (nonatomic, strong) CADisplayLink *transitionLink;
@property (nonatomic, assign) CFTimeInterval transitionStart;
@property (nonatomic, assign) BOOL transitionExpanding;
@property (nonatomic, assign) BOOL transitionDecided;
@property (nonatomic, assign) BOOL transitionUsesOwnClock;
@property (nonatomic, assign) CGSize transitionFirstSize;
@property (nonatomic, assign) CGFloat transitionStartProgress;
@property (nonatomic, strong) UILabel *expandedTitleLabel;
@property (nonatomic, strong) UIImageView *headerGlyphView;
@property (nonatomic, strong) UIScrollView *rowScrollView;
@property (nonatomic, strong) UIStackView *rowStack;
@property (nonatomic, strong) UIButton *footerButton;
@property (nonatomic, strong) BCVFooterShapeView *footerHighlight;
@property (nonatomic, assign) BOOL expanded;
@end

@implementation BetterCCVPNContentViewController

@synthesize preferredExpandedContentHeight = _preferredExpandedContentHeight;
@synthesize preferredExpandedContentWidth = _preferredExpandedContentWidth;
@synthesize providesOwnPlatter = _providesOwnPlatter;

- (void)loadView {
    self.view = [[UIView alloc] init];
    self.view.backgroundColor = [UIColor clearColor];

    _providesOwnPlatter = YES;
    _preferredExpandedContentWidth = [UIScreen mainScreen].bounds.size.width * 0.856;
    _preferredExpandedContentHeight = kHeaderHeight + kRowHeight + kFooterHeight;

    [self bcv_buildCollapsedContent];
    [self bcv_buildExpandedContent];
    self.expandedContainer.alpha = 0.0;
}

- (void)bcv_buildCollapsedContent {
    // Frame based on purpose: Control Center gives the module view its final bounds
    // right away when it expands, and the tile must not follow that (the glyph
    // used to fly out of the centre of the final-size view).
    self.tileBackgroundView = [[BCVTileView alloc] init];
    __weak BetterCCVPNContentViewController *weakSelf = self;
    self.tileBackgroundView.pressHandler = ^(BOOL pressed) {
        [weakSelf bcv_applyTilePressed: pressed];
    };
    self.tileBackgroundView.backgroundColor = [UIColor clearColor];
    [self.view addSubview: self.tileBackgroundView];

    // Held look: the platter underneath, made lighter (translucent, keeps the
    // wallpaper hue), exactly like the system tiles.
    self.pressedOverlay = [[BCVSubtractView alloc]
        initWithShift: kPressedAdd
        fallbackColor: [UIColor colorWithWhite: 1.0 alpha: kPressedFallbackAlpha]];
    self.pressedOverlay.translatesAutoresizingMaskIntoConstraints = NO;
    self.pressedOverlay.layer.cornerRadius = kTileCornerRadius + kPressedOutset;
    self.pressedOverlay.layer.cornerCurve = kCACornerCurveContinuous;
    self.pressedOverlay.layer.masksToBounds = YES;
    self.pressedOverlay.userInteractionEnabled = NO;
    self.pressedOverlay.alpha = 0.0;
    [self.tileBackgroundView addSubview: self.pressedOverlay];

    self.glyphView = [[UIImageView alloc] initWithImage:
        [[UIImage imageNamed: @"Icon" inBundle: [NSBundle bundleForClass: [self class]] compatibleWithTraitCollection: nil]
            imageWithRenderingMode: UIImageRenderingModeAlwaysTemplate]];
    self.glyphView.translatesAutoresizingMaskIntoConstraints = NO;
    self.glyphView.contentMode = UIViewContentModeScaleAspectFit;
    [self.tileBackgroundView addSubview: self.glyphView];

    [NSLayoutConstraint activateConstraints: @[
        [self.pressedOverlay.leadingAnchor constraintEqualToAnchor: self.tileBackgroundView.leadingAnchor constant: -kPressedOutset],
        [self.pressedOverlay.trailingAnchor constraintEqualToAnchor: self.tileBackgroundView.trailingAnchor constant: kPressedOutset],
        [self.pressedOverlay.topAnchor constraintEqualToAnchor: self.tileBackgroundView.topAnchor constant: -kPressedOutset],
        [self.pressedOverlay.bottomAnchor constraintEqualToAnchor: self.tileBackgroundView.bottomAnchor constant: kPressedOutset],

        [self.glyphView.centerXAnchor constraintEqualToAnchor: self.tileBackgroundView.centerXAnchor],
        [self.glyphView.centerYAnchor constraintEqualToAnchor: self.tileBackgroundView.centerYAnchor],
        [self.glyphView.widthAnchor constraintEqualToConstant: 42],
        [self.glyphView.heightAnchor constraintEqualToConstant: 42],
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget: self action: @selector(bcv_tileTapped)];
    [self.tileBackgroundView addGestureRecognizer: tap];
    self.tileBackgroundView.userInteractionEnabled = YES;

    [self refreshCollapsedAppearance];
}

- (UIView *)bcv_makeSeparator {
    UIView *line = [[UIView alloc] init];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    line.backgroundColor = BCVSeparatorColor();
    line.userInteractionEnabled = NO;
    [line.heightAnchor constraintEqualToConstant: BCVHairline()].active = YES;
    return line;
}

- (NSAttributedString *)bcv_footerTitle {
    NSString *prefix = BCVIsRussian() ? @"Настройки " : @"";
    NSString *suffix = BCVIsRussian() ? @"\u2026" : @" Settings\u2026";
    UIColor *white = [UIColor whiteColor];
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc]
        initWithString: [NSString stringWithFormat: @"%@VPN%@", prefix, suffix]
            attributes: @{ NSFontAttributeName: [UIFont systemFontOfSize: 17],
                           NSForegroundColorAttributeName: white }];
    return title;
}

- (void)bcv_buildExpandedContent {
    // The menu is always laid out at its final size inside a fixed-size container
    // that is anchored at the top-left corner of the module view. While Control
    // Center grows the module out of the tile, the clip view and the container's
    // scale are animated from the tile size to the final size (see
    // willTransitionToExpandedContentMode:), so the menu grows out of the tile as
    // one piece together with the platter.
    UIView *clip = [[UIView alloc] initWithFrame: CGRectZero];
    clip.clipsToBounds = YES;
    clip.layer.cornerRadius = kTileCornerRadius;
    clip.layer.cornerCurve = kCACornerCurveContinuous;
    clip.userInteractionEnabled = NO;
    clip.layer.anchorPoint = CGPointMake(0, 0);
    clip.layer.position = CGPointZero;
    self.expandedClipView = clip;
    [self.view addSubview: clip];

    UIView *container = [[UIView alloc] initWithFrame: CGRectZero];
    container.layer.anchorPoint = CGPointMake(0, 0);
    container.bounds = CGRectMake(0, 0, _preferredExpandedContentWidth, _preferredExpandedContentHeight);
    container.layer.position = CGPointZero;
    container.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.expandedContainer = container;
    [clip addSubview: container];

    // Header: globe + title, centered.
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.backgroundColor = [UIColor clearColor];
    [container addSubview: header];

    UIImageSymbolConfiguration *glyphConfig =
        [UIImageSymbolConfiguration configurationWithPointSize: 22 weight: UIImageSymbolWeightMedium];
    self.headerGlyphView = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed: @"globe" withConfiguration: glyphConfig]];
    self.headerGlyphView.translatesAutoresizingMaskIntoConstraints = NO;
    self.headerGlyphView.tintColor = [UIColor whiteColor];
    self.headerGlyphView.contentMode = UIViewContentModeScaleAspectFit;
    [header addSubview: self.headerGlyphView];

    self.expandedTitleLabel = [[UILabel alloc] init];
    self.expandedTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.expandedTitleLabel.text = @"VPN";
    self.expandedTitleLabel.font = [UIFont systemFontOfSize: 18 weight: UIFontWeightSemibold];
    self.expandedTitleLabel.textColor = [UIColor whiteColor];
    self.expandedTitleLabel.textAlignment = NSTextAlignmentCenter;
    [header addSubview: self.expandedTitleLabel];

    UIView *headerSeparator = [self bcv_makeSeparator];
    [container addSubview: headerSeparator];

    // Footer: "VPN settings..." button.
    self.footerButton = [UIButton buttonWithType: UIButtonTypeCustom];
    self.footerButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.footerButton.backgroundColor = [UIColor clearColor];
    // The touch highlight follows the platter's bottom corners exactly (measured shape).
    self.footerHighlight = [[BCVFooterShapeView alloc] init];
    self.footerHighlight.translatesAutoresizingMaskIntoConstraints = NO;
    [self.footerButton addSubview: self.footerHighlight];
    [NSLayoutConstraint activateConstraints: @[
        [self.footerHighlight.leadingAnchor constraintEqualToAnchor: self.footerButton.leadingAnchor],
        [self.footerHighlight.trailingAnchor constraintEqualToAnchor: self.footerButton.trailingAnchor],
        [self.footerHighlight.topAnchor constraintEqualToAnchor: self.footerButton.topAnchor],
        [self.footerHighlight.bottomAnchor constraintEqualToAnchor: self.footerButton.bottomAnchor constant: kFooterBottomExtra],
    ]];
    [self.footerButton setAttributedTitle: [self bcv_footerTitle] forState: UIControlStateNormal];
    [self.footerButton addTarget: self action: @selector(bcv_openVPNSettings) forControlEvents: UIControlEventTouchUpInside];
    [self.footerButton addTarget: self action: @selector(bcv_rowDown:)
                forControlEvents: UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [self.footerButton addTarget: self action: @selector(bcv_rowUp:)
                forControlEvents: UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                                  UIControlEventTouchDragExit | UIControlEventTouchCancel];
    [container addSubview: self.footerButton];

    UIView *footerSeparator = [self bcv_makeSeparator];
    [container addSubview: footerSeparator];

    // Darker band behind the list rows.
    // 1) The inline band is a normal translucent layer INSIDE the menu (container), so it
    //    scales, clips and fades together with header, rows and footer from the first
    //    frame: it is part of the panel, not a separate piece.
    UIView *listInline = [[UIView alloc] init];
    listInline.translatesAutoresizingMaskIntoConstraints = NO;
    listInline.userInteractionEnabled = NO;
    listInline.hidden = !kEnableListDarkening;
    listInline.backgroundColor = [UIColor colorWithWhite: 0.0 alpha: kListFallbackAlpha];
    [container addSubview: listInline];
    self.listInlineView = listInline;
    [NSLayoutConstraint activateConstraints: @[
        [listInline.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [listInline.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [listInline.topAnchor constraintEqualToAnchor: header.bottomAnchor],
        [listInline.bottomAnchor constraintEqualToAnchor: self.footerButton.topAnchor],
    ]];

    // 2) Once the menu has settled, the exact tone (platter minus a constant, like the
    //    system menus) is faded in over it. Backdrop layers cannot be scaled or clipped,
    //    so this one is only used when nothing is moving any more.
    BCVSubtractView *listBackdrop = [[BCVSubtractView alloc]
        initWithShift: -kListSubtract
        fallbackColor: [UIColor colorWithWhite: 0.0 alpha: kListFallbackAlpha]];
    listBackdrop.translatesAutoresizingMaskIntoConstraints = YES;
    listBackdrop.hidden = YES;
    listBackdrop.layer.opacity = 0.0;
    [self.view insertSubview: listBackdrop belowSubview: clip];
    self.listBackdropView = listBackdrop;

    // Scrollable list of VPN rows between header and footer.
    self.rowScrollView = [[UIScrollView alloc] init];
    self.rowScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.rowScrollView.showsVerticalScrollIndicator = NO;
    self.rowScrollView.alwaysBounceVertical = NO;
    self.rowScrollView.backgroundColor = [UIColor clearColor];
    [container addSubview: self.rowScrollView];

    self.rowStack = [[UIStackView alloc] init];
    self.rowStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.rowStack.axis = UILayoutConstraintAxisVertical;
    self.rowStack.spacing = 0;
    [self.rowScrollView addSubview: self.rowStack];

    [NSLayoutConstraint activateConstraints: @[
        [header.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor: container.topAnchor],
        [header.heightAnchor constraintEqualToConstant: kHeaderHeight],

        [self.headerGlyphView.centerXAnchor constraintEqualToAnchor: header.centerXAnchor],
        [self.headerGlyphView.centerYAnchor constraintEqualToAnchor: header.topAnchor constant: 34],
        [self.headerGlyphView.widthAnchor constraintEqualToConstant: 32],
        [self.headerGlyphView.heightAnchor constraintEqualToConstant: 32],

        [self.expandedTitleLabel.centerXAnchor constraintEqualToAnchor: header.centerXAnchor],
        [self.expandedTitleLabel.centerYAnchor constraintEqualToAnchor: header.topAnchor constant: 70],
        [self.expandedTitleLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor: header.leadingAnchor constant: 16],

        [headerSeparator.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [headerSeparator.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [headerSeparator.topAnchor constraintEqualToAnchor: header.bottomAnchor],

        [self.footerButton.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [self.footerButton.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [self.footerButton.bottomAnchor constraintEqualToAnchor: container.bottomAnchor],
        [self.footerButton.heightAnchor constraintEqualToConstant: kFooterHeight],

        [footerSeparator.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [footerSeparator.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [footerSeparator.bottomAnchor constraintEqualToAnchor: self.footerButton.topAnchor],

        [self.rowScrollView.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [self.rowScrollView.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [self.rowScrollView.topAnchor constraintEqualToAnchor: header.bottomAnchor],
        [self.rowScrollView.bottomAnchor constraintEqualToAnchor: self.footerButton.topAnchor],

        [self.rowStack.topAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.topAnchor],
        [self.rowStack.bottomAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.bottomAnchor],
        [self.rowStack.leadingAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.leadingAnchor],
        [self.rowStack.trailingAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.trailingAnchor],
        [self.rowStack.widthAnchor constraintEqualToAnchor: self.rowScrollView.frameLayoutGuide.widthAnchor],
    ]];
}

- (void)refreshCollapsedAppearance {
    // Same look whether or not a VPN is on: the tile never turns green.
    self.pressedOverlay.alpha = (kEnableTileHighlight && self.tileBackgroundView.pressed) ? 1.0 : 0.0;
    self.glyphView.tintColor = [UIColor whiteColor];
}

- (void)bcv_applyTilePressed:(BOOL)pressed {
    if (!kEnableTileHighlight) {
        return;
    }
    [UIView animateWithDuration: (pressed ? 0.14 : 0.08)
                          delay: 0
                        options: UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations: ^{
        self.pressedOverlay.alpha = pressed ? 1.0 : 0.0;
    } completion: nil];
}

- (void)bcv_tileTapped {
    BOOL currentlyActive = [[BCVPNStore sharedStore] isAnyVPNActive];
    [[BCVPNStore sharedStore] setAnyVPNActive: !currentlyActive];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshCollapsedAppearance];
    });
}

#pragma mark - Rows

- (UIButton *)bcv_makeRowForEntry:(BCVPNEntry *)entry isLast:(BOOL)isLast {
    UIButton *row = [UIButton buttonWithType: UIButtonTypeCustom];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row.heightAnchor constraintEqualToConstant: kRowHeight].active = YES;

    UIImageSymbolConfiguration *checkConfig =
        [UIImageSymbolConfiguration configurationWithPointSize: 17 weight: UIImageSymbolWeightSemibold];
    UIImageView *check = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed: @"checkmark" withConfiguration: checkConfig]];
    check.translatesAutoresizingMaskIntoConstraints = NO;
    check.tintColor = [UIColor whiteColor];
    check.contentMode = UIViewContentModeCenter;
    check.hidden = !entry.active;
    check.userInteractionEnabled = NO;
    [row addSubview: check];

    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = entry.displayName;
    label.font = [UIFont systemFontOfSize: 17];
    label.textColor = [UIColor whiteColor];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.userInteractionEnabled = NO;
    [row addSubview: label];

    [NSLayoutConstraint activateConstraints: @[
        [check.leadingAnchor constraintEqualToAnchor: row.leadingAnchor constant: 14],
        [check.centerYAnchor constraintEqualToAnchor: row.centerYAnchor],
        [check.widthAnchor constraintEqualToConstant: 24],
        [check.heightAnchor constraintEqualToConstant: 24],

        [label.leadingAnchor constraintEqualToAnchor: row.leadingAnchor constant: kRowTextInset],
        [label.trailingAnchor constraintEqualToAnchor: row.trailingAnchor constant: -16],
        [label.centerYAnchor constraintEqualToAnchor: row.centerYAnchor],
    ]];

    if (!isLast) {
        UIView *separator = [self bcv_makeSeparator];
        [row addSubview: separator];
        [NSLayoutConstraint activateConstraints: @[
            [separator.leadingAnchor constraintEqualToAnchor: row.leadingAnchor constant: kRowTextInset],
            [separator.trailingAnchor constraintEqualToAnchor: row.trailingAnchor],
            [separator.bottomAnchor constraintEqualToAnchor: row.bottomAnchor],
        ]];
    }

    objc_setAssociatedObject(row, kBCVRowEntryKey, entry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [row addTarget: self action: @selector(bcv_rowTapped:) forControlEvents: UIControlEventTouchUpInside];
    [row addTarget: self action: @selector(bcv_rowDown:)
  forControlEvents: UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [row addTarget: self action: @selector(bcv_rowUp:)
  forControlEvents: UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                    UIControlEventTouchDragExit | UIControlEventTouchCancel];
    return row;
}

- (void)bcv_rowDown:(UIButton *)sender {
    if (sender == self.footerButton) {
        if (kEnableFooterHighlight) {
            [self.footerHighlight setHighlighted: YES];
        }
        return;
    }
    sender.backgroundColor = [UIColor colorWithWhite: 1.0 alpha: 0.14];
}

- (void)bcv_rowUp:(UIButton *)sender {
    if (sender == self.footerButton) {
        [self.footerHighlight setHighlighted: NO];
        return;
    }
    sender.backgroundColor = [UIColor clearColor];
}

- (void)bcv_rebuildExpandedRows {
    for (UIView *view in self.rowStack.arrangedSubviews) {
        [self.rowStack removeArrangedSubview: view];
        [view removeFromSuperview];
    }

    NSArray<BCVPNEntry *> *entries = [[BCVPNStore sharedStore] availableVPNs];

    if (entries.count == 0) {
        UIView *emptyRow = [[UIView alloc] init];
        emptyRow.translatesAutoresizingMaskIntoConstraints = NO;
        [emptyRow.heightAnchor constraintEqualToConstant: kRowHeight].active = YES;

        UILabel *emptyLabel = [[UILabel alloc] init];
        BOOL ru = BCVIsRussian();
        if ([BCVPNStore sharedStore].available) {
            emptyLabel.text = ru ? @"Нет настроенных VPN" : @"No VPNs configured";
        } else {
            emptyLabel.text = ru ? @"Не удалось прочитать список VPN" : @"Couldn't read the VPN list";
        }
        emptyLabel.font = [UIFont systemFontOfSize: 17];
        emptyLabel.textColor = [UIColor colorWithWhite: 1.0 alpha: 0.6];
        emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [emptyRow addSubview: emptyLabel];
        [NSLayoutConstraint activateConstraints: @[
            [emptyLabel.leadingAnchor constraintEqualToAnchor: emptyRow.leadingAnchor constant: kRowTextInset],
            [emptyLabel.trailingAnchor constraintEqualToAnchor: emptyRow.trailingAnchor constant: -16],
            [emptyLabel.centerYAnchor constraintEqualToAnchor: emptyRow.centerYAnchor],
        ]];
        [self.rowStack addArrangedSubview: emptyRow];
        return;
    }

    NSUInteger index = 0;
    for (BCVPNEntry *entry in entries) {
        BOOL isLast = (index == entries.count - 1);
        [self.rowStack addArrangedSubview: [self bcv_makeRowForEntry: entry isLast: isLast]];
        index++;
    }
}

- (void)bcv_rowTapped:(UIButton *)sender {
    BCVPNEntry *entry = objc_getAssociatedObject(sender, kBCVRowEntryKey);
    if (!entry) {
        return;
    }

    [[BCVPNStore sharedStore] activateEntry: entry];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self bcv_rebuildExpandedRows];
        [self refreshCollapsedAppearance];
    });
}

#pragma mark - Footer: open Settings > VPN

- (void)bcv_openVPNSettings {
    NSURL *url = [NSURL URLWithString: @"prefs:root=VPN"];

    // LaunchServices must NOT be called synchronously from SpringBoard's main
    // thread (that froze the device), so the call goes through a background
    // queue; plain UIApplication openURL: is the fallback.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL opened = NO;
        Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
        SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
        SEL openSel = NSSelectorFromString(@"openSensitiveURL:withOptions:");
        if (workspaceClass && [workspaceClass respondsToSelector: defaultSel]) {
            id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, defaultSel);
            if ([workspace respondsToSelector: openSel]) {
                opened = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(workspace, openSel, url, nil);
            }
        }
        if (!opened) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[UIApplication sharedApplication] openURL: url options: @{} completionHandler: nil];
            });
        }
    });
}

#pragma mark - CCUIContentModuleContentViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    // Remember how big the collapsed tile is (the menu grows out of it) and keep
    // the tile at exactly that size.
    CGSize size = self.view.bounds.size;
    if (!self.expanded && !self.transitionLink && size.width > 1 &&
        size.width < [UIScreen mainScreen].bounds.size.width * 0.5) {
        self.collapsedSize = size;
        self.tileBackgroundView.frame = CGRectMake(0, 0, size.width, size.height);
        if (self.expandedContainer.alpha < 0.01) {
            [CATransaction begin];
            [CATransaction setDisableActions: YES];
            self.expandedClipView.layer.bounds = CGRectMake(0, 0, size.width, size.height);
            self.expandedClipView.layer.position = CGPointZero;
            [CATransaction commit];
        }
    }
}

// Size of whatever Control Center is animating for this module: our own view or one of
// its ancestors (the first one whose animated size differs from its model size).
- (CGSize)bcv_observedSize {
    CGRect tile = [self bcv_tileRect];
    CGRect fin = [self bcv_finalRect];
    UIView *view = self.view;
    CGSize best = CGSizeZero;
    CGFloat bestDelta = 0.0;
    for (int depth = 0; view && depth < 6; depth++, view = view.superview) {
        CALayer *presentation = view.layer.presentationLayer;
        if (!presentation) {
            continue;
        }
        CGSize pres = presentation.bounds.size;
        CGSize model = view.layer.bounds.size;
        CGFloat delta = fabs(pres.width - model.width) + fabs(pres.height - model.height);
        BOOL plausible = pres.width >= tile.size.width - 6.0 && pres.width <= fin.size.width + 6.0 &&
                         model.width >= tile.size.width - 6.0 && model.width <= fin.size.width + 6.0;
        if (plausible && delta > 1.0 && delta > bestDelta) {
            best = pres;
            bestDelta = delta;
        }
    }
    if (bestDelta > 0.0) {
        return best;
    }
    CALayer *own = self.view.layer.presentationLayer;
    return own ? own.bounds.size : self.view.bounds.size;
}

- (CGRect)bcv_tileRect {
    CGSize tile = self.collapsedSize;
    if (tile.width <= 1 || tile.height <= 1) {
        tile = CGSizeMake(72, 72);
    }
    return CGRectMake(0, 0, tile.width, tile.height);
}

- (CGRect)bcv_finalRect {
    return CGRectMake(0, 0, _preferredExpandedContentWidth, _preferredExpandedContentHeight);
}

// Transform that shrinks the full-size menu down to the size of the tile.
- (CGAffineTransform)bcv_collapsedTransform {
    CGRect tile = [self bcv_tileRect];
    CGFloat scale = MIN(tile.size.width / _preferredExpandedContentWidth,
                        tile.size.height / _preferredExpandedContentHeight);
    return CGAffineTransformMakeScale(scale, scale);
}

- (CATransform3D)bcv_collapsedTransformLayer {
    CGFloat scale = [self bcv_collapsedTransform].a;
    return CATransform3DMakeScale(scale, scale, 1.0);
}

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    // Row count has to be fresh before returning, since CC reads
    // preferredExpandedContentHeight right after this to size the panel.
    NSArray<BCVPNEntry *> *entries = [[BCVPNStore sharedStore] availableVPNs];
    NSInteger rowCount = MAX((NSInteger) entries.count, 1);
    CGFloat height = kHeaderHeight + (rowCount * kRowHeight) + kFooterHeight;
    _preferredExpandedContentHeight = MIN(height, kMaxExpandedHeight);
    return YES;
}

// exact = YES: the exact-tone backdrop version is shown over the inline band.
- (void)bcv_setListExact:(BOOL)exact animated:(BOOL)animated {
    if (!kEnableListDarkening || (exact && !kUseExactListTone)) {
        return;
    }
    CALayer *inlineLayer = self.listInlineView.layer;
    CALayer *backLayer = self.listBackdropView.layer;
    id inlineFrom = BCVCurrentValue(inlineLayer, @"opacity");
    id backFrom = BCVCurrentValue(backLayer, @"opacity");
    float inlineTo = exact ? 0.0f : 1.0f;
    float backTo = exact ? 1.0f : 0.0f;

    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    if (exact) {
        self.listBackdropView.hidden = NO;
    }
    inlineLayer.opacity = inlineTo;
    backLayer.opacity = backTo;
    [CATransaction commit];

    if (animated) {
        BCVAnimateLayer(inlineLayer, @"opacity", inlineFrom, @(inlineTo), NO, 0.25, 0);
        BCVAnimateLayer(backLayer, @"opacity", backFrom, @(backTo), NO, 0.25, 0);
    } else {
        [inlineLayer removeAnimationForKey: @"bcv.opacity"];
        [backLayer removeAnimationForKey: @"bcv.opacity"];
    }

    if (!exact) {
        __weak BetterCCVPNContentViewController *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BetterCCVPNContentViewController *strongSelf = weakSelf;
            if (strongSelf && strongSelf.listBackdropView.layer.opacity < 0.01f) {
                strongSelf.listBackdropView.hidden = YES;
            }
        });
    }
}

#pragma mark - Grow / shrink driver

#pragma mark - One-piece snapshot used while growing / shrinking

// While the menu grows out of the tile (and shrinks back into it) it is shown as ONE
// picture of the fully laid-out menu (header, rows, separators, darkening, footer),
// scaled and clipped as a whole. A single picture cannot fall apart into pieces.
// When the motion ends, the live menu takes its place (it looks identical).
- (void)bcv_beginSnapshotPhase {
    CGRect fin = [self bcv_finalRect];
    CALayer *containerLayer = self.expandedContainer.layer;

    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    containerLayer.transform = CATransform3DIdentity;
    self.expandedContainer.bounds = CGRectMake(0, 0, fin.size.width, fin.size.height);
    containerLayer.position = CGPointZero;
    containerLayer.opacity = 1.0;
    [self.expandedContainer layoutIfNeeded];
    [CATransaction commit];

    UIView *snapshot = [self.expandedContainer snapshotViewAfterScreenUpdates: YES];
    if (!snapshot) {
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize: fin.size];
        UIImage *image = [renderer imageWithActions: ^(UIGraphicsImageRendererContext *context) {
            [containerLayer renderInContext: context.CGContext];
        }];
        snapshot = [[UIImageView alloc] initWithImage: image];
    }

    [self.menuSnapshotView removeFromSuperview];
    snapshot.userInteractionEnabled = NO;
    snapshot.layer.anchorPoint = CGPointMake(0, 0);
    snapshot.bounds = CGRectMake(0, 0, fin.size.width, fin.size.height);
    snapshot.layer.position = CGPointZero;
    snapshot.layer.minificationFilter = kCAFilterTrilinear;
    [self.expandedClipView addSubview: snapshot];
    self.menuSnapshotView = snapshot;

    // The live menu stays hidden while the snapshot moves.
    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    containerLayer.opacity = 0.0;
    [CATransaction commit];
}

- (void)bcv_endSnapshotPhaseShowingLive:(BOOL)showLive {
    [self.menuSnapshotView removeFromSuperview];
    self.menuSnapshotView = nil;
    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    self.expandedContainer.layer.transform = CATransform3DIdentity;
    self.expandedContainer.layer.opacity = showLive ? 1.0 : 0.0;
    [CATransaction commit];
}

// Puts clip, content scale and corner radius at the given size (0,0 anchored).
- (void)bcv_applySize:(CGSize)size {
    CGRect tile = [self bcv_tileRect];
    CGRect fin = [self bcv_finalRect];
    CGFloat width = MAX(size.width, 1.0);
    CGFloat span = fin.size.width - tile.size.width;
    CGFloat progress = span > 1.0 ? (width - tile.size.width) / span : 1.0;
    progress = MIN(MAX(progress, 0.0), 1.0);
    CGFloat scale = width / fin.size.width;

    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    self.expandedClipView.layer.bounds = CGRectMake(0, 0, width + kClipMargin, MAX(size.height, 1.0) + kClipMargin);
    CGFloat listTop = kHeaderHeight * scale;
    CGFloat listBottom = (fin.size.height - kFooterHeight) * scale;
    self.listBackdropView.frame = CGRectMake(0, listTop, width, MAX(listBottom - listTop, 0.0));
    self.expandedClipView.layer.position = CGPointZero;
    self.expandedClipView.layer.cornerRadius = kTileCornerRadius + (kPanelCornerRadius - kTileCornerRadius) * progress;
    self.menuSnapshotView.layer.transform = CATransform3DMakeScale(scale, scale, 1.0);
    [CATransaction commit];
}

- (CGFloat)bcv_currentProgress {
    CGRect tile = [self bcv_tileRect];
    CGRect fin = [self bcv_finalRect];
    CGFloat span = fin.size.width - tile.size.width;
    if (span <= 1.0) {
        return 1.0;
    }
    CGFloat progress = (self.expandedClipView.layer.bounds.size.width - kClipMargin - tile.size.width) / span;
    return MIN(MAX(progress, 0.0), 1.0);
}

// Spring-like ease: 0 -> 1, settles in roughly 0.4 s.
static CGFloat BCVSpringProgress(CFTimeInterval t) {
    const double omega = 24.0;
    return (CGFloat)(1.0 - (1.0 + omega * t) * exp(-omega * t));
}

- (void)bcv_stopTransitionLink {
    [self.transitionLink invalidate];
    self.transitionLink = nil;
}

- (void)bcv_startTransitionExpanding:(BOOL)expanding startProgress:(CGFloat)startProgress {
    [self bcv_stopTransitionLink];
    self.transitionExpanding = expanding;
    self.transitionStartProgress = startProgress;
    self.transitionDecided = NO;
    self.transitionUsesOwnClock = NO;
    self.transitionFirstSize = CGSizeZero;
    self.transitionStart = CACurrentMediaTime();

    CADisplayLink *link = [CADisplayLink displayLinkWithTarget: self selector: @selector(bcv_tick:)];
    [link addToRunLoop: [NSRunLoop mainRunLoop] forMode: NSRunLoopCommonModes];
    self.transitionLink = link;
}

- (void)bcv_finishTransition {
    BOOL wasExpanding = self.transitionExpanding;
    [self bcv_stopTransitionLink];
    if (wasExpanding) {
        [self performSelector: @selector(bcv_fadeInExactList) withObject: nil afterDelay: 0.0];
    }
    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    if (self.transitionExpanding) {
        [self bcv_applySize: [self bcv_finalRect].size];
    } else {
        [self bcv_applySize: [self bcv_tileRect].size];
    }
    [CATransaction commit];
    [self bcv_endSnapshotPhaseShowingLive: self.transitionExpanding];
}

- (void)bcv_fadeInExactList {
    if (self.expanded) {
        [self bcv_setListExact: YES animated: YES];
    }
}

- (void)bcv_tick:(CADisplayLink *)link {
    CFTimeInterval t = CACurrentMediaTime() - self.transitionStart;
    CGRect tile = [self bcv_tileRect];
    CGRect fin = [self bcv_finalRect];
    BOOL expanding = self.transitionExpanding;

    CGSize pres = [self bcv_observedSize];

    if (self.transitionFirstSize.width < 1.0) {
        self.transitionFirstSize = pres;
    }

    // After a moment, find out whether Control Center animates the size of our
    // view. If it does, follow it frame by frame so the menu and the platter are
    // always the same size; if it does not, use an equivalent clock of our own.
    if (!self.transitionDecided && t >= 0.06) {
        CGSize first = self.transitionFirstSize;
        BOOL ccAnimates = fabs(pres.width - first.width) > 1.0 || fabs(pres.height - first.height) > 1.0;
        self.transitionUsesOwnClock = !ccAnimates;
        self.transitionDecided = YES;
    }

    CGSize size;
    CGFloat progress;
    if (!self.transitionDecided) {
        progress = self.transitionStartProgress;
        size = CGSizeMake(tile.size.width + (fin.size.width - tile.size.width) * progress,
                          tile.size.height + (fin.size.height - tile.size.height) * progress);
    } else if (self.transitionUsesOwnClock) {
        CGFloat eased = BCVSpringProgress(t);
        progress = expanding ? self.transitionStartProgress + (1.0 - self.transitionStartProgress) * eased
                             : self.transitionStartProgress * (1.0 - eased);
        size = CGSizeMake(tile.size.width + (fin.size.width - tile.size.width) * progress,
                          tile.size.height + (fin.size.height - tile.size.height) * progress);
    } else {
        size = pres;
        CGFloat span = fin.size.width - tile.size.width;
        progress = span > 1.0 ? (pres.width - tile.size.width) / span : 1.0;
        progress = MIN(MAX(progress, 0.0), 1.0);
    }

    [self bcv_applySize: size];

    BOOL done;
    if (expanding) {
        done = (self.transitionUsesOwnClock ? t > 0.35 : (progress > 0.995 && t > 0.12)) || t > 1.2;
    } else {
        done = (self.transitionUsesOwnClock ? t > 0.35 : (progress < 0.005 && t > 0.12)) || t > 1.2;
    }
    if (done) {
        [self bcv_finishTransition];
    }
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    self.expanded = willTransition;

    // Hide the collapsed tile glyph immediately on expansion; restore it
    // as soon as the reverse transition starts.
    self.glyphView.hidden = willTransition;

    [self.tileBackgroundView bcv_endPress];
    self.expandedClipView.userInteractionEnabled = willTransition;

    CALayer *tileLayer = self.tileBackgroundView.layer;

    if (willTransition) {
        [self bcv_rebuildExpandedRows];
        [self.rowScrollView setContentOffset: CGPointZero animated: NO];
        [self bcv_setListExact: NO animated: NO];

        [CATransaction begin];
        [CATransaction setDisableActions: YES];
        tileLayer.opacity = 0.0;                          // tile glyph is gone at once, like the system tiles
        [tileLayer removeAllAnimations];
        [CATransaction commit];

        // One picture of the whole finished menu, shrunk into the tile at the start.
        [self bcv_beginSnapshotPhase];
        [CATransaction begin];
        [CATransaction setDisableActions: YES];
        [self bcv_applySize: [self bcv_tileRect].size];
        [CATransaction commit];

        BCVAnimateLayer(self.menuSnapshotView.layer, @"opacity", @0.0, @1.0, NO, 0.18, 0.04);
        [self bcv_startTransitionExpanding: YES startProgress: 0.0];
    } else {
        id tileFrom = BCVCurrentValue(tileLayer, @"opacity");
        CGFloat startProgress = [self bcv_currentProgress];

        // Shrinking uses the same single picture (taken now if the menu was at rest).
        if (!self.menuSnapshotView) {
            [self bcv_beginSnapshotPhase];
        }
        id snapshotFrom = BCVCurrentValue(self.menuSnapshotView.layer, @"opacity");

        [CATransaction begin];
        [CATransaction setDisableActions: YES];
        self.menuSnapshotView.layer.opacity = 0.0;
        tileLayer.opacity = 1.0;
        [CATransaction commit];

        BCVAnimateLayer(self.menuSnapshotView.layer, @"opacity", snapshotFrom, @0.0, NO, 0.2, 0);
        BCVAnimateLayer(tileLayer, @"opacity", tileFrom, @1.0, NO, 0.2, 0.05);
        [self bcv_startTransitionExpanding: NO startProgress: startProgress];
    }
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    // If the driver is still running (it follows Control Center's own animation),
    // let it end by itself a moment later; if it is already done this is a no-op.
    if (self.transitionLink) {
        self.transitionExpanding = didTransition;
        __weak BetterCCVPNContentViewController *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BetterCCVPNContentViewController *strongSelf = weakSelf;
            if (strongSelf && strongSelf.transitionLink && strongSelf.expanded == didTransition) {
                [strongSelf bcv_finishTransition];
            }
        });
    } else {
        [self bcv_endSnapshotPhaseShowingLive: didTransition];
    }

    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    if (didTransition) {
        self.tileBackgroundView.layer.opacity = 0.0;
    } else {
        [self.tileBackgroundView bcv_endPress];
        self.tileBackgroundView.layer.opacity = 1.0;
        self.expandedClipView.userInteractionEnabled = NO;
        [self bcv_setListExact: NO animated: NO];
    }
    [CATransaction commit];
    if (!didTransition) {
        [self refreshCollapsedAppearance];
    }
}

- (void)dealloc {
    [self.transitionLink invalidate];
}

- (BOOL)shouldFinishTransitionToExpandedContentModule {
    return YES;
}

// canDismissPresentedContent / dismissPresentedContentAnimated:completion:
// deliberately not implemented - calling their untyped completion block
// crashed the device once. willTransitionToExpandedContentMode: is enough.

- (void)controlCenterWillPresent {
    [self.tileBackgroundView bcv_endPress];
    [self refreshCollapsedAppearance];
}

- (void)controlCenterDidDismiss {
}

- (BOOL)_canShowWhileLocked {
    return YES;
}

@end
