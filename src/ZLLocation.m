//
//  ZLLocation.m
//  知遥定位 · 定位 Hook 核心
//
//  注入点（全部为运行时替换，不依赖 Substrate / Logos）：
//    1. -[CLLocationManager location]                         返回伪造位置
//    2. -[CLLocationManager startUpdatingLocation]            启动 1s 定时向 delegate 推送伪造更新
//    3. -[CLLocationManager stopUpdatingLocation]             停止推送
//    4. -[CLLocationManager requestLocation]                  单次定位回调替换
//    5. -[CLLocationManager startMonitoringSignificantLocationChanges] / stop...
//    6. -[CLLocation coordinate / altitude / horizontalAccuracy / verticalAccuracy / speed / course / timestamp]
//       深度伪装：应用直接读取 CLLocation 对象属性也只会拿到伪造值
//    7. -[AMapLocationManager startUpdatingLocation / stopUpdatingLocation / location]
//       兼容高德定位 SDK：向 amapLocationManager:didUpdateLocation: 回调推送伪造位置
//

#import "ZLLocation.h"
#import "ZLConfig.h"
#import <objc/runtime.h>

@protocol ZLAMapDelegateShim <NSObject>
@optional
- (void)amapLocationManager:(id)manager didUpdateLocation:(CLLocation *)location;
- (void)amapLocationManager:(id)manager didUpdateLocation:(CLLocation *)location reGeocode:(id)regeocode;
@end

static NSHashTable *gManagers = nil;     // CLLocationManager（弱引用）
static NSHashTable *gAMapManagers = nil; // AMapLocationManager（弱引用）
static char kZLManagerTimerKey;

static void ZLPushFakeToManager(CLLocationManager *manager);
static void ZLPushFakeToAMap(id manager);
static void ZLEnsureManagerTimer(CLLocationManager *manager);
static void ZLEnsureAMapTimer(id manager);
static void ZLStopManagerTimer(id object);

#pragma mark - 伪造位置

CLLocation *ZLMakeFakeLocation(void) {
    ZLConfig *config = [ZLConfig shared];
    CLLocationAccuracy accuracy = config.accuracy > 0 ? config.accuracy : 10.0;
    return [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(config.latitude, config.longitude)
                                          altitude:50.0
                                horizontalAccuracy:accuracy
                                  verticalAccuracy:accuracy
                                            course:0
                                             speed:0
                                         timestamp:[NSDate date]];
}

#pragma mark - 原始 IMP 保存

static CLLocation *(*gOrigCLMLocation)(id, SEL) = NULL;
static void (*gOrigCLMStartUpdating)(id, SEL) = NULL;
static void (*gOrigCLMStopUpdating)(id, SEL) = NULL;
static void (*gOrigCLMRequestLocation)(id, SEL) = NULL;
static void (*gOrigCLMStartMonitoring)(id, SEL) = NULL;
static void (*gOrigCLMStopMonitoring)(id, SEL) = NULL;

static CLLocationCoordinate2D (*gOrigCLCoordinate)(id, SEL) = NULL;
static CLLocationDistance (*gOrigCLAltitude)(id, SEL) = NULL;
static CLLocationAccuracy (*gOrigCLHorizontalAccuracy)(id, SEL) = NULL;
static CLLocationAccuracy (*gOrigCLVerticalAccuracy)(id, SEL) = NULL;
static CLLocationSpeed (*gOrigCLSpeed)(id, SEL) = NULL;
static CLLocationDirection (*gOrigCLCourse)(id, SEL) = NULL;
static NSDate *(*gOrigCLTimestamp)(id, SEL) = NULL;

static void (*gOrigAMapStart)(id, SEL) = NULL;
static void (*gOrigAMapStop)(id, SEL) = NULL;
static CLLocation *(*gOrigAMapLocation)(id, SEL) = NULL;

static IMP ZLReplaceMethod(Class cls, SEL sel, IMP newImp) {
    if (!cls) {
        return NULL;
    }
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) {
        return NULL;
    }
    return method_setImplementation(method, newImp);
}

#pragma mark - 定时推送

