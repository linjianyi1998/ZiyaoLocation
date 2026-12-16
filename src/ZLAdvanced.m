//
//  ZLAdvanced.m
//  知遥定位 · 增强功能：消息防撤回 / 自动发消息（群机器人 Webhook）/ 运行诊断
//

#import "ZLAdvanced.h"
#import "ZLConfig.h"
#import <objc/runtime.h>

#pragma mark - 防撤回 Hook 状态

static void (*gOrigSetRecallStatus)(id, SEL, long long) = NULL;
static void (*gOrigDTSetMessages)(id, SEL, id) = NULL;
static void (*gOrigYYSetAttributedText)(id, SEL, id) = NULL;
static BOOL gHookedBiz = NO;
static BOOL gHookedDS = NO;
static BOOL gHookedYY = NO;

/// 安全读取 KVC（键不存在时返回 nil，不抛异常）
static id ZLAdvValue(id object, NSString *key) {
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

/// DTBizMessage -setRecallStatus: —— 非自己发送的消息被置为「已撤回」时强行保持 0（不显示撤回态）
static void ZLHook_SetRecallStatus(id self, SEL _cmd, long long value) {
    if (value != 0) {
        ZLConfig *config = [ZLConfig shared];
        if (config.antiRecall) {
            id mine = ZLAdvValue(self, @"isMine");
            if ([mine respondsToSelector:@selector(boolValue)] && ![mine boolValue]) {
                value = 0;
            }
        }
    }
    if (gOrigSetRecallStatus) {
        gOrigSetRecallStatus(self, _cmd, value);
    }
}

/// DTMessageControllerDataSource -setMessages: —— 已撤回的历史消息把 recallStatus 清 0 以保留原气泡
static void ZLHook_DTSetMessages(id self, SEL _cmd, id messages) {
    if ([ZLConfig shared].antiRecall && [messages isKindOfClass:[NSArray class]]) {
        for (id message in (NSArray *)messages) {
            @try {
                id mine = [message valueForKey:@"isMine"];
                if ([mine respondsToSelector:@selector(boolValue)] && [mine boolValue]) {
                    continue;
                }
                id status = [message valueForKey:@"recallStatus"];
                if ([status respondsToSelector:@selector(longLongValue)] && [status longLongValue] > 0) {
                    [message setValue:@0 forKey:@"recallStatus"];
                }
            } @catch (__unused NSException *exception) {
            }
        }
    }
    if (gOrigDTSetMessages) {
        gOrigDTSetMessages(self, _cmd, messages);
    }
}

/// YYLabel -setAttributedText: —— 把「xx撤回了一条消息」提示改写为「已拦截」（不改自己的消息）
static void ZLHook_YYSetAttributedText(id self, SEL _cmd, id attributedText) {
    if ([ZLConfig shared].antiRecall && [attributedText isKindOfClass:[NSAttributedString class]]) {
        NSString *string = [(NSAttributedString *)attributedText string];
        if (string.length > 0 &&
            [string rangeOfString:@"撤回了一条消息"].location != NSNotFound &&
            [string rangeOfString:@"已拦截"].location == NSNotFound &&
            [string rangeOfString:@"已阻止"].location == NSNotFound &&
            [string rangeOfString:@"你"].location == NSNotFound) {
            NSString *replaced = [string stringByReplacingOccurrencesOfString:@"撤回了一条消息"
                                                                    withString:@"试图撤回一条消息（已拦截）"];
            attributedText = [[NSAttributedString alloc] initWithString:replaced attributes:nil];
        }
    }
    if (gOrigYYSetAttributedText) {
        gOrigYYSetAttributedText(self, _cmd, attributedText);
    }
}

void ZLInstallAdvancedHooks(void) {
    @try {
        if (!gHookedBiz) {
            Class cls = objc_getClass("DTBizMessage");
            if (cls) {
                SEL sel = NSSelectorFromString(@"setRecallStatus:");
                Method method = class_getInstanceMethod(cls, sel);
                if (method) {
                    IMP orig = method_setImplementation(method, (IMP)ZLHook_SetRecallStatus);
                    gOrigSetRecallStatus = (void (*)(id, SEL, long long))(void *)orig;
                    gHookedBiz = (orig != NULL);
                }
            }
        }
        if (!gHookedDS) {
            Class cls = objc_getClass("DTMessageControllerDataSource");
            if (cls) {
                SEL sel = NSSelectorFromString(@"setMessages:");
                Method method = class_getInstanceMethod(cls, sel);
                if (method) {
                    IMP orig = method_setImplementation(method, (IMP)ZLHook_DTSetMessages);
                    gOrigDTSetMessages = (void (*)(id, SEL, id))(void *)orig;
                    gHookedDS = (orig != NULL);
                }
            }
        }
        if (!gHookedYY) {
            Class cls = objc_getClass("YYLabel");
            if (cls) {
                SEL sel = NSSelectorFromString(@"setAttributedText:");
                Method method = class_getInstanceMethod(cls, sel);
                if (method) {
                    IMP orig = method_setImplementation(method, (IMP)ZLHook_YYSetAttributedText);
                    gOrigYYSetAttributedText = (void (*)(id, SEL, id))(void *)orig;
                    gHookedYY = (orig != NULL);
                }
            }
        }
    } @catch (__unused NSException *exception) {
    }
}

NSString *ZLAdvancedStatusText(void) {
    return [NSString stringWithFormat:@"防撤回 Hook：DTBizMessage %@ · 数据源 %@ · YYLabel %@",
            gHookedBiz ? @"✓" : @"未找到",
            gHookedDS ? @"✓" : @"未找到",
            gHookedYY ? @"✓" : @"未找到"];
}

#pragma mark - 自动发消息（钉钉群机器人 Webhook）

static NSTimer *gAutoSendTimer = nil;
static NSTimeInterval gNextAutoSendAt = 0;
static NSString *gLastAutoStatus = nil;

NSString *ZLAutoSendLastStatus(void) {
    return gLastAutoStatus ?: @"";
}

void ZLAutoSendResetSchedule(void) {
    gNextAutoSendAt = 0;
}

static void ZLDoSendWebhook(NSString *urlString, NSString *content) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url || url.scheme.length == 0 || url.host.length == 0) {
        gLastAutoStatus = @"上次失败：Webhook 地址无效";
        return;
    }
    NSDictionary *payload = @{
        @"msgtype" : @"text",
        @"text" : @{ @"content" : content ?: @"" },
    };
    NSError *jsonError = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonError];
    if (!body) {
        gLastAutoStatus = @"上次失败：内容序列化失败";
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 10.0;
    [request setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = body;

    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *status = nil;
        if (error) {
            status = [NSString stringWithFormat:@"失败：%@", error.localizedDescription ?: @"网络错误"];
        } else {
            NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
            if (data.length > 0) {
                id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if ([json isKindOfClass:[NSDictionary class]] && json[@"errcode"] != nil) {
                    NSInteger errcode = [json[@"errcode"] integerValue];
                    if (errcode != 0) {
                        NSString *errmsg = [json[@"errmsg"] isKindOfClass:[NSString class]] ? json[@"errmsg"] : @"";
                        status = [NSString stringWithFormat:@"失败：errcode %ld %@", (long)errcode, errmsg];
                    }
                }
            }
            if (!status) {
                status = [NSString stringWithFormat:@"成功（HTTP %ld）", (long)code];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
            fmt.dateFormat = @"HH:mm:ss";
            gLastAutoStatus = [NSString stringWithFormat:@"%@ %@", [fmt stringFromDate:[NSDate date]], status];
        });
    }] resume];
}

