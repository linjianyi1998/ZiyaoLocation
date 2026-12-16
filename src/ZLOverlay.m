//
//  ZLOverlay.m
//  知遥定位 · 悬浮窗可视化界面
//
//  - 悬浮球：「遥」，可拖动，点按展开面板
//  - 面板：顶部标题栏（可拖动）+ 分段页签「定位 / 更新日志 / 关于」
//  - 定位页：状态卡片、纬度/经度/精度输入、应用并开启 / 停止还原、常用地点（点按应用、长按删除）
//  - 更新日志页：版本记录
//  - 关于页：作者「知遥」与插件信息
//

#import "ZLOverlay.h"
#import "ZLCommon.h"
#import "ZLConfig.h"
#import "ZLLocation.h"
#import <QuartzCore/QuartzCore.h>

#define ZL_PANEL_W 322.0
#define ZL_PANEL_H 566.0
#define ZL_BUBBLE   58.0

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

#pragma mark - 穿透触摸的根视图

/// 面板/悬浮球以外的空白区域返回 nil，让触摸穿透到下方钉钉窗口
@interface ZLPassView : UIView
@end

@implementation ZLPassView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *view = [super hitTest:point withEvent:event];
    return view == self ? nil : view;
}

@end

#pragma mark - 悬浮窗控制器

@interface ZLOverlayViewController : UIViewController <UITextFieldDelegate>
- (void)collapseImmediately;
@end

@interface ZLOverlayViewController ()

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

@property (nonatomic, weak) UIWindow *previousKeyWindow;
@property (nonatomic, assign) BOOL collapsed;
@property (nonatomic, assign) BOOL failed;
@property (nonatomic, assign) CGPoint panelCenter;
@property (nonatomic, assign) CGPoint bubbleCenter;

@end

@implementation ZLOverlayViewController

#pragma mark 生命周期

