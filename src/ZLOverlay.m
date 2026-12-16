//
//  ZLOverlay.m
//  知遥定位 · 可视界面（v1.1.0：无独立 UIWindow，直接挂载到钉钉窗口的穿透浮层）
//
//  为什么不再新建 UIWindow：
//    v1.0.2 实测「完整版（建 UIWindow）钉钉启动闪退；hookonly（不建窗口）正常」，
//    说明钉钉对进程内多出来的 UIWindow / 高 windowLevel 非常敏感。
//    v1.1.0 起把悬浮球和面板作为子视图加进钉钉自己的 keyWindow：
//      - 不创建任何新窗口，不抢 keyWindow，不改状态栏
//      - ZLPassView hitTest 对空白处返回 nil 穿透给钉钉
//      - 文本输入直接使用钉钉窗口的键盘
//      - ZLOverlayController 定时确认宿主仍在自己窗口最上层（不抢弹窗/模态）
//
//  界面：
//    - 悬浮球「遥」：可拖动，点按展开面板
//    - 面板：标题栏（可拖动）+ 分段页签「定位 / 更新日志 / 关于」
//    - 定位页：状态卡片、纬度/经度/精度输入、应用并开启 / 停止还原、常用地点（点按应用、长按删除）
//    - 更新日志页 / 关于页（作者：知遥）
//

#import "ZLOverlay.h"
#import "ZLCommon.h"
#import "ZLConfig.h"
#import "ZLLocation.h"
#import "ZLAdvanced.h"
#import <QuartzCore/QuartzCore.h>
#import <MapKit/MapKit.h>

#define ZL_PANEL_W 322.0
#define ZL_PANEL_H 566.0
#define ZL_BUBBLE   58.0
#define ZL_MAP_W   322.0
#define ZL_MAP_H   500.0

#pragma mark - 颜色与控件工厂

static UIColor *ZLHex(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:alpha];
}

static UIColor *ZLAccentColor(void) { return ZLHex(0x2ED47A, 1.0); }
static UIColor *ZLCardColor(void)   { return ZLHex(0x11141A, 0.97); }
static UIColor *ZLCard2Color(void)  { return ZLHex(0x1B2029, 1.0); }
static UIColor *ZLTextColor(void)   { return ZLHex(0xF3F5F8, 1.0); }
static UIColor *ZLSubColor(void)    { return ZLHex(0x93A0AF, 1.0); }

static UILabel *ZLMakeLabel(NSString *text, UIFont *font, UIColor *color) {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = font;
    label.textColor = color;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}

static UIButton *ZLMakeButton(NSString *title, UIColor *bg, UIColor *fg, CGFloat radius) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [button setTitleColor:fg forState:UIControlStateNormal];
    button.backgroundColor = bg;
    button.layer.cornerRadius = radius;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    return button;
}

#pragma mark - 浮层宿主视图

/// 宿主在钉钉窗口内，全屏透明；面板/悬浮球以外的空白区域返回 nil 让触摸穿透给钉钉
@interface ZLPassView : UIView <UITextFieldDelegate, MKMapViewDelegate>
- (void)reloadState;
@end

@interface ZLPassView ()

@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIView *bubble;
@property (nonatomic, strong) UISegmentedControl *segment;
@property (nonatomic, strong) UIView *pagesView;
@property (nonatomic, copy) NSArray<UIView *> *pageViews;

@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *coordLabel;
@property (nonatomic, strong) UILabel *accLabel;
@property (nonatomic, strong) UITextField *latField;
@property (nonatomic, strong) UITextField *lngField;
@property (nonatomic, strong) UITextField *accField;
@property (nonatomic, strong) UIButton *applyButton;
@property (nonatomic, strong) UIButton *stopButton;
@property (nonatomic, strong) UIStackView *presetStack;

// 地图选点（首次使用时才创建 MKMapView）
@property (nonatomic, strong) UIView *mapContainer;
@property (nonatomic, strong) MKMapView *mapView;
@property (nonatomic, strong) UILabel *mapCoordLabel;
@property (nonatomic, assign) CGPoint mapCenter;

// 增强页（v1.3.0 / v1.4.0）
@property (nonatomic, strong) UISwitch *antiRecallSwitch;
@property (nonatomic, strong) UILabel *antiRecallStatusLabel;
@property (nonatomic, strong) UISwitch *redPacketSwitch;
@property (nonatomic, strong) UISwitch *redPacketOwnerSwitch;
@property (nonatomic, strong) UILabel *redPacketStatusLabel;
@property (nonatomic, strong) UISwitch *autoCollectSwitch;
@property (nonatomic, strong) UILabel *autoCollectStatusLabel;
@property (nonatomic, strong) UISwitch *autoReplySwitch;
@property (nonatomic, strong) UITextField *autoReplyKeywordField;
@property (nonatomic, strong) UITextField *autoReplyContentField;
@property (nonatomic, strong) UITextField *autoReplyCooldownField;
@property (nonatomic, strong) UILabel *autoReplyStatusLabel;
@property (nonatomic, strong) UITextField *autoWebhookField;
@property (nonatomic, strong) UITextField *autoContentField;
@property (nonatomic, strong) UITextField *autoIntervalField;
@property (nonatomic, strong) UILabel *autoSendStatusLabel;

@property (nonatomic, assign) BOOL collapsed;
@property (nonatomic, assign) BOOL failed;
@property (nonatomic, assign) CGPoint panelCenter;
@property (nonatomic, assign) CGPoint bubbleCenter;

@end

@implementation ZLPassView

@synthesize collapsed = _collapsed;

#pragma mark 生命周期

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _collapsed = YES;
        @try {
            ZLInstallAdvancedHooks();
            [self buildPanel];
            [self buildBubble];
            [self applyTabIndex:0];
            [self reloadState];
            [self applyCollapsedState];
            ZLSyncAutoSendTimer();
        } @catch (__unused NSException *exception) {
            for (UIView *view in [self.subviews copy]) {
                [view removeFromSuperview];
            }
            self.panel = nil;
            self.bubble = nil;
            self.failed = YES;
        }
    }
    return self;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *view = [super hitTest:point withEvent:event];
    return view == self ? nil : view;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0) {
        return;
    }
    if (self.panelCenter.x == 0.0 && self.panelCenter.y == 0.0) {
        self.panelCenter = CGPointMake(size.width / 2.0, size.height / 2.0);
        self.bubbleCenter = CGPointMake(size.width - 40.0, size.height * 0.62);
    }
    self.panel.bounds = CGRectMake(0, 0, ZL_PANEL_W, ZL_PANEL_H);
    self.panel.center = [self clampedPanelCenter];
    self.bubble.bounds = CGRectMake(0, 0, ZL_BUBBLE, ZL_BUBBLE);
    self.bubble.center = [self clampedBubbleCenter];
    if (self.mapContainer) {
        if (self.mapCenter.x == 0.0 && self.mapCenter.y == 0.0) {
            self.mapCenter = self.panelCenter;
        }
        self.mapContainer.bounds = CGRectMake(0, 0, ZL_MAP_W, ZL_MAP_H);
        self.mapContainer.center = [self clampedMapCenter];
    }
}

- (CGPoint)clampedMapCenter {
    CGSize size = self.bounds.size;
    CGFloat halfW = ZL_MAP_W / 2.0;
    CGFloat halfH = ZL_MAP_H / 2.0;
    CGFloat x = MAX(halfW + 4.0, MIN(size.width - halfW - 4.0, self.mapCenter.x));
    CGFloat y = MAX(halfH + 4.0, MIN(size.height - halfH - 4.0, self.mapCenter.y));
    return CGPointMake(x, y);
}

- (CGPoint)clampedPanelCenter {
    CGSize size = self.bounds.size;
    CGFloat halfW = ZL_PANEL_W / 2.0;
    CGFloat halfH = ZL_PANEL_H / 2.0;
    CGFloat x = MAX(halfW + 4.0, MIN(size.width - halfW - 4.0, self.panelCenter.x));
    CGFloat y = MAX(halfH + 4.0, MIN(size.height - halfH - 4.0, self.panelCenter.y));
    return CGPointMake(x, y);
}

- (CGPoint)clampedBubbleCenter {
    CGSize size = self.bounds.size;
    CGFloat half = ZL_BUBBLE / 2.0;
    CGFloat x = MAX(half + 6.0, MIN(size.width - half - 6.0, self.bubbleCenter.x));
    CGFloat y = MAX(half + 44.0, MIN(size.height - half - 34.0, self.bubbleCenter.y));
    return CGPointMake(x, y);
}

#pragma mark 构建：面板

