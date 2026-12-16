//
//  ZLConfig.m
//

#import "ZLConfig.h"

@implementation ZLPreset

+ (instancetype)presetWithName:(NSString *)name latitude:(double)latitude longitude:(double)longitude {
    ZLPreset *preset = [[ZLPreset alloc] init];
    preset.name = name;
    preset.latitude = latitude;
    preset.longitude = longitude;
    return preset;
}

- (NSDictionary *)dictionary {
    return @{
        @"name" : self.name ?: @"",
        @"lat"  : @(self.latitude),
        @"lng"  : @(self.longitude),
    };
}

+ (instancetype)presetWithDictionary:(NSDictionary *)dictionary {
    NSNumber *lat = dictionary[@"lat"];
    NSNumber *lng = dictionary[@"lng"];
    NSString *name = dictionary[@"name"];
    if (![lat isKindOfClass:[NSNumber class]] || ![lng isKindOfClass:[NSNumber class]]) {
        return nil;
    }
    NSString *finalName = ([name isKindOfClass:[NSString class]] && name.length > 0) ? name : @"未命名";
    return [self presetWithName:finalName latitude:lat.doubleValue longitude:lng.doubleValue];
}

@end

@interface ZLConfig () {
    NSUserDefaults *_defaults;
    NSMutableArray<ZLPreset *> *_presets;
}
- (instancetype)initPrivate;
@end

@implementation ZLConfig

+ (instancetype)shared {
    static ZLConfig *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[ZLConfig alloc] initPrivate];
    });
    return instance;
}

- (instancetype)initPrivate {
    self = [super init];
    if (self) {
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:ZL_SUITE];
        if (!_defaults) {
            _defaults = [NSUserDefaults standardUserDefaults];
        }
        _presets = [NSMutableArray array];
        [self load];
    }
    return self;
}

- (NSArray<ZLPreset *> *)presets {
    return [_presets copy];
}

+ (NSArray<ZLPreset *> *)defaultPresets {
    return @[
        [ZLPreset presetWithName:@"北京·天安门"   latitude:39.908722 longitude:116.397499],
        [ZLPreset presetWithName:@"上海·外滩"     latitude:31.239703 longitude:121.490317],
        [ZLPreset presetWithName:@"广州·广州塔"   latitude:23.106565 longitude:113.324553],
        [ZLPreset presetWithName:@"深圳·市民中心" latitude:22.543099 longitude:114.059585],
        [ZLPreset presetWithName:@"杭州·西湖"     latitude:30.248963 longitude:120.148747],
        [ZLPreset presetWithName:@"成都·天府广场" latitude:30.657394 longitude:104.065842],
    ];
}