static void ZLEnsureManagerTimer(CLLocationManager *manager) {
    NSTimer *old = objc_getAssociatedObject(manager, &kZLManagerTimerKey);
    if (old && old.isValid) {
        return;
    }
    __weak CLLocationManager *weakManager = manager;
    NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
        CLLocationManager *strongManager = weakManager;
        if (!strongManager) {
            [t invalidate];
            return;
        }
        ZLPushFakeToManager(strongManager);
    }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    objc_setAssociatedObject(manager, &kZLManagerTimerKey, timer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ZLEnsureAMapTimer(id manager) {
    NSTimer *old = objc_getAssociatedObject(manager, &kZLManagerTimerKey);
    if (old && old.isValid) {
        return;
    }
    __weak id weakManager = manager;
    NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
        id strongManager = weakManager;
        if (!strongManager) {
            [t invalidate];
            return;
        }
        ZLPushFakeToAMap(strongManager);
    }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    objc_setAssociatedObject(manager, &kZLManagerTimerKey, timer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ZLStopManagerTimer(id object) {
    NSTimer *timer = objc_getAssociatedObject(object, &kZLManagerTimerKey);
    if (timer) {
        [timer invalidate];
        objc_setAssociatedObject(object, &kZLManagerTimerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void ZLPushFakeToManager(CLLocationManager *manager) {
    if (!manager) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![ZLConfig shared].enabled) {
            return;
        }
        id<CLLocationManagerDelegate> delegate = manager.delegate;
        if (!delegate) {
            return;
        }
        if (![delegate respondsToSelector:@selector(locationManager:didUpdateLocations:)]) {
            return;
        }
        CLLocation *fake = ZLMakeFakeLocation();
        [delegate locationManager:manager didUpdateLocations:@[fake]];
    });
}

static void ZLPushFakeToAMap(id manager) {
    if (!manager) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![ZLConfig shared].enabled) {
            return;
        }
        id<ZLAMapDelegateShim> delegate = nil;
        @try {
            delegate = [manager valueForKey:@"delegate"];
        } @catch (__unused NSException *exception) {
            delegate = nil;
        }
        if (!delegate) {
            return;
        }
        CLLocation *fake = ZLMakeFakeLocation();
        if ([delegate respondsToSelector:@selector(amapLocationManager:didUpdateLocation:reGeocode:)]) {
            [delegate amapLocationManager:manager didUpdateLocation:fake reGeocode:nil];
        } else if ([delegate respondsToSelector:@selector(amapLocationManager:didUpdateLocation:)]) {
            [delegate amapLocationManager:manager didUpdateLocation:fake];
        }
    });
}

#pragma mark - CLLocationManager Hooks

static void ZLRegisterManager(CLLocationManager *manager, BOOL pushNow) {
    if (!manager) {
        return;
    }
    @synchronized (gManagers) {
        if (gManagers) {
            [gManagers addObject:manager];
        }
    }
    ZLEnsureManagerTimer(manager);
    if (pushNow) {
        ZLPushFakeToManager(manager);
    }
}

static CLLocation *ZLHook_CLMLocation(id self, SEL _cmd) {
    if ([ZLConfig shared].enabled) {
        return ZLMakeFakeLocation();
    }
    return gOrigCLMLocation ? gOrigCLMLocation(self, _cmd) : nil;
}

static void ZLHook_CLMStartUpdating(id self, SEL _cmd) {
    if (gOrigCLMStartUpdating) {
        gOrigCLMStartUpdating(self, _cmd);
    }
    CLLocationManager *manager = (CLLocationManager *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ZLRegisterManager(manager, [ZLConfig shared].enabled);
    });
}

static void ZLHook_CLMStopUpdating(id self, SEL _cmd) {
    CLLocationManager *manager = (CLLocationManager *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ZLStopManagerTimer(manager);
        @synchronized (gManagers) {
            [gManagers removeObject:manager];
        }
    });
    if (gOrigCLMStopUpdating) {
        gOrigCLMStopUpdating(self, _cmd);
    }
}

static void ZLHook_CLMRequestLocation(id self, SEL _cmd) {
    if (gOrigCLMRequestLocation) {
        gOrigCLMRequestLocation(self, _cmd);
    }
    CLLocationManager *manager = (CLLocationManager *)self;
    if (![ZLConfig shared].enabled) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ZLPushFakeToManager(manager);
    });
}

static void ZLHook_CLMStartMonitoring(id self, SEL _cmd) {
    if (gOrigCLMStartMonitoring) {
        gOrigCLMStartMonitoring(self, _cmd);
    }
    CLLocationManager *manager = (CLLocationManager *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ZLRegisterManager(manager, [ZLConfig shared].enabled);
    });
}

