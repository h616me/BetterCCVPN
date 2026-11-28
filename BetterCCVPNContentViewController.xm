#import "BetterCCVPNContentViewController.h"
#import "VPNStore.h"
#import <objc/runtime.h>
#import <objc/message.h>

// Layout metrics measured from the system Wi-Fi menu in Control Center.
static const CGFloat kHeaderHeight = 97.0;
static const CGFloat kRowHeight = 52.0;
static const CGFloat kFooterHeight = 52.0;
static const CGFloat kPanelCornerRadius = 38.0;
static const CGFloat kRowTextInset = 45.0;   // where the row title starts
static const CGFloat kMaxExpandedHeight = 440.0;

static const void *kBCVRowEntryKey = &kBCVRowEntryKey;

static BOOL BCVIsRussian(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject;
    return [lang hasPrefix: @"ru"];
}

static UIColor *BCVBarColor(void) {
    return [UIColor colorWithWhite: 0.06 alpha: 0.94];
}

static UIColor *BCVSeparatorColor(void) {
    return [UIColor colorWithWhite: 1.0 alpha: 0.16];
}

static CGFloat BCVHairline(void) {
    return 1.0 / [UIScreen mainScreen].scale;
}

@interface BetterCCVPNContentViewController ()
@property (nonatomic, strong) UIView *tileBackgroundView;
@property (nonatomic, strong) UIImageView *glyphView;
@property (nonatomic, strong) UIView *expandedContainer;
@property (nonatomic, strong) UILabel *expandedTitleLabel;
@property (nonatomic, strong) UIImageView *headerGlyphView;
@property (nonatomic, strong) UIScrollView *rowScrollView;
@property (nonatomic, strong) UIStackView *rowStack;
@property (nonatomic, strong) UIButton *footerButton;
@property (nonatomic, assign) BOOL expanded;
@end

@implementation BetterCCVPNContentViewController

@synthesize preferredExpandedContentHeight = _preferredExpandedContentHeight;
@synthesize preferredExpandedContentWidth = _preferredExpandedContentWidth;
@synthesize providesOwnPlatter = _providesOwnPlatter;

- (void)loadView {
    self.view = [[UIView alloc] init];
    self.view.backgroundColor = [UIColor clearColor];

    _providesOwnPlatter = NO;
    _preferredExpandedContentWidth = [UIScreen mainScreen].bounds.size.width * 0.856;
    _preferredExpandedContentHeight = kHeaderHeight + kRowHeight + kFooterHeight;

    [self bcv_buildCollapsedContent];
    [self bcv_buildExpandedContent];
    self.expandedContainer.alpha = 0.0;
}