- (void)load {
    NSUserDefaults *defaults = _defaults;

    NSNumber *enabled = [defaults objectForKey:@"enabled"];
    self.enabled = enabled ? enabled.boolValue : NO;

    NSNumber *deep = [defaults objectForKey:@"deepMode"];
    self.deepMode = deep ? deep.boolValue : YES;

    NSNumber *lat = [defaults objectForKey:@"latitude"];
    NSNumber *lng = [defaults objectForKey:@"longitude"];
    if (lat && lng) {
        self.latitude = lat.doubleValue;
        self.longitude = lng.doubleValue;
    } else {
        self.latitude = 39.908722;
        self.longitude = 116.397499;
    }

    NSNumber *acc = [defaults objectForKey:@"accuracy"];
    self.accuracy = (acc && acc.doubleValue > 0) ? acc.doubleValue : 10.0;

    NSNumber *antiRecall = [defaults objectForKey:@"antiRecall"];
    self.antiRecall = antiRecall ? antiRecall.boolValue : YES;

    NSNumber *autoEnabled = [defaults objectForKey:@"autoSendEnabled"];
    self.autoSendEnabled = autoEnabled ? autoEnabled.boolValue : NO;
    id webhook = [defaults objectForKey:@"autoSendWebhook"];
    self.autoSendWebhook = [webhook isKindOfClass:[NSString class]] ? webhook : @"";
    id content = [defaults objectForKey:@"autoSendContent"];
    self.autoSendContent = [content isKindOfClass:[NSString class]] ? content : @"";
    NSNumber *interval = [defaults objectForKey:@"autoSendInterval"];
    double intervalValue = interval ? interval.doubleValue : 60.0;
    self.autoSendInterval = intervalValue >= 10.0 ? intervalValue : 60.0;

    NSNumber *autoRedPacket = [defaults objectForKey:@"autoRedPacket"];
    self.autoRedPacket = autoRedPacket ? autoRedPacket.boolValue : NO;
    NSNumber *autoRedPacketOwner = [defaults objectForKey:@"autoRedPacketOwner"];
    self.autoRedPacketOwner = autoRedPacketOwner ? autoRedPacketOwner.boolValue : NO;
    NSNumber *autoCollect = [defaults objectForKey:@"autoCollect"];
    self.autoCollect = autoCollect ? autoCollect.boolValue : NO;
    NSNumber *autoReplyEnabled = [defaults objectForKey:@"autoReplyEnabled"];
    self.autoReplyEnabled = autoReplyEnabled ? autoReplyEnabled.boolValue : NO;
    id replyKeywords = [defaults objectForKey:@"autoReplyKeywords"];
    self.autoReplyKeywords = [replyKeywords isKindOfClass:[NSString class]] ? replyKeywords : @"";
    id replyText = [defaults objectForKey:@"autoReplyText"];
    self.autoReplyText = [replyText isKindOfClass:[NSString class]] ? replyText : @"";
    NSNumber *replyCooldown = [defaults objectForKey:@"autoReplyCooldown"];
    double cooldownValue = replyCooldown ? replyCooldown.doubleValue : 10.0;
    self.autoReplyCooldown = cooldownValue > 0 ? cooldownValue : 10.0;

    [_presets removeAllObjects];
    id rawPresets = [defaults objectForKey:@"presets"];
    if ([rawPresets isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)rawPresets) {
            if (![item isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            ZLPreset *preset = [ZLPreset presetWithDictionary:(NSDictionary *)item];
            if (preset) {
                [_presets addObject:preset];
            }
        }
    }
    if (_presets.count == 0) {
        [_presets addObjectsFromArray:[ZLConfig defaultPresets]];
    }
}

- (void)save {
    NSUserDefaults *defaults = _defaults;
    [defaults setObject:@(self.enabled) forKey:@"enabled"];
    [defaults setObject:@(self.deepMode) forKey:@"deepMode"];
    [defaults setObject:@(self.latitude) forKey:@"latitude"];
    [defaults setObject:@(self.longitude) forKey:@"longitude"];
    [defaults setObject:@(self.accuracy) forKey:@"accuracy"];

    [defaults setObject:@(self.antiRecall) forKey:@"antiRecall"];
    [defaults setObject:@(self.autoSendEnabled) forKey:@"autoSendEnabled"];
    [defaults setObject:(self.autoSendWebhook ?: @"") forKey:@"autoSendWebhook"];
    [defaults setObject:(self.autoSendContent ?: @"") forKey:@"autoSendContent"];
    [defaults setObject:@(self.autoSendInterval) forKey:@"autoSendInterval"];

    [defaults setObject:@(self.autoRedPacket) forKey:@"autoRedPacket"];
    [defaults setObject:@(self.autoRedPacketOwner) forKey:@"autoRedPacketOwner"];
    [defaults setObject:@(self.autoCollect) forKey:@"autoCollect"];
    [defaults setObject:@(self.autoReplyEnabled) forKey:@"autoReplyEnabled"];
    [defaults setObject:(self.autoReplyKeywords ?: @"") forKey:@"autoReplyKeywords"];
    [defaults setObject:(self.autoReplyText ?: @"") forKey:@"autoReplyText"];
    [defaults setObject:@(self.autoReplyCooldown) forKey:@"autoReplyCooldown"];

    NSMutableArray *list = [NSMutableArray array];
    for (ZLPreset *preset in _presets) {
        [list addObject:[preset dictionary]];
    }
    [defaults setObject:list forKey:@"presets"];
    [defaults synchronize];
}

- (void)addPresetWithName:(NSString *)name latitude:(double)latitude longitude:(double)longitude {
    if (!name) {
        name = @"";
    }
    ZLPreset *preset = [ZLPreset presetWithName:name latitude:latitude longitude:longitude];
    [_presets insertObject:preset atIndex:0];
    while (_presets.count > 10) {
        [_presets removeLastObject];
    }
    [self save];
}

- (void)removePresetAtIndex:(NSUInteger)index {
    if (index >= _presets.count) {
        return;
    }
    [_presets removeObjectAtIndex:index];
    [self save];
}

- (NSArray<NSDictionary *> *)changelog {
    return @[
        @{
            @"ver"   : ZL_VERSION,
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"自动回复（钉钉内消息触发，非群机器人）：Hook 会话列表更新监听新文本消息，按关键词过滤 + 同会话冷却 + 消息去重，自动调用发送接口回复（探测 DTMessageService / DTMessageServiceV2 / WKMessageService）",
                @"自动抢红包：Hook DTConversationListDataSource 会话更新，解析 latestMessage.attachmentsJson（contentType 901/902/905）并调 DTRedEnvelopServiceFactory defaultServiceIMP pickRedEnvelopCluster:clusterId:… 自动领取",
                @"自动收款（实验性）：扫描钉钉窗口里的「确认收款 / 立即收款 / 确认收钱 / 接收转账 / 确认接收」按钮并自动点击",
                @"增强页新增以上三组开关/输入框与各自 Hook 状态行；导出诊断文件补充发送/转账/钱包相关类方法",
            ],
        },
        @{
            @"ver"   : @"1.3.0",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"新增「增强」页：消息防撤回开关、自动发消息（钉钉群机器人 Webhook）、运行诊断导出",
                @"防撤回参考开源 iOS 钉钉插件 DingDingPod：Hook DTBizMessage -setRecallStatus:（非自己的消息强制 0）、DTMessageControllerDataSource -setMessages:（历史已撤回消息还原 recallStatus=0）、YYLabel -setAttributedText:（撤回提示改写为「试图撤回一条消息（已拦截）」）",
                @"自动发消息：填群机器人 Webhook + 内容 + 间隔（≥10 秒，默认 60），开启后定时 POST 文本消息，可随时停止；仅钉钉前台运行时触发",
                @"「导出诊断到 Documents/zll_diag.txt」：列出钉钉消息相关类名/方法（供类名变化时适配）；防撤回类未找到时界面显示「未找到」",
            ],
        },
        @{
            @"ver"   : @"1.2.0",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"新增「地图选点」：点定位页按钮打开系统地图，拖动地图让中心准星对准目标位置，底部实时显示中心坐标",
                @"地图页提供「回到当前 / 取消 / 使用此位置」；确认后立即保存坐标并开启伪装",
                @"地图 MKMapView 首次点开时才创建，不增加钉钉启动耗时与内存",
            ],
        },
        @{
            @"ver"   : @"1.1.2",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"修复启动闪退根因：setCollapsed: 自定义 setter 内误写 self.collapsed = collapsed 导致无限递归栈溢出（EXC_BAD_ACCESS），改用 ivar _collapsed",
                @"保留无窗口穿透浮层（挂钉钉 keyWindow 子视图），输入框直接用钉钉窗口键盘",
            ],
        },
        @{
            @"ver"   : @"1.1.1",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"v1.1.0 实测仍闪退（已去掉 UIWindow）→ 新增三段排障 dylib 逐段定位",
                @"diag1=只初始化配置；diag2=只给钉钉窗口加透明空视图；diag3=只构建悬浮界面但不挂窗口",
            ],
        },
        @{
            @"ver"   : @"1.1.0",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"去掉独立 UIWindow，悬浮球与面板改为直接挂到钉钉 keyWindow 的穿透子视图",
                @"不再创建窗口 / 不抢 keyWindow / 不改状态栏，输入框直接使用钉钉窗口键盘",
                @"由 1s 定时器维持浮层位于钉钉窗口最上层（弹窗展示期间不抢层级）",
                @"保留 hookonly 无界面排障版用于对比验证",
            ],
        },
        @{
            @"ver"   : @"1.0.2",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"对照开源钉钉打卡插件，新增 JSAPI 定位回调 Hook：LAActionResponse -_callbackWithResult:keep:errorCode:errorMessage: 改写 device.geolocation 的 latitude / longitude / accuracy",
                @"悬浮窗改为应用激活后延迟 1.2 秒再创建，进一步降低启动期干扰",
                @"新增排障用无窗口版 ZiyaoLocation-hookonly.dylib（只装 Hook 不建悬浮窗，用于定位闪退来源）",
            ],
        },
        @{
            @"ver"   : @"1.0.1",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"修复注入后启动闪退风险：构造器只安装 Hook，不初始化 UI / 偏好设置",
                @"悬浮窗延后到应用进入前台激活后创建（失败重试），全程异常保护",
                @"面板构建失败时自动放弃悬浮窗，不影响钉钉本体运行",
                @"构建改为单架构 arm64，减小体积、避免胖二进制切片问题",
            ],
        },
        @{
            @"ver"   : @"1.0.0",
            @"date"  : @"2026-12-16",
            @"items" : @[
                @"首个正式版本，适配钉钉 9.0.2（iOS 16.4.1 / iPhone 14 Pro）",
                @"悬浮窗可视化界面：经纬度输入、常用地点、一键开启与还原",
                @"Hook CLLocationManager 定位回调与 CLLocation 坐标读取",
                @"同时兼容高德定位 AMapLocationManager 代理回调",
                @"内置「更新日志」与「关于作者」页面",
            ],
        },
        @{
            @"ver"   : @"1.0.0-beta",
            @"date"  : @"2026-12-10",
            @"items" : @[
                @"完成定位 Hook 原理验证与悬浮窗原型",
                @"确定使用系统运行时直接替换方法实现，无需 Substrate 头文件",
            ],
        },
    ];
}

@end