static void ZLHook_CLMStopMonitoring(id self, SEL _cmd) {
    CLLocationManager *manager = (CLLocationManager *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ZLStopManagerTimer(manager);
        @synchronized (gManagers) {
            [gManagers removeObject:manager];
        }
    });
    if (gOrigCLMStopMonitoring) {
        gOrigCLMStopMonitoring(self, _cmd);
    }
}

#pragma mark - CLLocation 深度伪装 Hooks

static CLLocationCoordinate2D ZLHook_CLCoordinate(id self, SEL _cmd) {
    ZLConfig *config = [ZLConfig shared];
    if (config.enabled && config.deepMode) {
        return CLLocationCoordinate2DMake(config.latitude, config.longitude);
    }
    return gOrigCLCoordinate ? gOrigCLCoordinate(self, _cmd) : kCLLocationCoordinate2DInvalid;
}

static CLLocationDistance ZLHook_CLAltitude(id self, SEL _cmd) {
    ZLConfig *config = [ZLConfig shared];
    if (config.enabled && config.deepMode) {
        return 50.0;
    }
    return gOrigCLAltitude ? gOrigCLAltitude(self, _cmd) : 0.0;
}

static CLLocationAccuracy ZLHook_CLHorizontalAccuracy(id self, SEL _cmd) {
    ZLConfig *config = [ZLConfig shared];
    if (config.enabled && config.deepMode) {
        return config.accuracy > 0 ? config.accuracy : 10.0;
    }
    return gOrigCLHorizontalAccuracy ? gOrigCLHorizontalAccuracy(self, _cmd) : 0.0;
}

static CLLocationAccuracy ZLHook_CLVerticalAccuracy(id self, SEL _cmd) {
    ZLConfig *config = [ZLConfig shared];
    if (config.enabled && config.deepMode) {
        return config.accuracy > 0 ? config.accuracy : 10.0;
    }
    return gOrigCLVerticalAccuracy ? gOrigCLVerticalAccuracy(self, _cmd) : 0.0;
}

static CLLocationSpeed ZLHook_CLSpeed(id self, SEL _cmd) {
    ZLConfig *config = [ZLConfig shared];
    if (config.enabled && config.deepMode) {
        return 0.0;
    }
    return gOrigCLSpeed ? gOrigCLSpeed(self, _cmd) : 0.0;
}

static CLLocationDirection ZLHook_CLCourse(id self, SEL _cmd) {
    ZLConfig *config = [ZLConfig shared];
    if (config.enabled && config.deepMode) {
        return 0.0;
    }
    return gOrigCLCourse ? gOrigCLCourse(self, _cmd) : 0.0;
}

static NSDate *ZLHook_CLTimestamp(id self, SEL _cmd) {
    ZLConfig *config = [ZLConfig shared];
    if (config.enabled && config.deepMode) {
        return [NSDate date];
    }
    return gOrigCLTimestamp ? gOrigCLTimestamp(self, _cmd) : nil;
}

#pragma mark - AMapLocationManager Hooks（高德定位 SDK）

static void ZLHook_AMapStartUpdating(id self, SEL _cmd) {
    if (gOrigAMapStart) {
        gOrigAMapStart(self, _cmd);
    }
    id manager = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gAMapManagers) {
            return;
        }
        @synchronized (gAMapManagers) {
            [gAMapManagers addObject:manager];
        }
        ZLEnsureAMapTimer(manager);
        if ([ZLConfig shared].enabled) {
            ZLPushFakeToAMap(manager);
        }
    });
}

static void ZLHook_AMapStopUpdating(id self, SEL _cmd) {
    id manager = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ZLStopManagerTimer(manager);
        @synchronized (gAMapManagers) {
            [gAMapManagers removeObject:manager];
        }
    });
    if (gOrigAMapStop) {
        gOrigAMapStop(self, _cmd);
    }
}

static CLLocation *ZLHook_AMapLocation(id self, SEL _cmd) {
    if ([ZLConfig shared].enabled) {
        return ZLMakeFakeLocation();
    }
    return gOrigAMapLocation ? gOrigAMapLocation(self, _cmd) : nil;
}