static void ZLAutoSendTick(void) {
    if (![NSThread isMainThread]) {
        return;
    }
    ZLConfig *config = [ZLConfig shared];
    if (!config.autoSendEnabled) {
        return;
    }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        return;
    }
    NSString *webhook = config.autoSendWebhook;
    NSString *content = config.autoSendContent;
    if (webhook.length == 0 || content.length == 0) {
        return;
    }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now < gNextAutoSendAt) {
        return;
    }
    double interval = config.autoSendInterval;
    if (interval < 10.0) {
        interval = 10.0;
    }
    gNextAutoSendAt = now + interval;
    ZLDoSendWebhook(webhook, content);
}

void ZLSyncAutoSendTimer(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            ZLSyncAutoSendTimer();
        });
        return;
    }
    if (gAutoSendTimer) {
        return;
    }
    gAutoSendTimer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        ZLAutoSendTick();
    }];
    [[NSRunLoop mainRunLoop] addTimer:gAutoSendTimer forMode:NSRunLoopCommonModes];
}

#pragma mark - 运行诊断导出

NSString *ZLExportRuntimeDiagnostics(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"ZiyaoLocation %@ (%@)\n", ZL_VERSION, ZL_BUILD];
    [out appendFormat:@"%@\n", ZLAdvancedStatusText()];
    ZLConfig *config = [ZLConfig shared];
    [out appendFormat:@"antiRecall=%d autoSendEnabled=%d interval=%.0f\n\n",
     config.antiRecall, config.autoSendEnabled, config.autoSendInterval];
    [out appendString:@"=== 相关类/方法（供适配） ===\n"];

    int classCount = objc_getClassList(NULL, 0);
    if (classCount > 0) {
        Class *classes = (Class *)malloc(sizeof(Class) * (NSUInteger)classCount);
        if (classes) {
            classCount = objc_getClassList(classes, classCount);
            NSArray<NSString *> *classKeywords = @[@"message", @"msg", @"recall", @"revoke", @"conversation", @"chat"];
            NSArray<NSString *> *selectorKeywords = @[@"recall", @"revoke", @"withdraw", @"sendmessage", @"sendmsg", @"sendtext"];
            NSInteger dumped = 0;
            for (int i = 0; i < classCount && dumped < 500; i++) {
                Class cls = classes[i];
                const char *namePtr = class_getName(cls);
                if (!namePtr) {
                    continue;
                }
                NSString *name = [NSString stringWithUTF8String:namePtr];
                if (!name) {
                    continue;
                }
                NSString *lower = name.lowercaseString;
                BOOL matched = NO;
                for (NSString *keyword in classKeywords) {
                    if ([lower containsString:keyword]) {
                        matched = YES;
                        break;
                    }
                }
                if (!matched) {
                    continue;
                }
                NSMutableString *methods = [NSMutableString string];
                unsigned int methodCount = 0;
                Method *methodList = class_copyMethodList(cls, &methodCount);
                for (unsigned int j = 0; j < methodCount; j++) {
                    NSString *selName = NSStringFromSelector(method_getName(methodList[j]));
                    NSString *selLower = selName.lowercaseString;
                    for (NSString *keyword in selectorKeywords) {
                        if ([selLower containsString:keyword]) {
                            if (methods.length > 0) {
                                [methods appendString:@", "];
                            }
                            [methods appendString:selName];
                            break;
                        }
                    }
                }
                if (methodList) {
                    free(methodList);
                }
                if (methods.length > 0) {
                    [out appendFormat:@"%@ : %@\n", name, methods];
                    dumped++;
                }
            }
            free(classes);
            if (dumped == 0) {
                [out appendString:@"(无匹配类)\n"];
            }
        }
    }

    NSString *path = nil;
    @try {
        NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
        path = [docs stringByAppendingPathComponent:@"zll_diag.txt"];
        [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } @catch (__unused NSException *exception) {
        path = nil;
    }
    return path;
}