- (void)buildPanel {
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ZL_PANEL_W, ZL_PANEL_H)];
    panel.backgroundColor = ZLCardColor();
    panel.layer.cornerRadius = 20;
    panel.layer.cornerCurve = kCACornerCurveContinuous;
    panel.layer.borderWidth = 0.8;
    panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    panel.layer.shadowColor = [UIColor blackColor].CGColor;
    panel.layer.shadowOpacity = 0.45;
    panel.layer.shadowRadius = 22;
    panel.layer.shadowOffset = CGSizeMake(0, 10);
    panel.translatesAutoresizingMaskIntoConstraints = YES;
    [self addSubview:panel];
    self.panel = panel;

    // ---- 顶部标题栏（可拖动） ----
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:header];

    UILabel *titleLabel = ZLMakeLabel(@"知遥定位", [UIFont systemFontOfSize:17 weight:UIFontWeightBold], ZLTextColor());
    [header addSubview:titleLabel];

    UILabel *versionLabel = ZLMakeLabel([NSString stringWithFormat:@"v%@", ZL_VERSION],
                                        [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium],
                                        ZLSubColor());
    [header addSubview:versionLabel];

    UIButton *collapseButton = [UIButton buttonWithType:UIButtonTypeCustom];
    collapseButton.translatesAutoresizingMaskIntoConstraints = NO;
    [collapseButton setTitle:@"—" forState:UIControlStateNormal];
    [collapseButton setTitleColor:ZLSubColor() forState:UIControlStateNormal];
    collapseButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    collapseButton.backgroundColor = ZLCard2Color();
    collapseButton.layer.cornerRadius = 13;
    collapseButton.layer.cornerCurve = kCACornerCurveContinuous;
    [collapseButton addTarget:self action:@selector(collapseTapped) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:collapseButton];

    UIPanGestureRecognizer *headerPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(headerPanned:)];
    [header addGestureRecognizer:headerPan];

    // ---- 分段页签 ----
    UISegmentedControl *segment = [[UISegmentedControl alloc] initWithItems:@[@"定位", @"增强", @"更新日志", @"关于"]];
    segment.translatesAutoresizingMaskIntoConstraints = NO;
    segment.selectedSegmentIndex = 0;
    segment.selectedSegmentTintColor = ZLAccentColor();
    segment.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    [segment setTitleTextAttributes:@{
        NSForegroundColorAttributeName : [UIColor blackColor],
        NSFontAttributeName : [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
    } forState:UIControlStateSelected];
    [segment setTitleTextAttributes:@{
        NSForegroundColorAttributeName : ZLSubColor(),
        NSFontAttributeName : [UIFont systemFontOfSize:13 weight:UIFontWeightMedium],
    } forState:UIControlStateNormal];
    [segment addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    [panel addSubview:segment];
    self.segment = segment;

    // ---- 页面容器 ----
    UIView *pages = [[UIView alloc] init];
    pages.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:pages];
    self.pagesView = pages;

    NSArray<UIView *> *pageViews = @[
        [self buildLocationPage],
        [self buildEnhancePage],
        [self buildLogPage],
        [self buildAboutPage],
    ];
    for (UIView *page in pageViews) {
        page.translatesAutoresizingMaskIntoConstraints = NO;
        [pages addSubview:page];
        [NSLayoutConstraint activateConstraints:@[
            [page.topAnchor constraintEqualToAnchor:pages.topAnchor],
            [page.leadingAnchor constraintEqualToAnchor:pages.leadingAnchor],
            [page.trailingAnchor constraintEqualToAnchor:pages.trailingAnchor],
            [page.bottomAnchor constraintEqualToAnchor:pages.bottomAnchor],
        ]];
    }
    self.pageViews = pageViews;

    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [header.heightAnchor constraintEqualToConstant:46],

        [titleLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [titleLabel.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [versionLabel.leadingAnchor constraintEqualToAnchor:titleLabel.trailingAnchor constant:6],
        [versionLabel.centerYAnchor constraintEqualToAnchor:header.centerYAnchor constant:1],
        [collapseButton.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-12],
        [collapseButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [collapseButton.widthAnchor constraintEqualToConstant:30],
        [collapseButton.heightAnchor constraintEqualToConstant:26],

        [segment.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:0],
        [segment.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:14],
        [segment.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-14],
        [segment.heightAnchor constraintEqualToConstant:34],

        [pages.topAnchor constraintEqualToAnchor:segment.bottomAnchor constant:6],
        [pages.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [pages.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [pages.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor],
    ]];
}

#pragma mark 构建：定位页

- (UIToolbar *)keyboardToolbar {
    UIToolbar *toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, UIScreen.mainScreen.bounds.size.width, 44)];
    toolbar.barStyle = UIBarStyleBlack;
    toolbar.translucent = YES;
    toolbar.tintColor = ZLAccentColor();
    UIBarButtonItem *space = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                                                           target:nil
                                                                           action:nil];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithTitle:@"完成"
                                                             style:UIBarButtonItemStyleDone
                                                            target:self
                                                            action:@selector(dismissKeyboard)];
    done.tintColor = ZLAccentColor();
    toolbar.items = @[space, done];
    return toolbar;
}

- (UITextField *)makeField:(NSString *)placeholder {
    return [self makeField:placeholder keyboard:UIKeyboardTypeDecimalPad];
}

- (UITextField *)makeField:(NSString *)placeholder keyboard:(UIKeyboardType)keyboard {
    UITextField *field = [[UITextField alloc] init];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    field.layer.cornerRadius = 9;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.layer.borderWidth = 0.6;
    field.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    field.textColor = ZLTextColor();
    field.tintColor = ZLAccentColor();
    field.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightMedium];
    field.keyboardType = keyboard;
    field.returnKeyType = UIReturnKeyDone;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.delegate = self;
    field.attributedPlaceholder = [[NSAttributedString alloc] initWithString:placeholder attributes:@{
        NSForegroundColorAttributeName : ZLHex(0x6B7480, 1.0),
        NSFontAttributeName : [UIFont systemFontOfSize:12 weight:UIFontWeightRegular],
    }];
    UIView *leftPad = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 40)];
    field.leftView = leftPad;
    field.leftViewMode = UITextFieldViewModeAlways;
    field.inputAccessoryView = [self keyboardToolbar];
    return field;
}

- (UIScrollView *)wrapScrollPageWithStack:(UIStackView *)stack {
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.showsVerticalScrollIndicator = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    scroll.backgroundColor = [UIColor clearColor];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:10],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:14],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-14],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-12],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-28],
    ]];
    return scroll;
}