static void ZLInstallAMapHooks(void) {
    Class amapClass = objc_getClass("AMapLocationManager");
    if (!amapClass) {
        return;
    }
    gOrigAMapStart = (void (*)(id, SEL))(void *)ZLReplaceMethod(amapClass, @selector(startUpdatingLocation), (IMP)ZLHook_AMapStartUpdating);
    gOrigAMapStop = (void (*)(id, SEL))(void *)ZLReplaceMethod(amapClass, @selector(stopUpdatingLocation), (IMP)ZLHook_AMapStopUpdating);
    if (class_getInstanceMethod(amapClass, @selector(location))) {
        gOrigAMapLocation = (CLLocation *(*)(id, SEL))(void *)ZLReplaceMethod(amapClass, @selector(location), (IMP)ZLHook_AMapLocation);
    }
}

#pragma mark - 钉钉 JSAPI 定位回调 Hooks（参考开源钉钉打卡插件）

/*
 * 钉钉考勤打卡页是 H5，通过 JSAPI「device.geolocation」获取定位：
 *   LAActionResponse -_callbackWithResult:keep:errorCode:errorMessage:
 * 回调字典里带 latitude / longitude / accuracy 等字段（开源项目 base 于此 hook）。
 * 类名/方法名在不同钉钉版本可能变化，全部按运行时查找，找不到就静默跳过。
 */

static void (*gOrigLACallback)(id, SEL, id, BOOL, long long, id) = NULL;

