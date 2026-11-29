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
static const CGFloat kListFallbackAlpha = 0.17;      // used only if the backdrop filter is unavailable
static const CGFloat kPressedAdd = 50.0 / 255.0;     // how much lighter a held tile gets
static const CGFloat kPressedFallbackAlpha = 0.19;   // used only if the backdrop filter is unavailable
static const CGFloat kTileCornerRadius = 22.0;
static const CGFloat kPressedOutset = 0.3;           // held layer slightly overlaps the platter edge (hides its dark rim)
static const CGFloat kFooterHighlightInset = 0.5;    // keeps the footer highlight off the platter's rim
static const CGFloat kPanelCornerRadius = 40.0;      // corner radius of the expanded platter (measured)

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
@property (nonatomic, strong) UIView *listFallbackView;
@property (nonatomic, strong) UIView *expandedContainer;
@property (nonatomic, assign) CGSize collapsedSize;
@property (nonatomic, strong) UILabel *expandedTitleLabel;
@property (nonatomic, strong) UIImageView *headerGlyphView;
@property (nonatomic, strong) UIScrollView *rowScrollView;
@property (nonatomic, strong) UIStackView *rowStack;
@property (nonatomic, strong) UIButton *footerButton;
@property (nonatomic, strong) UIView *footerHighlight;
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
    self.tileBackgroundView = [[BCVTileView alloc] init];
    self.tileBackgroundView.translatesAutoresizingMaskIntoConstraints = NO;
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
        [self.tileBackgroundView.leadingAnchor constraintEqualToAnchor: self.view.leadingAnchor],
        [self.tileBackgroundView.trailingAnchor constraintEqualToAnchor: self.view.trailingAnchor],
        [self.tileBackgroundView.topAnchor constraintEqualToAnchor: self.view.topAnchor],
        [self.tileBackgroundView.bottomAnchor constraintEqualToAnchor: self.view.bottomAnchor],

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
    clip.layer.cornerCurve = kCACornerCurveCircular;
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
    // The touch highlight must follow the platter's rounded bottom corners. The
    // footer is only 52 pt high, which is less than the corner radius, so a
    // corner radius on the button itself would be clamped. Instead the highlight
    // is a taller rounded view hanging off the bottom of the button, and the
    // button clips away the part above the footer.
    self.footerButton.clipsToBounds = YES;
    self.footerHighlight = [[UIView alloc] init];
    self.footerHighlight.translatesAutoresizingMaskIntoConstraints = NO;
    self.footerHighlight.userInteractionEnabled = NO;
    self.footerHighlight.backgroundColor = [UIColor clearColor];
    self.footerHighlight.layer.cornerRadius = kPanelCornerRadius - kFooterHighlightInset;
    self.footerHighlight.layer.cornerCurve = kCACornerCurveCircular;   // the platter corner is a plain circular arc
    self.footerHighlight.layer.maskedCorners = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    [self.footerButton addSubview: self.footerHighlight];
    [NSLayoutConstraint activateConstraints: @[
        [self.footerHighlight.leadingAnchor constraintEqualToAnchor: self.footerButton.leadingAnchor constant: kFooterHighlightInset],
        [self.footerHighlight.trailingAnchor constraintEqualToAnchor: self.footerButton.trailingAnchor constant: -kFooterHighlightInset],
        [self.footerHighlight.bottomAnchor constraintEqualToAnchor: self.footerButton.bottomAnchor constant: -kFooterHighlightInset],
        [self.footerHighlight.heightAnchor constraintEqualToConstant: kPanelCornerRadius * 2.0],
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

    // Darker band behind the list rows (platter minus a constant, like the system menus).
    // The exact (backdrop based) version is only used while the menu is settled;
    // backdrop layers do not follow scaling/clipping, so during the grow/shrink
    // animation a plain translucent layer of nearly the same tone is used instead.
    UIView *listFallback = [[UIView alloc] init];
    listFallback.translatesAutoresizingMaskIntoConstraints = NO;
    listFallback.userInteractionEnabled = NO;
    listFallback.backgroundColor = [UIColor colorWithWhite: 0.0 alpha: kListFallbackAlpha];
    [container addSubview: listFallback];
    self.listFallbackView = listFallback;

    BCVSubtractView *listBackdrop = [[BCVSubtractView alloc]
        initWithShift: -kListSubtract
        fallbackColor: [UIColor colorWithWhite: 0.0 alpha: kListFallbackAlpha]];
    listBackdrop.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview: listBackdrop];
    self.listBackdropView = listBackdrop;
    listBackdrop.hidden = YES;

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

        [listFallback.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [listFallback.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [listFallback.topAnchor constraintEqualToAnchor: header.bottomAnchor],
        [listFallback.bottomAnchor constraintEqualToAnchor: self.footerButton.topAnchor],

        [listBackdrop.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [listBackdrop.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [listBackdrop.topAnchor constraintEqualToAnchor: header.bottomAnchor],
        [listBackdrop.bottomAnchor constraintEqualToAnchor: self.footerButton.topAnchor],

        [self.rowStack.topAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.topAnchor],
        [self.rowStack.bottomAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.bottomAnchor],
        [self.rowStack.leadingAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.leadingAnchor],
        [self.rowStack.trailingAnchor constraintEqualToAnchor: self.rowScrollView.contentLayoutGuide.trailingAnchor],
        [self.rowStack.widthAnchor constraintEqualToAnchor: self.rowScrollView.frameLayoutGuide.widthAnchor],
    ]];
}

- (void)refreshCollapsedAppearance {
    // Same look whether or not a VPN is on: the tile never turns green.
    self.pressedOverlay.alpha = self.tileBackgroundView.pressed ? 1.0 : 0.0;
    self.glyphView.tintColor = [UIColor whiteColor];
}

- (void)bcv_applyTilePressed:(BOOL)pressed {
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
    UIView *target = (sender == self.footerButton) ? self.footerHighlight : sender;
    target.backgroundColor = [UIColor colorWithWhite: 1.0 alpha: 0.14];
}

- (void)bcv_rowUp:(UIButton *)sender {
    UIView *target = (sender == self.footerButton) ? self.footerHighlight : sender;
    target.backgroundColor = [UIColor clearColor];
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

    // Remember how big the collapsed tile is (the menu grows out of it).
    CGSize size = self.view.bounds.size;
    if (!self.expanded && size.width > 1 && size.width < [UIScreen mainScreen].bounds.size.width * 0.5) {
        self.collapsedSize = size;
        if (self.expandedContainer.alpha < 0.01) {
            self.expandedClipView.frame = CGRectMake(0, 0, size.width, size.height);
        }
    }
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

- (void)bcv_setListSettled:(BOOL)settled {
    self.listBackdropView.hidden = !settled;
    self.listFallbackView.hidden = settled;
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    self.expanded = willTransition;
    [self.tileBackgroundView bcv_endPress];
    self.expandedClipView.userInteractionEnabled = willTransition;

    CGRect tileRect = [self bcv_tileRect];
    CGRect finalRect = [self bcv_finalRect];
    CGFloat tileScale = [self bcv_collapsedTransform].a;

    CALayer *clipLayer = self.expandedClipView.layer;
    CALayer *containerLayer = self.expandedContainer.layer;
    CALayer *tileLayer = self.tileBackgroundView.layer;

    [self bcv_setListSettled: NO];

    if (willTransition) {
        [self bcv_rebuildExpandedRows];
        [self.rowScrollView setContentOffset: CGPointZero animated: NO];

        // Final state goes into the model right away (no implicit animations);
        // the grow-out-of-the-tile motion is added as explicit animations.
        [CATransaction begin];
        [CATransaction setDisableActions: YES];
        containerLayer.transform = CATransform3DIdentity;
        self.expandedContainer.bounds = CGRectMake(0, 0, finalRect.size.width, finalRect.size.height);
        containerLayer.position = CGPointZero;
        [self.expandedContainer layoutIfNeeded];
        containerLayer.opacity = 1.0;
        clipLayer.bounds = finalRect;
        clipLayer.position = CGPointZero;
        clipLayer.cornerRadius = kPanelCornerRadius;
        tileLayer.opacity = 0.0;
        [CATransaction commit];

        // The whole menu (clip, content and scale) grows out of the tile as one piece.
        BCVAnimateLayer(clipLayer, @"bounds", [NSValue valueWithCGRect: tileRect], [NSValue valueWithCGRect: finalRect], YES, 0, 0);
        BCVAnimateLayer(clipLayer, @"cornerRadius", @(kTileCornerRadius), @(kPanelCornerRadius), YES, 0, 0);
        BCVAnimateLayer(containerLayer, @"transform.scale", @(tileScale), @1.0, YES, 0, 0);
        BCVAnimateLayer(containerLayer, @"opacity", @0.0, @1.0, NO, 0.18, 0.04);
        BCVAnimateLayer(tileLayer, @"opacity", @1.0, @0.0, NO, 0.12, 0);
    } else {
        id clipFrom = BCVCurrentValue(clipLayer, @"bounds");
        id cornerFrom = BCVCurrentValue(clipLayer, @"cornerRadius");
        id scaleFrom = BCVCurrentValue(containerLayer, @"transform.scale");
        id opacityFrom = BCVCurrentValue(containerLayer, @"opacity");
        id tileFrom = BCVCurrentValue(tileLayer, @"opacity");

        [CATransaction begin];
        [CATransaction setDisableActions: YES];
        clipLayer.bounds = tileRect;
        clipLayer.position = CGPointZero;
        clipLayer.cornerRadius = kTileCornerRadius;
        containerLayer.transform = CATransform3DMakeScale(tileScale, tileScale, 1.0);
        containerLayer.opacity = 0.0;
        tileLayer.opacity = 1.0;
        [CATransaction commit];

        BCVAnimateLayer(clipLayer, @"bounds", clipFrom, [NSValue valueWithCGRect: tileRect], YES, 0, 0);
        BCVAnimateLayer(clipLayer, @"cornerRadius", cornerFrom, @(kTileCornerRadius), YES, 0, 0);
        BCVAnimateLayer(containerLayer, @"transform.scale", scaleFrom, @(tileScale), YES, 0, 0);
        BCVAnimateLayer(containerLayer, @"opacity", opacityFrom, @0.0, NO, 0.15, 0);
        BCVAnimateLayer(tileLayer, @"opacity", tileFrom, @1.0, NO, 0.2, 0.05);
    }
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    if (didTransition) {
        // Settled: the menu is at its final size, exactly.
        self.expandedClipView.layer.bounds = [self bcv_finalRect];
        self.expandedClipView.layer.cornerRadius = kPanelCornerRadius;
        self.expandedContainer.layer.transform = CATransform3DIdentity;
        self.expandedContainer.layer.opacity = 1.0;
        self.tileBackgroundView.layer.opacity = 0.0;
        [self bcv_setListSettled: YES];
    } else {
        [self.tileBackgroundView bcv_endPress];
        self.tileBackgroundView.layer.opacity = 1.0;
        self.expandedContainer.layer.opacity = 0.0;
        self.expandedContainer.layer.transform = [self bcv_collapsedTransformLayer];
        self.expandedClipView.layer.bounds = [self bcv_tileRect];
        self.expandedClipView.layer.cornerRadius = kTileCornerRadius;
        self.expandedClipView.userInteractionEnabled = NO;
    }
    [CATransaction commit];
    if (!didTransition) {
        [self refreshCollapsedAppearance];
    }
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