- (UIScrollView *)buildLocationPage {
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    // ---- 状态卡片 ----
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = ZLCard2Color();
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    [stack addArrangedSubview:card];

    UIView *dot = [[UIView alloc] init];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.layer.cornerRadius = 4.5;
    dot.backgroundColor = ZLHex(0x5A6472, 1.0);
    [card addSubview:dot];

    UILabel *statusLabel = ZLMakeLabel(@"未开启 · 使用真实位置",
                                       [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold],
                                       ZLTextColor());
    [card addSubview:statusLabel];

    UILabel *accLabel = ZLMakeLabel(@"±10 m",
                                    [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular],
                                    ZLSubColor());
    accLabel.textAlignment = NSTextAlignmentRight;
    [card addSubview:accLabel];

    UILabel *coordLabel = ZLMakeLabel(@"39.908722, 116.397499",
                                      [UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightMedium],
                                      ZLTextColor());
    coordLabel.adjustsFontSizeToFitWidth = YES;
    coordLabel.minimumScaleFactor = 0.75;
    [card addSubview:coordLabel];

    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintEqualToConstant:74],
        [dot.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [dot.topAnchor constraintEqualToAnchor:card.topAnchor constant:15],
        [dot.widthAnchor constraintEqualToConstant:9],
        [dot.heightAnchor constraintEqualToConstant:9],
        [statusLabel.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:8],
        [statusLabel.centerYAnchor constraintEqualToAnchor:dot.centerYAnchor],
        [accLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [accLabel.centerYAnchor constraintEqualToAnchor:statusLabel.centerYAnchor],
        [coordLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [coordLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [coordLabel.topAnchor constraintEqualToAnchor:statusLabel.bottomAnchor constant:10],
    ]];
    self.statusDot = dot;
    self.statusLabel = statusLabel;
    self.accLabel = accLabel;
    self.coordLabel = coordLabel;

    // ---- 地图选点按钮 ----
    UIButton *mapButton = ZLMakeButton(@"地图选点 · 拖动地图选择位置", ZLHex(0x1B2029, 1.0), ZLAccentColor(), 11);
    mapButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    mapButton.layer.borderWidth = 1.0;
    mapButton.layer.borderColor = ZLHex(0x2ED47A, 0.55).CGColor;
    [mapButton.heightAnchor constraintEqualToConstant:36].active = YES;
    [mapButton addTarget:self action:@selector(mapButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:mapButton];

    // ---- 输入区 ----
    UILabel *inputTitle = ZLMakeLabel(@"纬度 / 经度 / 精度（米）",
                                      [UIFont systemFontOfSize:11 weight:UIFontWeightMedium],
                                      ZLSubColor());
    [stack addArrangedSubview:inputTitle];

    UITextField *latField = [self makeField:@"纬度"];
    latField.text = @"39.908722";
    UITextField *lngField = [self makeField:@"经度"];
    lngField.text = @"116.397499";
    UITextField *accField = [self makeField:@"精度"];
    accField.text = @"10";
    self.latField = latField;
    self.lngField = lngField;
    self.accField = accField;

    UIStackView *inputRow = [[UIStackView alloc] initWithArrangedSubviews:@[latField, lngField, accField]];
    inputRow.axis = UILayoutConstraintAxisHorizontal;
    inputRow.spacing = 8;
    inputRow.distribution = UIStackViewDistributionFill;
    inputRow.alignment = UIStackViewAlignmentFill;
    inputRow.translatesAutoresizingMaskIntoConstraints = NO;
    [inputRow.heightAnchor constraintEqualToConstant:40].active = YES;
    [accField.widthAnchor constraintEqualToConstant:62].active = YES;
    [latField.widthAnchor constraintEqualToAnchor:lngField.widthAnchor].active = YES;
    [stack addArrangedSubview:inputRow];

    // ---- 操作按钮 ----
    UIButton *applyButton = ZLMakeButton(@"应用并开启", ZLAccentColor(), [UIColor blackColor], 11);
    [applyButton addTarget:self action:@selector(applyTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *stopButton = ZLMakeButton(@"停止还原", ZLHex(0x252B36, 1.0), ZLTextColor(), 11);
    [stopButton addTarget:self action:@selector(stopTapped) forControlEvents:UIControlEventTouchUpInside];
    self.applyButton = applyButton;
    self.stopButton = stopButton;

    UIStackView *buttonRow = [[UIStackView alloc] initWithArrangedSubviews:@[applyButton, stopButton]];
    buttonRow.axis = UILayoutConstraintAxisHorizontal;
    buttonRow.spacing = 10;
    buttonRow.distribution = UIStackViewDistributionFillEqually;
    buttonRow.translatesAutoresizingMaskIntoConstraints = NO;
    [buttonRow.heightAnchor constraintEqualToConstant:42].active = YES;
    [stack addArrangedSubview:buttonRow];

    UILabel *hint = ZLMakeLabel(@"点「应用并开启」立即生效；点右上角「—」收成悬浮球。",
                                [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                ZLSubColor());
    hint.numberOfLines = 0;
    [stack addArrangedSubview:hint];

    // ---- 常用地点 ----
    UILabel *presetTitle = ZLMakeLabel(@"常用地点",
                                       [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                       ZLTextColor());
    UILabel *presetHint = ZLMakeLabel(@"点按应用 · 长按删除",
                                      [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                      ZLSubColor());
    presetHint.textAlignment = NSTextAlignmentRight;
    [presetTitle setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [presetHint setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *presetHeader = [[UIStackView alloc] initWithArrangedSubviews:@[presetTitle, presetHint]];
    presetHeader.axis = UILayoutConstraintAxisHorizontal;
    presetHeader.alignment = UIStackViewAlignmentCenter;
    presetHeader.translatesAutoresizingMaskIntoConstraints = NO;
    [stack addArrangedSubview:presetHeader];

    UIStackView *presetStack = [[UIStackView alloc] init];
    presetStack.axis = UILayoutConstraintAxisVertical;
    presetStack.spacing = 8;
    presetStack.alignment = UIStackViewAlignmentFill;
    presetStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.presetStack = presetStack;
    [stack addArrangedSubview:presetStack];

    UIButton *addPresetButton = ZLMakeButton(@"＋ 将当前坐标保存为预设", [UIColor clearColor], ZLSubColor(), 9);
    addPresetButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    addPresetButton.layer.borderWidth = 1.0;
    addPresetButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    [addPresetButton.heightAnchor constraintEqualToConstant:36].active = YES;
    [addPresetButton addTarget:self action:@selector(addPresetTapped) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:addPresetButton];

    UILabel *footer = ZLMakeLabel([NSString stringWithFormat:@"作者：%@  ·  v%@", ZL_AUTHOR, ZL_VERSION],
                                  [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                  ZLHex(0x5F6B7A, 1.0));
    footer.textAlignment = NSTextAlignmentCenter;
    [stack addArrangedSubview:footer];

    return [self wrapScrollPageWithStack:stack];
}

#pragma mark 构建：增强页（防撤回 / 自动发消息 / 诊断）

- (UIScrollView *)buildEnhancePage {
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    // ---- 消息防撤回 ----
    UILabel *antiTitle = ZLMakeLabel(@"消息防撤回",
                                     [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                     ZLTextColor());
    [stack addArrangedSubview:antiTitle];

    UIView *antiCard = [[UIView alloc] init];
    antiCard.translatesAutoresizingMaskIntoConstraints = NO;
    antiCard.backgroundColor = ZLCard2Color();
    antiCard.layer.cornerRadius = 12;
    antiCard.layer.cornerCurve = kCACornerCurveContinuous;
    [stack addArrangedSubview:antiCard];

    UILabel *antiLabel = ZLMakeLabel(@"对方撤回消息时保留原消息内容",
                                     [UIFont systemFontOfSize:13 weight:UIFontWeightMedium],
                                     ZLTextColor());
    antiLabel.adjustsFontSizeToFitWidth = YES;
    antiLabel.minimumScaleFactor = 0.75;
    [antiCard addSubview:antiLabel];

    UISwitch *antiSwitch = [[UISwitch alloc] init];
    antiSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    antiSwitch.onTintColor = ZLAccentColor();
    antiSwitch.transform = CGAffineTransformMakeScale(0.8, 0.8);
    [antiSwitch addTarget:self action:@selector(antiRecallChanged:) forControlEvents:UIControlEventValueChanged];
    [antiCard addSubview:antiSwitch];
    self.antiRecallSwitch = antiSwitch;

    [NSLayoutConstraint activateConstraints:@[
        [antiCard.heightAnchor constraintEqualToConstant:48],
        [antiLabel.leadingAnchor constraintEqualToAnchor:antiCard.leadingAnchor constant:12],
        [antiLabel.trailingAnchor constraintLessThanOrEqualToAnchor:antiSwitch.leadingAnchor constant:-6],
        [antiLabel.centerYAnchor constraintEqualToAnchor:antiCard.centerYAnchor],
        [antiSwitch.trailingAnchor constraintEqualToAnchor:antiCard.trailingAnchor constant:-10],
        [antiSwitch.centerYAnchor constraintEqualToAnchor:antiCard.centerYAnchor],
    ]];

    UILabel *antiStatus = ZLMakeLabel(@"", [UIFont systemFontOfSize:11 weight:UIFontWeightRegular], ZLSubColor());
    antiStatus.numberOfLines = 0;
    [stack addArrangedSubview:antiStatus];
    self.antiRecallStatusLabel = antiStatus;

    // ---- 自动抢红包 ----
    UILabel *redTitle = ZLMakeLabel(@"自动抢红包",
                                    [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                    ZLTextColor());
    [stack addArrangedSubview:redTitle];

    UIView *redRow1 = [[UIView alloc] init];
    redRow1.translatesAutoresizingMaskIntoConstraints = NO;
    redRow1.backgroundColor = ZLCard2Color();
    redRow1.layer.cornerRadius = 12;
    redRow1.layer.cornerCurve = kCACornerCurveContinuous;
    [stack addArrangedSubview:redRow1];

    UILabel *redLabel1 = ZLMakeLabel(@"自动领取红包（群 / 个人 / 节日）",
                                     [UIFont systemFontOfSize:13 weight:UIFontWeightMedium],
                                     ZLTextColor());
    redLabel1.adjustsFontSizeToFitWidth = YES;
    redLabel1.minimumScaleFactor = 0.75;
    [redRow1 addSubview:redLabel1];

    UISwitch *redSwitch = [[UISwitch alloc] init];
    redSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    redSwitch.onTintColor = ZLAccentColor();
    redSwitch.transform = CGAffineTransformMakeScale(0.8, 0.8);
    [redSwitch addTarget:self action:@selector(redPacketChanged:) forControlEvents:UIControlEventValueChanged];
    [redRow1 addSubview:redSwitch];
    self.redPacketSwitch = redSwitch;

    [NSLayoutConstraint activateConstraints:@[
        [redRow1.heightAnchor constraintEqualToConstant:44],
        [redLabel1.leadingAnchor constraintEqualToAnchor:redRow1.leadingAnchor constant:12],
        [redLabel1.trailingAnchor constraintLessThanOrEqualToAnchor:redSwitch.leadingAnchor constant:-6],
        [redLabel1.centerYAnchor constraintEqualToAnchor:redRow1.centerYAnchor],
        [redSwitch.trailingAnchor constraintEqualToAnchor:redRow1.trailingAnchor constant:-10],
        [redSwitch.centerYAnchor constraintEqualToAnchor:redRow1.centerYAnchor],
    ]];

    UIView *redRow2 = [[UIView alloc] init];
    redRow2.translatesAutoresizingMaskIntoConstraints = NO;
    redRow2.backgroundColor = ZLCard2Color();
    redRow2.layer.cornerRadius = 12;
    redRow2.layer.cornerCurve = kCACornerCurveContinuous;
    [stack addArrangedSubview:redRow2];

    UILabel *redLabel2 = ZLMakeLabel(@"包含自己发出的红包",
                                     [UIFont systemFontOfSize:13 weight:UIFontWeightMedium],
                                     ZLTextColor());
    [redRow2 addSubview:redLabel2];

    UISwitch *redOwnerSwitch = [[UISwitch alloc] init];
    redOwnerSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    redOwnerSwitch.onTintColor = ZLAccentColor();
    redOwnerSwitch.transform = CGAffineTransformMakeScale(0.8, 0.8);
    [redOwnerSwitch addTarget:self action:@selector(redPacketOwnerChanged:) forControlEvents:UIControlEventValueChanged];
    [redRow2 addSubview:redOwnerSwitch];
    self.redPacketOwnerSwitch = redOwnerSwitch;

    [NSLayoutConstraint activateConstraints:@[
        [redRow2.heightAnchor constraintEqualToConstant:44],
        [redLabel2.leadingAnchor constraintEqualToAnchor:redRow2.leadingAnchor constant:12],
        [redLabel2.centerYAnchor constraintEqualToAnchor:redRow2.centerYAnchor],
        [redOwnerSwitch.trailingAnchor constraintEqualToAnchor:redRow2.trailingAnchor constant:-10],
        [redOwnerSwitch.centerYAnchor constraintEqualToAnchor:redRow2.centerYAnchor],
    ]];

    UILabel *redStatus = ZLMakeLabel(@"", [UIFont systemFontOfSize:11 weight:UIFontWeightRegular], ZLSubColor());
    redStatus.numberOfLines = 0;
    [stack addArrangedSubview:redStatus];
    self.redPacketStatusLabel = redStatus;

    // ---- 自动收款 ----
    UILabel *collectTitle = ZLMakeLabel(@"自动收款",
                                        [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                        ZLTextColor());
    [stack addArrangedSubview:collectTitle];

    UIView *collectRow = [[UIView alloc] init];
    collectRow.translatesAutoresizingMaskIntoConstraints = NO;
    collectRow.backgroundColor = ZLCard2Color();
    collectRow.layer.cornerRadius = 12;
    collectRow.layer.cornerCurve = kCACornerCurveContinuous;
    [stack addArrangedSubview:collectRow];

    UILabel *collectLabel = ZLMakeLabel(@"聊天页出现「确认收款」时自动点击",
                                        [UIFont systemFontOfSize:13 weight:UIFontWeightMedium],
                                        ZLTextColor());
    collectLabel.adjustsFontSizeToFitWidth = YES;
    collectLabel.minimumScaleFactor = 0.75;
    [collectRow addSubview:collectLabel];

    UISwitch *collectSwitch = [[UISwitch alloc] init];
    collectSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    collectSwitch.onTintColor = ZLAccentColor();
    collectSwitch.transform = CGAffineTransformMakeScale(0.8, 0.8);
    [collectSwitch addTarget:self action:@selector(autoCollectChanged:) forControlEvents:UIControlEventValueChanged];
    [collectRow addSubview:collectSwitch];
    self.autoCollectSwitch = collectSwitch;

    [NSLayoutConstraint activateConstraints:@[
        [collectRow.heightAnchor constraintEqualToConstant:44],
        [collectLabel.leadingAnchor constraintEqualToAnchor:collectRow.leadingAnchor constant:12],
        [collectLabel.trailingAnchor constraintLessThanOrEqualToAnchor:collectSwitch.leadingAnchor constant:-6],
        [collectLabel.centerYAnchor constraintEqualToAnchor:collectRow.centerYAnchor],
        [collectSwitch.trailingAnchor constraintEqualToAnchor:collectRow.trailingAnchor constant:-10],
        [collectSwitch.centerYAnchor constraintEqualToAnchor:collectRow.centerYAnchor],
    ]];

    UILabel *collectStatus = ZLMakeLabel(@"", [UIFont systemFontOfSize:11 weight:UIFontWeightRegular], ZLSubColor());
    collectStatus.numberOfLines = 0;
    [stack addArrangedSubview:collectStatus];
    self.autoCollectStatusLabel = collectStatus;

    UILabel *collectHint = ZLMakeLabel(@"仅在钉钉前台、聊天页出现「确认收款 / 立即收款 / 确认收钱」按钮时生效（实验性）。",
                                       [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                       ZLHex(0x5F6B7A, 1.0));
    collectHint.numberOfLines = 0;
    [stack addArrangedSubview:collectHint];

    // ---- 自动回复 ----
    UILabel *replyTitle = ZLMakeLabel(@"收到消息自动回复（实验性）",
                                      [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                      ZLTextColor());
    [stack addArrangedSubview:replyTitle];

    UIView *replyRow = [[UIView alloc] init];
    replyRow.translatesAutoresizingMaskIntoConstraints = NO;
    replyRow.backgroundColor = ZLCard2Color();
    replyRow.layer.cornerRadius = 12;
    replyRow.layer.cornerCurve = kCACornerCurveContinuous;
    [stack addArrangedSubview:replyRow];

    UILabel *replyLabel = ZLMakeLabel(@"钉钉收到新消息时自动回复",
                                      [UIFont systemFontOfSize:13 weight:UIFontWeightMedium],
                                      ZLTextColor());
    replyLabel.adjustsFontSizeToFitWidth = YES;
    replyLabel.minimumScaleFactor = 0.75;
    [replyRow addSubview:replyLabel];

    UISwitch *replySwitch = [[UISwitch alloc] init];
    replySwitch.translatesAutoresizingMaskIntoConstraints = NO;
    replySwitch.onTintColor = ZLAccentColor();
    replySwitch.transform = CGAffineTransformMakeScale(0.8, 0.8);
    [replySwitch addTarget:self action:@selector(autoReplyChanged:) forControlEvents:UIControlEventValueChanged];
    [replyRow addSubview:replySwitch];
    self.autoReplySwitch = replySwitch;

    [NSLayoutConstraint activateConstraints:@[
        [replyRow.heightAnchor constraintEqualToConstant:44],
        [replyLabel.leadingAnchor constraintEqualToAnchor:replyRow.leadingAnchor constant:12],
        [replyLabel.trailingAnchor constraintLessThanOrEqualToAnchor:replySwitch.leadingAnchor constant:-6],
        [replyLabel.centerYAnchor constraintEqualToAnchor:replyRow.centerYAnchor],
        [replySwitch.trailingAnchor constraintEqualToAnchor:replyRow.trailingAnchor constant:-10],
        [replySwitch.centerYAnchor constraintEqualToAnchor:replyRow.centerYAnchor],
    ]];

    UITextField *replyKeywordsField = [self makeField:@"触发关键词（逗号分隔，留空=所有文本消息）"
                                             keyboard:UIKeyboardTypeDefault];
    replyKeywordsField.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    [replyKeywordsField.heightAnchor constraintEqualToConstant:40].active = YES;
    self.autoReplyKeywordField = replyKeywordsField;
    [stack addArrangedSubview:replyKeywordsField];

    UITextField *replyContentField = [self makeField:@"回复内容（留空默认：收到，稍后回复你）"
                                            keyboard:UIKeyboardTypeDefault];
    replyContentField.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    [replyContentField.heightAnchor constraintEqualToConstant:40].active = YES;
    self.autoReplyContentField = replyContentField;
    [stack addArrangedSubview:replyContentField];

    UITextField *replyCooldownField = [self makeField:@"同一会话冷却秒数（默认 10）"
                                             keyboard:UIKeyboardTypeDecimalPad];
    [replyCooldownField.heightAnchor constraintEqualToConstant:40].active = YES;
    self.autoReplyCooldownField = replyCooldownField;
    [stack addArrangedSubview:replyCooldownField];

    UIButton *saveReplyButton = ZLMakeButton(@"保存回复设置并开启", ZLAccentColor(), [UIColor blackColor], 11);
    [saveReplyButton addTarget:self action:@selector(autoReplySaveTapped) forControlEvents:UIControlEventTouchUpInside];
    [saveReplyButton.heightAnchor constraintEqualToConstant:38].active = YES;
    [stack addArrangedSubview:saveReplyButton];

    UILabel *replyStatus = ZLMakeLabel(@"", [UIFont systemFontOfSize:11 weight:UIFontWeightRegular], ZLSubColor());
    replyStatus.numberOfLines = 0;
    [stack addArrangedSubview:replyStatus];
    self.autoReplyStatusLabel = replyStatus;

    UILabel *replyHint = ZLMakeLabel(@"只回复别人发来的文本消息（按关键词过滤、同会话冷却、消息去重）；不会回复自己。若「发送接口」显示未找到，请导出诊断发给作者适配钉钉 9.0.2。",
                                     [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                     ZLHex(0x5F6B7A, 1.0));
    replyHint.numberOfLines = 0;
    [stack addArrangedSubview:replyHint];

    // ---- 自动发消息 ----
    UILabel *autoTitle = ZLMakeLabel(@"自动发消息（钉钉群机器人 Webhook）",
                                     [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                     ZLTextColor());
    [stack addArrangedSubview:autoTitle];

    UITextField *webhookField = [self makeField:@"Webhook 地址 https://oapi.dingtalk.com/robot/send?access_token=…"
                                       keyboard:UIKeyboardTypeURL];
    webhookField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    webhookField.autocorrectionType = UITextAutocorrectionTypeNo;
    webhookField.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    [webhookField.heightAnchor constraintEqualToConstant:40].active = YES;
    self.autoWebhookField = webhookField;
    [stack addArrangedSubview:webhookField];

    UITextField *contentField = [self makeField:@"发送内容（机器人安全设置含关键词时需带上关键词）"
                                       keyboard:UIKeyboardTypeDefault];
    contentField.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    [contentField.heightAnchor constraintEqualToConstant:40].active = YES;
    self.autoContentField = contentField;
    [stack addArrangedSubview:contentField];

    UITextField *intervalField = [self makeField:@"发送间隔（秒，≥10，默认 60）"
                                        keyboard:UIKeyboardTypeDecimalPad];
    [intervalField.heightAnchor constraintEqualToConstant:40].active = YES;
    self.autoIntervalField = intervalField;
    [stack addArrangedSubview:intervalField];

    UIButton *saveAuto = ZLMakeButton(@"保存并开启", ZLAccentColor(), [UIColor blackColor], 11);
    [saveAuto addTarget:self action:@selector(autoSendSaveTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *stopAuto = ZLMakeButton(@"停止发送", ZLHex(0x252B36, 1.0), ZLTextColor(), 11);
    [stopAuto addTarget:self action:@selector(autoSendStopTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *autoButtons = [[UIStackView alloc] initWithArrangedSubviews:@[saveAuto, stopAuto]];
    autoButtons.axis = UILayoutConstraintAxisHorizontal;
    autoButtons.spacing = 10;
    autoButtons.distribution = UIStackViewDistributionFillEqually;
    autoButtons.translatesAutoresizingMaskIntoConstraints = NO;
    [autoButtons.heightAnchor constraintEqualToConstant:40].active = YES;
    [stack addArrangedSubview:autoButtons];

    UILabel *autoStatus = ZLMakeLabel(@"", [UIFont systemFontOfSize:11 weight:UIFontWeightRegular], ZLSubColor());
    autoStatus.numberOfLines = 0;
    [stack addArrangedSubview:autoStatus];
    self.autoSendStatusLabel = autoStatus;

    UILabel *autoHint = ZLMakeLabel(@"通过钉钉群「自定义机器人」往指定群发消息；仅钉钉在前台运行时触发（间隔最小 10 秒）。Webhook 需含 access_token。",
                                    [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                    ZLHex(0x5F6B7A, 1.0));
    autoHint.numberOfLines = 0;
    [stack addArrangedSubview:autoHint];

    // ---- 运行诊断 ----
    UILabel *diagTitle = ZLMakeLabel(@"运行诊断",
                                     [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                     ZLTextColor());
    [stack addArrangedSubview:diagTitle];

    UIButton *diagButton = ZLMakeButton(@"导出诊断到 Documents/zll_diag.txt", ZLHex(0x1B2029, 1.0), ZLSubColor(), 9);
    diagButton.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    diagButton.layer.borderWidth = 1.0;
    diagButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    [diagButton.heightAnchor constraintEqualToConstant:36].active = YES;
    [diagButton addTarget:self action:@selector(exportDiagTapped) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:diagButton];

    UILabel *diagHint = ZLMakeLabel(@"若上方防撤回显示「未找到」，把导出的诊断文件发给作者，按钉钉 9.0.2 实际类名适配。",
                                    [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                    ZLHex(0x5F6B7A, 1.0));
    diagHint.numberOfLines = 0;
    [stack addArrangedSubview:diagHint];

    UILabel *footer = ZLMakeLabel([NSString stringWithFormat:@"作者：%@  ·  v%@", ZL_AUTHOR, ZL_VERSION],
                                  [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                  ZLHex(0x5F6B7A, 1.0));
    footer.textAlignment = NSTextAlignmentCenter;
    [stack addArrangedSubview:footer];

    return [self wrapScrollPageWithStack:stack];
}

#pragma mark 构建：更新日志页

- (UIScrollView *)buildLogPage {
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *head = ZLMakeLabel(@"更新日志",
                                [UIFont systemFontOfSize:15 weight:UIFontWeightBold],
                                ZLTextColor());
    [stack addArrangedSubview:head];

    NSArray<NSDictionary *> *changelog = [[ZLConfig shared] changelog];
    for (NSDictionary *entry in changelog) {
        UIView *card = [[UIView alloc] init];
        card.translatesAutoresizingMaskIntoConstraints = NO;
        card.backgroundColor = ZLCard2Color();
        card.layer.cornerRadius = 12;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        [stack addArrangedSubview:card];

        UIStackView *inner = [[UIStackView alloc] init];
        inner.axis = UILayoutConstraintAxisVertical;
        inner.spacing = 6;
        inner.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:inner];

        NSString *ver = entry[@"ver"];
        NSString *date = entry[@"date"];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[
            ZLMakeLabel([NSString stringWithFormat:@"v%@", ver],
                        [UIFont systemFontOfSize:13 weight:UIFontWeightBold],
                        ZLTextColor()),
            ZLMakeLabel(date ?: @"",
                        [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular],
                        ZLSubColor()),
        ]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.distribution = UIStackViewDistributionEqualSpacing;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [inner addArrangedSubview:row];

        NSMutableString *body = [NSMutableString string];
        NSArray *items = entry[@"items"];
        for (NSString *item in items) {
            if (body.length > 0) {
                [body appendString:@"\n"];
            }
            [body appendFormat:@"· %@", item];
        }
        UILabel *bodyLabel = ZLMakeLabel(body,
                                         [UIFont systemFontOfSize:12 weight:UIFontWeightRegular],
                                         ZLSubColor());
        bodyLabel.numberOfLines = 0;
        [inner addArrangedSubview:bodyLabel];

        [NSLayoutConstraint activateConstraints:@[
            [inner.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
            [inner.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
            [inner.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
            [inner.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        ]];
    }

    return [self wrapScrollPageWithStack:stack];
}

#pragma mark 构建：关于页

- (UIScrollView *)buildAboutPage {
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    // 头像
    UIView *avatar = [[UIView alloc] init];
    avatar.translatesAutoresizingMaskIntoConstraints = NO;
    avatar.backgroundColor = ZLHex(0x2ED47A, 0.16);
    avatar.layer.cornerRadius = 31;
    avatar.layer.cornerCurve = kCACornerCurveContinuous;
    avatar.layer.borderWidth = 1.0;
    avatar.layer.borderColor = ZLHex(0x2ED47A, 0.55).CGColor;

    UILabel *glyph = ZLMakeLabel(@"遥", [UIFont systemFontOfSize:26 weight:UIFontWeightBold], ZLAccentColor());
    glyph.textAlignment = NSTextAlignmentCenter;
    [avatar addSubview:glyph];

    UIView *avatarWrap = [[UIView alloc] init];
    avatarWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [avatarWrap addSubview:avatar];
    [NSLayoutConstraint activateConstraints:@[
        [avatar.widthAnchor constraintEqualToConstant:62],
        [avatar.heightAnchor constraintEqualToConstant:62],
        [glyph.centerXAnchor constraintEqualToAnchor:avatar.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:avatar.centerYAnchor],
        [avatar.topAnchor constraintEqualToAnchor:avatarWrap.topAnchor],
        [avatar.bottomAnchor constraintEqualToAnchor:avatarWrap.bottomAnchor],
        [avatar.centerXAnchor constraintEqualToAnchor:avatarWrap.centerXAnchor],
    ]];
    [stack addArrangedSubview:avatarWrap];

    UILabel *nameLabel = ZLMakeLabel(ZL_AUTHOR, [UIFont systemFontOfSize:18 weight:UIFontWeightBold], ZLTextColor());
    nameLabel.textAlignment = NSTextAlignmentCenter;
    [stack addArrangedSubview:nameLabel];

    UILabel *roleLabel = ZLMakeLabel(@"插件作者 · 独立开发者",
                                     [UIFont systemFontOfSize:12 weight:UIFontWeightRegular],
                                     ZLSubColor());
    roleLabel.textAlignment = NSTextAlignmentCenter;
    [stack addArrangedSubview:roleLabel];

    // 信息卡片
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = ZLCard2Color();
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    [stack addArrangedSubview:card];

    UIStackView *rows = [[UIStackView alloc] init];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.spacing = 9;
    rows.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:rows];

    NSArray<NSArray<NSString *> *> *infos = @[
        @[@"版  本", [NSString stringWithFormat:@"v%@ (%@)", ZL_VERSION, ZL_BUILD]],
        @[@"适  配", @"钉钉 9.0.2 · iOS 16.4.1"],
        @[@"注  入", @"CLLocationManager + AMap + LAActionResponse"],
        @[@"GitHub", @"linjianyi1998"],
    ];
    for (NSArray<NSString *> *info in infos) {
        UILabel *keyLabel = ZLMakeLabel(info[0],
                                        [UIFont systemFontOfSize:12 weight:UIFontWeightMedium],
                                        ZLSubColor());
        [keyLabel.widthAnchor constraintEqualToConstant:56].active = YES;

        UILabel *valueLabel = ZLMakeLabel(info[1],
                                          [UIFont systemFontOfSize:12 weight:UIFontWeightMedium],
                                          ZLTextColor());
        valueLabel.textAlignment = NSTextAlignmentRight;
        valueLabel.adjustsFontSizeToFitWidth = YES;
        valueLabel.minimumScaleFactor = 0.7;

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[keyLabel, valueLabel]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 8;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [rows addArrangedSubview:row];
    }

    [NSLayoutConstraint activateConstraints:@[
        [rows.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [rows.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [rows.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [rows.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];

    UILabel *noteLabel = ZLMakeLabel(@"本插件仅供个人学习与技术研究使用，请勿用于违反服务条款或法律法规的场景。",
                                     [UIFont systemFontOfSize:11 weight:UIFontWeightRegular],
                                     ZLHex(0x5F6B7A, 1.0));
    noteLabel.numberOfLines = 0;
    noteLabel.textAlignment = NSTextAlignmentCenter;
    [stack addArrangedSubview:noteLabel];

    return [self wrapScrollPageWithStack:stack];
}

#pragma mark 构建：悬浮球

- (void)buildBubble {
    UIView *bubble = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ZL_BUBBLE, ZL_BUBBLE)];
    bubble.backgroundColor = ZLHex(0x2A303B, 0.97);
    bubble.layer.cornerRadius = ZL_BUBBLE / 2.0;
    bubble.layer.borderWidth = 1.2;
    bubble.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
    bubble.layer.shadowColor = [UIColor blackColor].CGColor;
    bubble.layer.shadowOpacity = 0.4;
    bubble.layer.shadowRadius = 8;
    bubble.layer.shadowOffset = CGSizeMake(0, 3);
    bubble.translatesAutoresizingMaskIntoConstraints = YES;
    [self addSubview:bubble];

    UILabel *glyph = ZLMakeLabel(@"遥", [UIFont systemFontOfSize:22 weight:UIFontWeightBold], [UIColor whiteColor]);
    glyph.textAlignment = NSTextAlignmentCenter;
    [bubble addSubview:glyph];

    [NSLayoutConstraint activateConstraints:@[
        [glyph.centerXAnchor constraintEqualToAnchor:bubble.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:bubble.centerYAnchor],
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bubbleTapped)];
    [bubble addGestureRecognizer:tap];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(bubblePanned:)];
    [bubble addGestureRecognizer:pan];

    self.bubble = bubble;
}

#pragma mark 刷新与状态

- (void)applyTabIndex:(NSInteger)index {
    for (NSInteger i = 0; i < (NSInteger)self.pageViews.count; i++) {
        self.pageViews[(NSUInteger)i].hidden = (i != index);
    }
}

- (void)reloadState {
    if (self.failed || !self.panel) {
        return;
    }
    ZLConfig *config = [ZLConfig shared];
    BOOL on = config.enabled;

    self.statusDot.backgroundColor = on ? ZLAccentColor() : ZLHex(0x5A6472, 1.0);
    self.statusLabel.text = on ? @"已开启 · 正在伪装位置" : @"未开启 · 使用真实位置";
    self.accLabel.text = [NSString stringWithFormat:@"±%.0f m", config.accuracy];
    self.coordLabel.text = [NSString stringWithFormat:@"%.6f, %.6f", config.latitude, config.longitude];

    if (!self.latField.isFirstResponder) {
        self.latField.text = [NSString stringWithFormat:@"%.6f", config.latitude];
    }
    if (!self.lngField.isFirstResponder) {
        self.lngField.text = [NSString stringWithFormat:@"%.6f", config.longitude];
    }
    if (!self.accField.isFirstResponder) {
        self.accField.text = [NSString stringWithFormat:@"%.0f", config.accuracy];
    }

    [self.applyButton setTitle:(on ? @"更新坐标" : @"应用并开启") forState:UIControlStateNormal];
    self.bubble.backgroundColor = on ? ZLHex(0x1F9D63, 0.97) : ZLHex(0x2A303B, 0.97);

    // 增强页状态同步
    if (self.antiRecallSwitch) {
        self.antiRecallSwitch.on = config.antiRecall;
    }
    if (self.antiRecallStatusLabel) {
        self.antiRecallStatusLabel.text = ZLAdvancedStatusText();
    }
    if (self.autoWebhookField && !self.autoWebhookField.isFirstResponder) {
        self.autoWebhookField.text = config.autoSendWebhook;
    }
    if (self.autoContentField && !self.autoContentField.isFirstResponder) {
        self.autoContentField.text = config.autoSendContent;
    }
    if (self.autoIntervalField && !self.autoIntervalField.isFirstResponder) {
        self.autoIntervalField.text = [NSString stringWithFormat:@"%.0f", config.autoSendInterval];
    }
    if (self.redPacketSwitch) {
        self.redPacketSwitch.on = config.autoRedPacket;
    }
    if (self.redPacketOwnerSwitch) {
        self.redPacketOwnerSwitch.on = config.autoRedPacketOwner;
    }
    if (self.redPacketStatusLabel) {
        self.redPacketStatusLabel.text = ZLRedPacketStatusText();
    }
    if (self.autoCollectSwitch) {
        self.autoCollectSwitch.on = config.autoCollect;
    }
    if (self.autoCollectStatusLabel) {
        self.autoCollectStatusLabel.text = ZLAutoCollectStatusText();
    }
    if (self.autoReplySwitch) {
        self.autoReplySwitch.on = config.autoReplyEnabled;
    }
    if (self.autoReplyKeywordField && !self.autoReplyKeywordField.isFirstResponder) {
        self.autoReplyKeywordField.text = config.autoReplyKeywords;
    }
    if (self.autoReplyContentField && !self.autoReplyContentField.isFirstResponder) {
        self.autoReplyContentField.text = config.autoReplyText;
    }
    if (self.autoReplyCooldownField && !self.autoReplyCooldownField.isFirstResponder) {
        self.autoReplyCooldownField.text = [NSString stringWithFormat:@"%.0f", config.autoReplyCooldown];
    }
    if (self.autoReplyStatusLabel) {
        self.autoReplyStatusLabel.text = ZLAutoReplyStatusText();
    }
    if (self.autoSendStatusLabel) {
        NSString *runText = config.autoSendEnabled
            ? [NSString stringWithFormat:@"运行中 · 每 %.0f 秒发送一次", config.autoSendInterval]
            : @"已停止";
        NSString *last = ZLAutoSendLastStatus();
        self.autoSendStatusLabel.text = last.length > 0
            ? [NSString stringWithFormat:@"%@  ·  %@", runText, last]
            : runText;
    }

    [self rebuildPresets];
}

- (void)rebuildPresets {
    if (!self.presetStack) {
        return;
    }
    for (UIView *view in [self.presetStack.arrangedSubviews copy]) {
        [self.presetStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }

    NSArray<ZLPreset *> *presets = [ZLConfig shared].presets;
    [presets enumerateObjectsUsingBlock:^(ZLPreset *preset, NSUInteger idx, BOOL *stop) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        button.backgroundColor = ZLCard2Color();
        button.layer.cornerRadius = 9;
        button.layer.cornerCurve = kCACornerCurveContinuous;
        button.layer.borderWidth = 0.5;
        button.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [button setTitle:[NSString stringWithFormat:@"  %@   %.3f, %.3f", preset.name, preset.latitude, preset.longitude]
                forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [button setTitleColor:ZLTextColor() forState:UIControlStateNormal];
        button.tag = 1000 + (NSInteger)idx;
        [button.heightAnchor constraintEqualToConstant:34].active = YES;
        [button addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                              action:@selector(presetLongPressed:)];
        [button addGestureRecognizer:longPress];

        [self.presetStack addArrangedSubview:button];
    }];
}

#pragma mark 地图选点

- (void)buildMapPicker {
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ZL_MAP_W, ZL_MAP_H)];
    container.backgroundColor = ZLCardColor();
    container.layer.cornerRadius = 18;
    container.layer.cornerCurve = kCACornerCurveContinuous;
    container.layer.borderWidth = 0.8;
    container.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    container.layer.shadowColor = [UIColor blackColor].CGColor;
    container.layer.shadowOpacity = 0.45;
    container.layer.shadowRadius = 22;
    container.layer.shadowOffset = CGSizeMake(0, 10);
    container.translatesAutoresizingMaskIntoConstraints = YES;
    container.hidden = YES;
    [self addSubview:container];
    self.mapContainer = container;

    // 顶部标题
    UILabel *title = ZLMakeLabel(@"地图选点", [UIFont systemFontOfSize:16 weight:UIFontWeightBold], ZLTextColor());
    [container addSubview:title];
    UILabel *sub = ZLMakeLabel(@"拖动地图，准星对准目标位置", [UIFont systemFontOfSize:11 weight:UIFontWeightRegular], ZLSubColor());
    [container addSubview:sub];

    UIButton *closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [closeButton setTitle:@"✕" forState:UIControlStateNormal];
    [closeButton setTitleColor:ZLSubColor() forState:UIControlStateNormal];
    closeButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
    closeButton.backgroundColor = ZLCard2Color();
    closeButton.layer.cornerRadius = 13;
    closeButton.layer.cornerCurve = kCACornerCurveContinuous;
    [closeButton addTarget:self action:@selector(mapCancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [container addSubview:closeButton];

    // 地图
    MKMapView *map = [[MKMapView alloc] init];
    map.translatesAutoresizingMaskIntoConstraints = NO;
    map.delegate = self;
    map.rotateEnabled = NO;
    map.pitchEnabled = NO;
    map.showsCompass = NO;
    map.showsUserLocation = NO;
    [container addSubview:map];
    self.mapView = map;

    // 中心准星（不接收触摸，让手势传给地图）
    UIView *ring = [[UIView alloc] init];
    ring.translatesAutoresizingMaskIntoConstraints = NO;
    ring.userInteractionEnabled = NO;
    ring.layer.cornerRadius = 13;
    ring.layer.borderWidth = 2.0;
    ring.layer.borderColor = ZLAccentColor().CGColor;
    ring.backgroundColor = ZLHex(0x2ED47A, 0.12);
    [container addSubview:ring];

    UIView *dot = [[UIView alloc] init];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.userInteractionEnabled = NO;
    dot.layer.cornerRadius = 3.0;
    dot.backgroundColor = ZLAccentColor();
    [ring addSubview:dot];

    // 底部信息与按钮
    UIView *bottom = [[UIView alloc] init];
    bottom.translatesAutoresizingMaskIntoConstraints = NO;
    bottom.backgroundColor = ZLCard2Color();
    [container addSubview:bottom];

    UILabel *coordLabel = ZLMakeLabel(@"中心坐标  39.908722, 116.397499",
                                       [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightMedium],
                                       ZLTextColor());
    coordLabel.adjustsFontSizeToFitWidth = YES;
    coordLabel.minimumScaleFactor = 0.7;
    [bottom addSubview:coordLabel];
    self.mapCoordLabel = coordLabel;

    UIButton *recenter = ZLMakeButton(@"回到当前", ZLHex(0x252B36, 1.0), ZLTextColor(), 9);
    recenter.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [recenter addTarget:self action:@selector(mapRecenterTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *cancel = ZLMakeButton(@"取消", ZLHex(0x252B36, 1.0), ZLTextColor(), 9);
    cancel.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [cancel addTarget:self action:@selector(mapCancelTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *confirm = ZLMakeButton(@"使用此位置", ZLAccentColor(), [UIColor blackColor], 9);
    confirm.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [confirm addTarget:self action:@selector(mapConfirmTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *buttonRow = [[UIStackView alloc] initWithArrangedSubviews:@[recenter, cancel, confirm]];
    buttonRow.axis = UILayoutConstraintAxisHorizontal;
    buttonRow.spacing = 8;
    buttonRow.distribution = UIStackViewDistributionFillEqually;
    buttonRow.translatesAutoresizingMaskIntoConstraints = NO;
    [bottom addSubview:buttonRow];

    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:16],
        [title.topAnchor constraintEqualToAnchor:container.topAnchor constant:13],
        [sub.leadingAnchor constraintEqualToAnchor:title.trailingAnchor constant:8],
        [sub.centerYAnchor constraintEqualToAnchor:title.centerYAnchor constant:1],
        [closeButton.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-12],
        [closeButton.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [closeButton.widthAnchor constraintEqualToConstant:30],
        [closeButton.heightAnchor constraintEqualToConstant:26],

        [map.topAnchor constraintEqualToAnchor:container.topAnchor constant:46],
        [map.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [map.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [map.bottomAnchor constraintEqualToAnchor:bottom.topAnchor],

        [ring.centerXAnchor constraintEqualToAnchor:map.centerXAnchor],
        [ring.centerYAnchor constraintEqualToAnchor:map.centerYAnchor],
        [ring.widthAnchor constraintEqualToConstant:26],
        [ring.heightAnchor constraintEqualToConstant:26],
        [dot.centerXAnchor constraintEqualToAnchor:ring.centerXAnchor],
        [dot.centerYAnchor constraintEqualToAnchor:ring.centerYAnchor],
        [dot.widthAnchor constraintEqualToConstant:6],
        [dot.heightAnchor constraintEqualToConstant:6],

        [bottom.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [bottom.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [bottom.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [bottom.heightAnchor constraintEqualToConstant:96],

        [coordLabel.topAnchor constraintEqualToAnchor:bottom.topAnchor constant:12],
        [coordLabel.leadingAnchor constraintEqualToAnchor:bottom.leadingAnchor constant:14],
        [coordLabel.trailingAnchor constraintEqualToAnchor:bottom.trailingAnchor constant:-14],

        [buttonRow.leadingAnchor constraintEqualToAnchor:bottom.leadingAnchor constant:12],
        [buttonRow.trailingAnchor constraintEqualToAnchor:bottom.trailingAnchor constant:-12],
        [buttonRow.bottomAnchor constraintEqualToAnchor:bottom.bottomAnchor constant:-12],
        [buttonRow.heightAnchor constraintEqualToConstant:38],
    ]];
}

- (void)mapButtonTapped {
    [self endEditing:YES];
    if (!self.mapContainer) {
        @try {
            [self buildMapPicker];
        } @catch (__unused NSException *exception) {
            self.mapContainer = nil;
            self.mapView = nil;
            self.mapCoordLabel = nil;
        }
    }
    if (!self.mapContainer) {
        [self showAlertWithTitle:@"地图不可用" message:@"地图组件初始化失败，可继续手动输入经纬度或使用常用地点。"];
        return;
    }
    self.panel.hidden = YES;
    self.mapContainer.hidden = NO;
    ZLConfig *config = [ZLConfig shared];
    [self centerMapOnCoordinate:CLLocationCoordinate2DMake(config.latitude, config.longitude) meters:800.0];
    [self updateMapCoordLabel];
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void)centerMapOnCoordinate:(CLLocationCoordinate2D)coordinate meters:(double)meters {
    if (!self.mapView) {
        return;
    }
    MKCoordinateRegion region = MKCoordinateRegionMakeWithDistance(coordinate, meters, meters);
    MKCoordinateRegion fitted = [self.mapView regionThatFits:region];
    [self.mapView setRegion:fitted animated:NO];
}

- (void)updateMapCoordLabel {
    if (!self.mapView || !self.mapCoordLabel) {
        return;
    }
    CLLocationCoordinate2D center = self.mapView.centerCoordinate;
    if (!CLLocationCoordinate2DIsValid(center)) {
        return;
    }
    self.mapCoordLabel.text = [NSString stringWithFormat:@"中心坐标  %.6f, %.6f", center.latitude, center.longitude];
}

- (void)mapRecenterTapped {
    ZLConfig *config = [ZLConfig shared];
    [self centerMapOnCoordinate:CLLocationCoordinate2DMake(config.latitude, config.longitude) meters:800.0];
    [self updateMapCoordLabel];
}

- (void)mapCancelTapped {
    self.mapContainer.hidden = YES;
    [self applyCollapsedState];
}

- (void)mapConfirmTapped {
    if (!self.mapView) {
        return;
    }
    CLLocationCoordinate2D center = self.mapView.centerCoordinate;
    if (!CLLocationCoordinate2DIsValid(center)) {
        [self showAlertWithTitle:@"位置无效" message:@"未能获取地图中心坐标，请拖动地图后重试。"];
        return;
    }
    ZLConfig *config = [ZLConfig shared];
    config.latitude = center.latitude;
    config.longitude = center.longitude;
    if (config.accuracy <= 0.0) {
        config.accuracy = 10.0;
    }
    config.enabled = YES;
    [config save];
    ZLSpoofDidEnable();
    self.mapContainer.hidden = YES;
    [self applyCollapsedState];
    [self reloadState];
}

#pragma mark MKMapViewDelegate

- (void)mapViewDidChangeVisibleRegion:(MKMapView *)mapView {
    [self updateMapCoordLabel];
}

- (void)mapView:(MKMapView *)mapView regionDidChangeAnimated:(BOOL)animated {
    [self updateMapCoordLabel];
}

#pragma mark 展开 / 收起

- (void)applyCollapsedState {
    if (self.failed || !self.panel) {
        return;
    }
    self.panel.hidden = self.collapsed;
    self.bubble.hidden = !self.collapsed;
}

- (void)setCollapsed:(BOOL)collapsed {
    // 注意：必须在 setter 内直接写 ivar，不能用 self.collapsed = ...（会无限递归栈溢出，v1.0.0–v1.1.1 闪退根因）
    if (self.failed || _collapsed == collapsed) {
        return;
    }
    _collapsed = collapsed;
    [self endEditing:YES];
    [self applyCollapsedState];
    if (!collapsed) {
        [self reloadState];
    }
}

- (void)collapseTapped {
    [self setCollapsed:YES];
}

- (void)bubbleTapped {
    [self setCollapsed:NO];
}

- (void)headerPanned:(UIPanGestureRecognizer *)gesture {
    CGPoint translation = [gesture translationInView:self];
    self.panelCenter = CGPointMake(self.panelCenter.x + translation.x, self.panelCenter.y + translation.y);
    [gesture setTranslation:CGPointZero inView:self];
    self.panel.center = [self clampedPanelCenter];
}

- (void)bubblePanned:(UIPanGestureRecognizer *)gesture {
    CGPoint translation = [gesture translationInView:self];
    self.bubbleCenter = CGPointMake(self.bubbleCenter.x + translation.x, self.bubbleCenter.y + translation.y);
    [gesture setTranslation:CGPointZero inView:self];
    self.bubble.center = [self clampedBubbleCenter];
}

- (void)segmentChanged:(UISegmentedControl *)sender {
    [self endEditing:YES];
    [self applyTabIndex:(NSInteger)sender.selectedSegmentIndex];
}

- (void)dismissKeyboard {
    [self endEditing:YES];
}

#pragma mark 增强页操作（防撤回 / 自动发消息 / 诊断）

- (void)antiRecallChanged:(UISwitch *)sender {
    ZLConfig *config = [ZLConfig shared];
    config.antiRecall = sender.on;
    if (sender.on) {
        ZLInstallAdvancedHooks();
    }
    [config save];
    if (self.antiRecallStatusLabel) {
        self.antiRecallStatusLabel.text = ZLAdvancedStatusText();
    }
}

- (void)autoSendSaveTapped {
    [self endEditing:YES];
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *webhook = [self.autoWebhookField.text stringByTrimmingCharactersInSet:whitespace];
    NSString *content = [self.autoContentField.text stringByTrimmingCharactersInSet:whitespace];
    if (webhook.length == 0 || content.length == 0) {
        [self showAlertWithTitle:@"请填写完整" message:@"需要填写群机器人 Webhook 地址和发送内容。"];
        return;
    }
    NSURL *url = [NSURL URLWithString:webhook];
    if (!url || url.scheme.length == 0 || url.host.length == 0) {
        [self showAlertWithTitle:@"Webhook 无效"
                         message:@"地址应类似 https://oapi.dingtalk.com/robot/send?access_token=xxxx"];
        return;
    }
    double interval = [self.autoIntervalField.text doubleValue];
    if (interval < 10.0) {
        interval = 60.0;
    }
    ZLConfig *config = [ZLConfig shared];
    config.autoSendWebhook = webhook;
    config.autoSendContent = content;
    config.autoSendInterval = interval;
    config.autoSendEnabled = YES;
    [config save];
    ZLAutoSendResetSchedule();
    ZLSyncAutoSendTimer();
    [self reloadState];
}

- (void)autoSendStopTapped {
    [self endEditing:YES];
    ZLConfig *config = [ZLConfig shared];
    config.autoSendEnabled = NO;
    [config save];
    [self reloadState];
}

- (void)exportDiagTapped {
    [self endEditing:YES];
    NSString *path = ZLExportRuntimeDiagnostics();
    if (path.length > 0) {
        [self showAlertWithTitle:@"诊断已导出" message:path];
    } else {
        [self showAlertWithTitle:@"导出失败" message:@"无法写入 Documents 目录。"];
    }
}

- (void)redPacketChanged:(UISwitch *)sender {
    ZLConfig *config = [ZLConfig shared];
    config.autoRedPacket = sender.on;
    [config save];
    ZLInstallAdvancedHooks();
    if (self.redPacketStatusLabel) {
        self.redPacketStatusLabel.text = ZLRedPacketStatusText();
    }
}

- (void)redPacketOwnerChanged:(UISwitch *)sender {
    ZLConfig *config = [ZLConfig shared];
    config.autoRedPacketOwner = sender.on;
    [config save];
}

- (void)autoCollectChanged:(UISwitch *)sender {
    ZLConfig *config = [ZLConfig shared];
    config.autoCollect = sender.on;
    [config save];
    if (self.autoCollectStatusLabel) {
        self.autoCollectStatusLabel.text = ZLAutoCollectStatusText();
    }
}

- (void)autoReplyChanged:(UISwitch *)sender {
    ZLConfig *config = [ZLConfig shared];
    config.autoReplyEnabled = sender.on;
    [config save];
    ZLInstallAdvancedHooks();
    if (self.autoReplyStatusLabel) {
        self.autoReplyStatusLabel.text = ZLAutoReplyStatusText();
    }
}

- (void)autoReplySaveTapped {
    [self endEditing:YES];
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *keywords = [self.autoReplyKeywordField.text stringByTrimmingCharactersInSet:whitespace];
    NSString *replyText = [self.autoReplyContentField.text stringByTrimmingCharactersInSet:whitespace];
    if (keywords == nil) {
        keywords = @"";
    }
    if (replyText == nil) {
        replyText = @"";
    }
    double cooldown = [self.autoReplyCooldownField.text doubleValue];
    if (cooldown <= 0.0) {
        cooldown = 10.0;
    }
    ZLConfig *config = [ZLConfig shared];
    config.autoReplyKeywords = keywords;
    config.autoReplyText = replyText;
    config.autoReplyCooldown = cooldown;
    config.autoReplyEnabled = YES;
    [config save];
    ZLInstallAdvancedHooks();
    [self reloadState];
}

#pragma mark 输入校验与弹窗

- (UIViewController *)topPresenter {
    UIWindow *window = self.window;
    UIViewController *controller = window.rootViewController;
    while (controller.presentedViewController) {
        controller = controller.presentedViewController;
    }
    return controller;
}

- (void)showAlertController:(UIAlertController *)alert {
    UIViewController *presenter = [self topPresenter];
    if (presenter) {
        [presenter presentViewController:alert animated:YES completion:nil];
    }
}

- (BOOL)readFieldsIntoLatitude:(double *)outLatitude longitude:(double *)outLongitude accuracy:(double *)outAccuracy {
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];

    NSString *latText = [self.latField.text stringByTrimmingCharactersInSet:whitespace];
    NSString *lngText = [self.lngField.text stringByTrimmingCharactersInSet:whitespace];
    NSString *accText = [self.accField.text stringByTrimmingCharactersInSet:whitespace];

    if (latText.length == 0 || lngText.length == 0) {
        return NO;
    }
    if ([latText rangeOfCharacterFromSet:digits].location == NSNotFound) {
        return NO;
    }
    if ([lngText rangeOfCharacterFromSet:digits].location == NSNotFound) {
        return NO;
    }

    double lat = [latText doubleValue];
    double lng = [lngText doubleValue];
    double acc = accText.length > 0 ? [accText doubleValue] : 10.0;

    if (lat < -90.0 || lat > 90.0) {
        return NO;
    }
    if (lng < -180.0 || lng > 180.0) {
        return NO;
    }
    if (acc <= 0.0 || acc > 2000.0) {
        acc = 10.0;
    }

    if (outLatitude) {
        *outLatitude = lat;
    }
    if (outLongitude) {
        *outLongitude = lng;
    }
    if (outAccuracy) {
        *outAccuracy = acc;
    }
    return YES;
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self showAlertController:alert];
}

#pragma mark 操作

- (void)applyTapped {
    [self endEditing:YES];
    double lat = 0.0;
    double lng = 0.0;
    double acc = 10.0;
    if (![self readFieldsIntoLatitude:&lat longitude:&lng accuracy:&acc]) {
        [self showAlertWithTitle:@"坐标无效"
                         message:@"请输入合法的经纬度：纬度 -90~90，经度 -180~180，例如 39.908722 / 116.397499。"];
        return;
    }

    ZLConfig *config = [ZLConfig shared];
    config.latitude = lat;
    config.longitude = lng;
    config.accuracy = acc;
    config.enabled = YES;
    [config save];

    ZLSpoofDidEnable();
    [self reloadState];
}

- (void)stopTapped {
    [self endEditing:YES];
    if (![ZLConfig shared].enabled) {
        [self reloadState];
        return;
    }
    ZLSpoofDidDisable();
    [self reloadState];
}

- (void)presetTapped:(UIButton *)sender {
    NSInteger index = sender.tag - 1000;
    NSArray<ZLPreset *> *presets = [ZLConfig shared].presets;
    if (index < 0 || index >= (NSInteger)presets.count) {
        return;
    }
    ZLPreset *preset = presets[(NSUInteger)index];

    ZLConfig *config = [ZLConfig shared];
    config.latitude = preset.latitude;
    config.longitude = preset.longitude;
    if (config.accuracy <= 0.0) {
        config.accuracy = 10.0;
    }
    config.enabled = YES;
    [config save];

    ZLSpoofDidEnable();
    [self reloadState];
}

- (void)presetLongPressed:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) {
        return;
    }
    NSInteger index = gesture.view.tag - 1000;
    NSArray<ZLPreset *> *presets = [ZLConfig shared].presets;
    if (index < 0 || index >= (NSInteger)presets.count) {
        return;
    }
    ZLPreset *preset = presets[(NSUInteger)index];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除预设"
                                                                   message:[NSString stringWithFormat:@"确定删除「%@」？", preset.name]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [[ZLConfig shared] removePresetAtIndex:(NSUInteger)index];
        [weakSelf reloadState];
    }]];
    [self showAlertController:alert];
}

- (void)addPresetTapped {
    [self endEditing:YES];

    double lat = 0.0;
    double lng = 0.0;
    double acc = 10.0;
    if (![self readFieldsIntoLatitude:&lat longitude:&lng accuracy:&acc]) {
        ZLConfig *config = [ZLConfig shared];
        lat = config.latitude;
        lng = config.longitude;
    }

    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"保存为预设"
                                                                   message:[NSString stringWithFormat:@"坐标 %.5f, %.5f", lat, lng]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"地点名称，例如：公司楼下";
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *name = alert.textFields.firstObject.text;
        name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length == 0) {
            name = @"自定义地点";
        }
        if (name.length > 12) {
            name = [name substringToIndex:12];
        }
        [[ZLConfig shared] addPresetWithName:name latitude:lat longitude:lng];
        [weakSelf reloadState];
    }]];
    [self showAlertController:alert];
}

#pragma mark UITextFieldDelegate

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

@end

#pragma mark - 浮层管理器（不建 UIWindow，只往钉钉窗口里挂子视图）

@interface ZLOverlayController ()
@property (nonatomic, strong) ZLPassView *hostView;
@property (nonatomic, strong) NSTimer *attachTimer;
@property (nonatomic, strong) id diagRetain;
@property (nonatomic, assign) BOOL failed;
- (void)runDiagnostic:(NSInteger)mode;
@end

@implementation ZLOverlayController

+ (instancetype)shared {
    static ZLOverlayController *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[ZLOverlayController alloc] init];
    });
    return instance;
}

- (void)install {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self
               selector:@selector(scheduleAttach)
                   name:UIApplicationDidBecomeActiveNotification
                 object:nil];

    __weak typeof(self) weakSelf = self;
    // 首次挂载：等钉钉主窗口稳定后（应用激活约 1.2s）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf ensureAttached];
    });

    // 维持：每秒确认一次宿主还在当前钉钉窗口的最上层（应用不在前台时不动作）
    if (!self.attachTimer) {
        NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
            ZLOverlayController *strongSelf = weakSelf;
            if (!strongSelf) {
                [t invalidate];
                return;
            }
            if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
                [strongSelf ensureAttached];
            }
        }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        self.attachTimer = timer;
    }
}

- (void)scheduleAttach {
    if (self.failed) {
        return;
    }
    if (self.hostView) {
        [self ensureAttached];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf ensureAttached];
    });
}

/// 钉钉自己的普通层级窗口（主窗口），排除键盘/弹窗/系统窗口
- (UIWindow *)targetWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        if (scene.activationState != UISceneActivationStateForegroundActive) {
            continue;
        }
        UIWindow *fallback = nil;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.01) {
                continue;
            }
            if (window.windowLevel != UIWindowLevelNormal) {
                continue;
            }
            if (!window.rootViewController) {
                continue;
            }
            if (window.isKeyWindow) {
                return window;
            }
            if (!fallback) {
                fallback = window;
            }
        }
        if (fallback) {
            return fallback;
        }
    }
    return nil;
}

- (void)ensureAttached {
    if (self.failed) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self ensureAttached];
        });
        return;
    }
    ZLAdvancedTick();
    UIWindow *window = [self targetWindow];
    if (!window) {
        return;
    }
    @try {
        if (!self.hostView) {
            ZLPassView *view = [[ZLPassView alloc] initWithFrame:window.bounds];
            if (view.failed) {
                self.failed = YES;
                return;
            }
            self.hostView = view;
        }
        ZLPassView *host = self.hostView;
        if (host.superview != window) {
            if (host.superview) {
                [host removeFromSuperview];
            }
            host.frame = window.bounds;
            [window addSubview:host];
        }
        if (window.subviews.lastObject != host) {
            UIViewController *root = window.rootViewController;
            BOOL modalShown = (root.presentedViewController != nil);
            if (!modalShown) {
                [window bringSubviewToFront:host];
            }
        }
    } @catch (__unused NSException *exception) {
        self.failed = YES;
    }
}

#pragma mark - 排障模式（diag dylib 使用）

- (void)runDiagnostic:(NSInteger)mode {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ZLOverlayController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (mode == 1) {
            // 只初始化配置（NSUserDefaults suite）
            (void)[ZLConfig shared];
            return;
        }
        UIWindow *window = [strongSelf targetWindow];
        if (!window) {
            return;
        }
        if (mode == 2) {
            // 只往钉钉窗口加一个透明空视图（不读配置、不建界面）
            UIView *view = [[UIView alloc] initWithFrame:window.bounds];
            view.backgroundColor = [UIColor clearColor];
            view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [window addSubview:view];
            strongSelf.diagRetain = view;
            return;
        }
        if (mode == 3) {
            // 只构建完整悬浮界面（读配置 + 建控件），不挂到任何窗口
            ZLPassView *view = [[ZLPassView alloc] initWithFrame:window.bounds];
            strongSelf.diagRetain = view;
        }
    });
}

@end

void ZLRunDiagnostic(NSInteger mode) {
    @try {
        [[ZLOverlayController shared] runDiagnostic:mode];
    } @catch (__unused NSException *exception) {
    }
}