- (void)loadView {
    ZLPassView *view = [[ZLPassView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    view.backgroundColor = [UIColor clearColor];
    view.opaque = NO;
    self.view = view;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    @try {
        self.collapsed = YES;
        [self buildPanel];
        [self buildBubble];
        [self applyTabIndex:0];
        [self reloadState];
        [self applyCollapsedState];
    } @catch (__unused NSException *exception) {
        for (UIView *view in [self.view.subviews copy]) {
            [view removeFromSuperview];
        }
        self.panel = nil;
        self.bubble = nil;
        self.failed = YES;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    if (self.panelCenter.x == 0.0 && self.panelCenter.y == 0.0) {
        self.panelCenter = CGPointMake(size.width / 2.0, size.height / 2.0);
        self.bubbleCenter = CGPointMake(size.width - 40.0, size.height * 0.62);
    }
    self.panel.bounds = CGRectMake(0, 0, ZL_PANEL_W, ZL_PANEL_H);
    self.panel.center = [self clampedPanelCenter];
    self.bubble.bounds = CGRectMake(0, 0, ZL_BUBBLE, ZL_BUBBLE);
    self.bubble.center = [self clampedBubbleCenter];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)collapseImmediately {
    (void)self.view;
    if (self.failed) {
        return;
    }
    self.collapsed = YES;
    [self applyCollapsedState];
}

- (CGPoint)clampedPanelCenter {
    CGSize size = self.view.bounds.size;
    CGFloat halfW = ZL_PANEL_W / 2.0;
    CGFloat halfH = ZL_PANEL_H / 2.0;
    CGFloat x = MAX(halfW + 4.0, MIN(size.width - halfW - 4.0, self.panelCenter.x));
    CGFloat y = MAX(halfH + 4.0, MIN(size.height - halfH - 4.0, self.panelCenter.y));
    return CGPointMake(x, y);
}

- (CGPoint)clampedBubbleCenter {
    CGSize size = self.view.bounds.size;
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
    [self.view addSubview:panel];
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
    UISegmentedControl *segment = [[UISegmentedControl alloc] initWithItems:@[@"定位", @"更新日志", @"关于"]];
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
    field.keyboardType = UIKeyboardTypeDecimalPad;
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

    UILabel *hint = ZLMakeLabel(@"点「应用并开启」立即生效；点右上角「—」收成悬浮球，不影响钉钉正常使用。",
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
        @[@"注  入", @"CLLocationManager + CLLocation + AMap"],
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
    [self.view addSubview:bubble];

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

#pragma mark 展开 / 收起

- (void)applyCollapsedState {
    if (self.failed || !self.panel) {
        return;
    }
    self.panel.hidden = self.collapsed;
    self.bubble.hidden = !self.collapsed;
}

+ (UIWindow *)otherKeyWindowExcluding:(UIWindow *)excluded {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window != excluded && window.isKeyWindow) {
                return window;
            }
        }
    }
    return nil;
}

- (void)setCollapsed:(BOOL)collapsed {
    if (self.failed || self.collapsed == collapsed) {
        return;
    }
    self.collapsed = collapsed;
    [self.view endEditing:YES];

    if (collapsed) {
        [self applyCollapsedState];
        if (self.previousKeyWindow) {
            [self.previousKeyWindow makeKeyWindow];
            self.previousKeyWindow = nil;
        }
    } else {
        self.previousKeyWindow = [ZLOverlayViewController otherKeyWindowExcluding:self.view.window];
        [self applyCollapsedState];
        [self.view.window makeKeyAndVisible];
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
    CGPoint translation = [gesture translationInView:self.view];
    self.panelCenter = CGPointMake(self.panelCenter.x + translation.x, self.panelCenter.y + translation.y);
    [gesture setTranslation:CGPointZero inView:self.view];
    self.panel.center = [self clampedPanelCenter];
}

- (void)bubblePanned:(UIPanGestureRecognizer *)gesture {
    CGPoint translation = [gesture translationInView:self.view];
    self.bubbleCenter = CGPointMake(self.bubbleCenter.x + translation.x, self.bubbleCenter.y + translation.y);
    [gesture setTranslation:CGPointZero inView:self.view];
    self.bubble.center = [self clampedBubbleCenter];
}

- (void)segmentChanged:(UISegmentedControl *)sender {
    [self.view endEditing:YES];
    [self applyTabIndex:(NSInteger)sender.selectedSegmentIndex];
}

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

#pragma mark 输入校验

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
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark 操作

- (void)applyTapped {
    [self.view endEditing:YES];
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
    [self.view endEditing:YES];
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
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)addPresetTapped {
    [self.view endEditing:YES];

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
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark UITextFieldDelegate

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

@end

#pragma mark - 悬浮窗管理器

@interface ZLOverlayController ()
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) ZLOverlayViewController *viewController;
@property (nonatomic, assign) BOOL attempting;
@property (nonatomic, assign) BOOL failed;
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
               selector:@selector(handleBecomeActive)
                   name:UIApplicationDidBecomeActiveNotification
                 object:nil];
    // 兜底：若安装时应用已经处于激活状态（错过通知），2 秒后再尝试
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            [weakSelf handleBecomeActive];
        }
    });
}

- (void)handleBecomeActive {
    if (self.window || self.attempting) {
        return;
    }
    self.attempting = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf attemptAttach:8];
    });
}

- (void)attemptAttach:(NSInteger)remaining {
    if (self.window || self.failed) {
        self.attempting = NO;
        return;
    }
    if (remaining <= 0) {
        self.attempting = NO;
        return;
    }
    if ([self attachIfNeeded]) {
        self.attempting = NO;
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf attemptAttach:remaining - 1];
    });
}

- (UIWindowScene *)activeScene {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

/// 返回 YES 表示结束重试（已创建或已放弃），NO 表示稍后重试
- (BOOL)attachIfNeeded {
    if (self.window || self.failed) {
        return YES;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self attachIfNeeded];
        });
        return YES;
    }
    UIWindowScene *scene = [self activeScene];
    if (!scene) {
        return NO;
    }
    @try {
        UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
        window.frame = scene.coordinateSpace.bounds;
        window.windowLevel = UIWindowLevelAlert + 20.0;
        window.backgroundColor = [UIColor clearColor];
        window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

        ZLOverlayViewController *controller = [[ZLOverlayViewController alloc] init];
        window.rootViewController = controller;
        [controller collapseImmediately];
        if (controller.failed) {
            self.failed = YES;
            window.rootViewController = nil;
            window.hidden = YES;
            return YES;
        }
        window.hidden = NO;
        self.viewController = controller;
        self.window = window;
        return YES;
    } @catch (__unused NSException *exception) {
        self.failed = YES;
        return YES;
    }
}

@end