static id ZLValueForKeySafely(id object, NSString *key) {
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static id ZLRewriteGeoDictionary(id value) {
    if (![value isKindOfClass:[NSDictionary class]]) {
        return value;
    }
    NSDictionary *dict = (NSDictionary *)value;
    id lat = dict[@"latitude"];
    id lng = dict[@"longitude"];
    if (!([lat isKindOfClass:[NSString class]] || [lat isKindOfClass:[NSNumber class]])) {
        return value;
    }
    if (!([lng isKindOfClass:[NSString class]] || [lng isKindOfClass:[NSNumber class]])) {
        return value;
    }
    ZLConfig *config = [ZLConfig shared];
    NSMutableDictionary *mutable = [dict mutableCopy];
    mutable[@"latitude"] = [NSString stringWithFormat:@"%.6f", config.latitude];
    mutable[@"longitude"] = [NSString stringWithFormat:@"%.6f", config.longitude];
    if (dict[@"accuracy"] != nil) {
        mutable[@"accuracy"] = [NSString stringWithFormat:@"%.0f", config.accuracy > 0 ? config.accuracy : 10.0];
    }
    return [mutable copy];
}

static void ZLHook_LACallback(id self, SEL _cmd, id result, BOOL keep, long long errorCode, id errorMessage) {
    if ([ZLConfig shared].enabled) {
        @try {
            id pluginName = ZLValueForKeySafely(self, @"pluginName");
            id actionName = ZLValueForKeySafely(self, @"actionName");
            BOOL geoPlugin = YES;
            if ([pluginName isKindOfClass:[NSString class]]) {
                geoPlugin = ([pluginName rangeOfString:@"geolocation" options:NSCaseInsensitiveSearch].location != NSNotFound);
            }
            BOOL geoAction = YES;
            if ([actionName isKindOfClass:[NSString class]]) {
                geoAction = ([actionName isEqualToString:@"get"] || [actionName isEqualToString:@"start"]);
            }
            if (geoPlugin && geoAction) {
                id fixed = ZLRewriteGeoDictionary(result);
                if (fixed != result) {
                    result = fixed;
                }
            }
        } @catch (__unused NSException *exception) {
        }
    }
    if (gOrigLACallback) {
        gOrigLACallback(self, _cmd, result, keep, errorCode, errorMessage);
    }
}

static void ZLInstallDingTalkBridgeHooks(void) {
    Class laClass = objc_getClass("LAActionResponse");
    if (!laClass) {
        return;
    }
    SEL callbackSel = NSSelectorFromString(@"_callbackWithResult:keep:errorCode:errorMessage:");
    if (class_getInstanceMethod(laClass, callbackSel)) {
        gOrigLACallback = (void (*)(id, SEL, id, BOOL, long long, id))(void *)ZLReplaceMethod(laClass, callbackSel, (IMP)ZLHook_LACallback);
    }
}

#pragma mark - 安装 Hook

void ZLInstallHooks(void) {
    gManagers = [NSHashTable weakObjectsHashTable];
    gAMapManagers = [NSHashTable weakObjectsHashTable];

    Class clmClass = [CLLocationManager class];
    gOrigCLMLocation = (CLLocation *(*)(id, SEL))(void *)ZLReplaceMethod(clmClass, @selector(location), (IMP)ZLHook_CLMLocation);
    gOrigCLMStartUpdating = (void (*)(id, SEL))(void *)ZLReplaceMethod(clmClass, @selector(startUpdatingLocation), (IMP)ZLHook_CLMStartUpdating);
    gOrigCLMStopUpdating = (void (*)(id, SEL))(void *)ZLReplaceMethod(clmClass, @selector(stopUpdatingLocation), (IMP)ZLHook_CLMStopUpdating);
    gOrigCLMRequestLocation = (void (*)(id, SEL))(void *)ZLReplaceMethod(clmClass, @selector(requestLocation), (IMP)ZLHook_CLMRequestLocation);
    gOrigCLMStartMonitoring = (void (*)(id, SEL))(void *)ZLReplaceMethod(clmClass, @selector(startMonitoringSignificantLocationChanges), (IMP)ZLHook_CLMStartMonitoring);
    gOrigCLMStopMonitoring = (void (*)(id, SEL))(void *)ZLReplaceMethod(clmClass, @selector(stopMonitoringSignificantLocationChanges), (IMP)ZLHook_CLMStopMonitoring);

    Class clClass = [CLLocation class];
    gOrigCLCoordinate = (CLLocationCoordinate2D (*)(id, SEL))(void *)ZLReplaceMethod(clClass, @selector(coordinate), (IMP)ZLHook_CLCoordinate);
    gOrigCLAltitude = (CLLocationDistance (*)(id, SEL))(void *)ZLReplaceMethod(clClass, @selector(altitude), (IMP)ZLHook_CLAltitude);
    gOrigCLHorizontalAccuracy = (CLLocationAccuracy (*)(id, SEL))(void *)ZLReplaceMethod(clClass, @selector(horizontalAccuracy), (IMP)ZLHook_CLHorizontalAccuracy);
    gOrigCLVerticalAccuracy = (CLLocationAccuracy (*)(id, SEL))(void *)ZLReplaceMethod(clClass, @selector(verticalAccuracy), (IMP)ZLHook_CLVerticalAccuracy);
    gOrigCLSpeed = (CLLocationSpeed (*)(id, SEL))(void *)ZLReplaceMethod(clClass, @selector(speed), (IMP)ZLHook_CLSpeed);
    gOrigCLCourse = (CLLocationDirection (*)(id, SEL))(void *)ZLReplaceMethod(clClass, @selector(course), (IMP)ZLHook_CLCourse);
    gOrigCLTimestamp = (NSDate *(*)(id, SEL))(void *)ZLReplaceMethod(clClass, @selector(timestamp), (IMP)ZLHook_CLTimestamp);

    ZLInstallAMapHooks();
    ZLInstallDingTalkBridgeHooks();
}

#pragma mark - 开关控制

void ZLSpoofDidEnable(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray *managers = nil;
        @synchronized (gManagers) {
            managers = gManagers.allObjects;
        }
        for (CLLocationManager *manager in managers) {
            ZLEnsureManagerTimer(manager);
            ZLPushFakeToManager(manager);
        }
        NSArray *amaps = nil;
        @synchronized (gAMapManagers) {
            amaps = gAMapManagers.allObjects;
        }
        for (id manager in amaps) {
            ZLEnsureAMapTimer(manager);
            ZLPushFakeToAMap(manager);
        }
    });
}

void ZLSpoofDidDisable(void) {
    ZLConfig *config = [ZLConfig shared];
    config.enabled = NO;
    [config save];

    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray *managers = nil;
        @synchronized (gManagers) {
            managers = gManagers.allObjects;
        }
        for (CLLocationManager *manager in managers) {
            CLLocation *real = gOrigCLMLocation ? gOrigCLMLocation(manager, @selector(location)) : nil;
            if (!real) {
                continue;
            }
            id<CLLocationManagerDelegate> delegate = manager.delegate;
            if ([delegate respondsToSelector:@selector(locationManager:didUpdateLocations:)]) {
                [delegate locationManager:manager didUpdateLocations:@[real]];
            }
        }
    });
}