- (void)bcv_buildCollapsedContent {
    self.tileBackgroundView = [[UIView alloc] init];
    self.tileBackgroundView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tileBackgroundView.layer.cornerRadius = 16;
    self.tileBackgroundView.layer.cornerCurve = kCACornerCurveContinuous;
    [self.view addSubview: self.tileBackgroundView];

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
    UIView *container = [[UIView alloc] init];
    container.translatesAutoresizingMaskIntoConstraints = NO;
    container.clipsToBounds = YES;
    container.layer.cornerRadius = kPanelCornerRadius;
    container.layer.cornerCurve = kCACornerCurveContinuous;
    container.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.expandedContainer = container;
    [self.view addSubview: container];

    [NSLayoutConstraint activateConstraints: @[
        [container.leadingAnchor constraintEqualToAnchor: self.view.leadingAnchor],
        [container.trailingAnchor constraintEqualToAnchor: self.view.trailingAnchor],
        [container.topAnchor constraintEqualToAnchor: self.view.topAnchor],
        [container.bottomAnchor constraintEqualToAnchor: self.view.bottomAnchor],
    ]];

    // Dark blurred backdrop for the list area (header and footer sit on top
    // of it with a nearly opaque dark bar, like the system menus).
    UIVisualEffectView *blur = [[UIVisualEffectView alloc]
        initWithEffect: [UIBlurEffect effectWithStyle: UIBlurEffectStyleSystemMaterialDark]];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    blur.userInteractionEnabled = NO;
    [container addSubview: blur];

    UIView *dim = [[UIView alloc] init];
    dim.translatesAutoresizingMaskIntoConstraints = NO;
    dim.backgroundColor = [UIColor colorWithWhite: 0.0 alpha: 0.35];
    dim.userInteractionEnabled = NO;
    [container addSubview: dim];

    // Header: globe + title, centered.
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.backgroundColor = BCVBarColor();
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
    self.footerButton.backgroundColor = BCVBarColor();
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

    // Scrollable list of VPN rows between header and footer.
    self.rowScrollView = [[UIScrollView alloc] init];
    self.rowScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.rowScrollView.showsVerticalScrollIndicator = NO;
    self.rowScrollView.alwaysBounceVertical = NO;
    [container addSubview: self.rowScrollView];

    self.rowStack = [[UIStackView alloc] init];
    self.rowStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.rowStack.axis = UILayoutConstraintAxisVertical;
    self.rowStack.spacing = 0;
    [self.rowScrollView addSubview: self.rowStack];

    [NSLayoutConstraint activateConstraints: @[
        [blur.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [blur.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [blur.topAnchor constraintEqualToAnchor: container.topAnchor],
        [blur.bottomAnchor constraintEqualToAnchor: container.bottomAnchor],

        [dim.leadingAnchor constraintEqualToAnchor: container.leadingAnchor],
        [dim.trailingAnchor constraintEqualToAnchor: container.trailingAnchor],
        [dim.topAnchor constraintEqualToAnchor: container.topAnchor],
        [dim.bottomAnchor constraintEqualToAnchor: container.bottomAnchor],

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
    self.tileBackgroundView.backgroundColor = [[UIColor labelColor] colorWithAlphaComponent: 0.12];
    self.glyphView.tintColor = [UIColor whiteColor];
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
    sender.backgroundColor = [UIColor colorWithWhite: 1.0 alpha: 0.14];
}

- (void)bcv_rowUp:(UIButton *)sender {
    // The footer keeps its bar color; list rows go back to transparent.
    sender.backgroundColor = (sender == self.footerButton) ? BCVBarColor() : [UIColor clearColor];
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
    NSArray<NSString *> *candidates = @[
        @"prefs:root=General&path=VPN",
        @"prefs:root=VPN",
    ];

    BOOL opened = NO;
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL openSel = NSSelectorFromString(@"openSensitiveURL:withOptions:");

    if (workspaceClass && [workspaceClass respondsToSelector: defaultSel]) {
        id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, defaultSel);
        if ([workspace respondsToSelector: openSel]) {
            for (NSString *candidate in candidates) {
                NSURL *url = [NSURL URLWithString: candidate];
                opened = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(workspace, openSel, url, nil);
                if (opened) {
                    break;
                }
            }
        }
    }

    if (!opened) {
        [[UIApplication sharedApplication] openURL: [NSURL URLWithString: candidates.firstObject]
                                           options: @{}
                                 completionHandler: nil];
    }

    // Opening Settings normally closes Control Center on its own; this just
    // makes sure it goes away even if the launch is slow.
    Class ccControllerClass = NSClassFromString(@"SBControlCenterController");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    SEL dismissSel = NSSelectorFromString(@"dismissAnimated:");
    if (ccControllerClass && [ccControllerClass respondsToSelector: sharedSel]) {
        id controller = ((id (*)(id, SEL))objc_msgSend)(ccControllerClass, sharedSel);
        if ([controller respondsToSelector: dismissSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, dismissSel, YES);
        }
    }
}

#pragma mark - CCUIContentModuleContentViewController

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    // Row count has to be fresh before returning, since CC reads
    // preferredExpandedContentHeight right after this to size the panel.
    NSArray<BCVPNEntry *> *entries = [[BCVPNStore sharedStore] availableVPNs];
    NSInteger rowCount = MAX((NSInteger) entries.count, 1);
    CGFloat height = kHeaderHeight + (rowCount * kRowHeight) + kFooterHeight;
    _preferredExpandedContentHeight = MIN(height, kMaxExpandedHeight);

    // The expanded menu draws its own dark panel, like the system menus.
    _providesOwnPlatter = YES;
    return YES;
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    self.expanded = willTransition;

    if (willTransition) {
        [self bcv_rebuildExpandedRows];
        [self.rowScrollView setContentOffset: CGPointZero animated: NO];
    }

    [UIView animateWithDuration: 0.2 animations: ^{
        self.tileBackgroundView.alpha = willTransition ? 0.0 : 1.0;
        self.expandedContainer.alpha = willTransition ? 1.0 : 0.0;
    }];
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    if (!didTransition) {
        _providesOwnPlatter = NO;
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
    [self refreshCollapsedAppearance];
}

- (void)controlCenterDidDismiss {
}

- (BOOL)_canShowWhileLocked {
    return YES;
}

@end
