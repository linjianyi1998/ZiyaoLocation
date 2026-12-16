//
//  ZLAdvanced.m
//  知遥定位 · 增强/自动化功能：
//    - 消息防撤回（DTBizMessage.recallStatus / 数据源 / YYLabel）
//    - 自动抢红包（参考 iOS 开源 DingTalkNoJailTweak / DingDingPod：
//        Hook DTConversationListDataSource 会话更新 → 解析 latestMessage.attachmentsJson
//        contentType 901/902/905 → 调 DTRedEnvelopServiceFactory defaultServiceIMP
//        pickRedEnvelopCluster:clusterId:successBlock:failureBlock:）
//    - 自动回复（监听同一会话更新回调，解析最新文本消息，按关键词+冷却自动调用发送接口；
//        发送接口运行时探测 DTMessageService / DTMessageServiceV2 / WKMessageService 的
//        sendMessage:toConversation:successBlock:failureBlock:）
//    - 自动收款（在钉钉窗口里扫描「确认收款/立即收款…」按钮并自动点击，实验性）
//    - 自动发消息（钉钉群机器人 Webhook）
//    - 运行诊断导出
//

#import "ZLAdvanced.h"
#import "ZLConfig.h"
#import <objc/runtime.h>

/// 动态调用钉钉内部服务用的分类声明（只声明，不实现；运行时方法存在才调）
@interface NSObject (ZLDTShims)
+ (id)defaultServiceIMP;
- (void)pickRedEnvelopCluster:(long long)sid
                    clusterId:(NSString *)clusterId
                 successBlock:(id)successBlock
                 failureBlock:(id)failureBlock;
- (void)sendMessage:(id)message
     toConversation:(id)conversation
       successBlock:(id)successBlock
       failureBlock:(id)failureBlock;
@end

#pragma mark - 工具

/// 安全读取 KVC（键不存在时返回 nil，不抛异常）
static id ZLAdvValue(id object, NSString *key) {
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *ZLAdvString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

static NSString *ZLAdvTimeString(void) {
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HH:mm:ss";
    return [fmt stringFromDate:[NSDate date]];
}

#pragma mark - 防撤回 Hook（v1.3.0）

static void (*gOrigSetRecallStatus)(id, SEL, long long) = NULL;
static void (*gOrigDTSetMessages)(id, SEL, id) = NULL;
static void (*gOrigYYSetAttributedText)(id, SEL, id) = NULL;
static BOOL gHookedBiz = NO;
static BOOL gHookedDS = NO;
static BOOL gHookedYY = NO;

/// DTBizMessage -setRecallStatus: —— 非自己发送的消息被置为「已撤回」时强行保持 0
static void ZLHook_SetRecallStatus(id self, SEL _cmd, long long value) {
    if (value != 0 && [ZLConfig shared].antiRecall) {
        id mine = ZLAdvValue(self, @"isMine");
        if ([mine respondsToSelector:@selector(boolValue)] && ![mine boolValue]) {
            value = 0;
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

/// YYLabel -setAttributedText: —— 把「撤回了一条消息」提示改写为「已拦截」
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

#pragma mark - 会话更新 Hook（自动抢红包 / 自动回复 共用）

static void (*gOrigConvDidChange)(id, SEL, id, id, unsigned long long, long long, unsigned long long) = NULL;
static BOOL gHookedConvDS = NO;

static void ZLHandleConversationUpdate(id conversation);
static void ZLHandleAutoReplyInternal(id conversation, id latestMessage);
static void ZLClaimRedPacket(long long sid, NSString *clusterId);
static void ZLAttemptSendReply(NSString *text, id conversation, id latestMessage);

static void ZLHook_ConvDidChange(id self, SEL _cmd, id controller, id changedObject,
                                 unsigned long long atIndex, long long changeType, unsigned long long newIndex) {
    if (gOrigConvDidChange) {
        gOrigConvDidChange(self, _cmd, controller, changedObject, atIndex, changeType, newIndex);
    }
    if (!changedObject) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            ZLHandleConversationUpdate(changedObject);
        } @catch (__unused NSException *exception) {
        }
    });
}

static NSString *ZLConversationIdentifier(id conversation, id latestMessage) {
    NSArray<NSString *> *keys = @[@"conversationId", @"cid", @"cId"];
    for (NSString *key in keys) {
        NSString *value = ZLAdvString(ZLAdvValue(latestMessage, key));
        if (value.length > 0) {
            return value;
        }
    }
    for (NSString *key in keys) {
        NSString *value = ZLAdvString(ZLAdvValue(conversation, key));
        if (value.length > 0) {
            return value;
        }
    }
    return @"default";
}

static void ZLHandleConversationUpdate(id conversation) {
    ZLConfig *config = [ZLConfig shared];
    if (!config.autoRedPacket && !config.autoReplyEnabled) {
        return;
    }
    id latestMessage = ZLAdvValue(conversation, @"latestMessage");
    if (!latestMessage) {
        return;
    }
    if (config.autoRedPacket) {
        @try {
            id isMineObj = ZLAdvValue(latestMessage, @"isMine");
            BOOL isMine = [isMineObj respondsToSelector:@selector(boolValue)] ? [isMineObj boolValue] : NO;
            if (!isMine || config.autoRedPacketOwner) {
                id attachmentsJson = ZLAdvValue(latestMessage, @"attachmentsJson");
                if ([attachmentsJson isKindOfClass:[NSString class]] && [(NSString *)attachmentsJson length] > 0) {
                    NSData *data = [(NSString *)attachmentsJson dataUsingEncoding:NSUTF8StringEncoding];
                    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                    if ([parsed isKindOfClass:[NSDictionary class]]) {
                        NSDictionary *dict = (NSDictionary *)parsed;
                        NSInteger contentType = [dict[@"contentType"] isKindOfClass:[NSNumber class]]
                            ? [dict[@"contentType"] integerValue] : 0;
                        if (contentType == 901 || contentType == 902 || contentType == 905) {
                            NSArray *attachments = dict[@"attachments"];
                            if ([attachments isKindOfClass:[NSArray class]]) {
                                for (id item in attachments) {
                                    if (![item isKindOfClass:[NSDictionary class]]) {
                                        continue;
                                    }
                                    NSDictionary *extension = ((NSDictionary *)item)[@"extension"];
                                    if (![extension isKindOfClass:[NSDictionary class]]) {
                                        continue;
                                    }
                                    NSString *clusterId = ZLAdvString(extension[@"clusterid"]);
                                    id sidObj = extension[@"sid"];
                                    if (clusterId.length == 0 || sidObj == nil) {
                                        continue;
                                    }
                                    long long sid = [sidObj respondsToSelector:@selector(longLongValue)]
                                        ? [sidObj longLongValue] : 0;
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                        ZLClaimRedPacket(sid, clusterId);
                                    });
                                }
                            }
                        }
                    }
                }
            }
        } @catch (__unused NSException *exception) {
        }
    }
    if (config.autoReplyEnabled) {
        @try {
            ZLHandleAutoReplyInternal(conversation, latestMessage);
        } @catch (__unused NSException *exception) {
        }
    }
}

#pragma mark - 自动抢红包（参考 DingTalkNoJailTweak / DingDingPod）

static NSMutableSet<NSString *> *gHandledClusters = nil;
static NSInteger gRedPacketCount = 0;
static NSString *gLastRedPacketStatus = nil;

static void ZLClaimRedPacket(long long sid, NSString *clusterId) {
    if (![ZLConfig shared].autoRedPacket || clusterId.length == 0) {
        return;
    }
    if (!gHandledClusters) {
        gHandledClusters = [NSMutableSet set];
    }
    if ([gHandledClusters containsObject:clusterId]) {
        return;
    }
    [gHandledClusters addObject:clusterId];
    if (gHandledClusters.count > 300) {
        [gHandledClusters removeAllObjects];
        [gHandledClusters addObject:clusterId];
    }

    Class factory = objc_getClass("DTRedEnvelopServiceFactory");
    if (!factory) {
        gLastRedPacketStatus = [NSString stringWithFormat:@"%@ 未找到红包服务工厂", ZLAdvTimeString()];
        return;
    }
    @try {
        id service = [(id)factory defaultServiceIMP];
        if (!service) {
            gLastRedPacketStatus = [NSString stringWithFormat:@"%@ 红包服务为空", ZLAdvTimeString()];
            return;
        }
        SEL pickSel = NSSelectorFromString(@"pickRedEnvelopCluster:clusterId:successBlock:failureBlock:");
        if (![service respondsToSelector:pickSel]) {
            gLastRedPacketStatus = [NSString stringWithFormat:@"%@ 缺少领红包接口", ZLAdvTimeString()];
            return;
        }
        [service pickRedEnvelopCluster:sid clusterId:clusterId successBlock:nil failureBlock:nil];
        gRedPacketCount++;
        gLastRedPacketStatus = [NSString stringWithFormat:@"%@ 已领取（%@）", ZLAdvTimeString(), clusterId];
    } @catch (__unused NSException *exception) {
        gLastRedPacketStatus = [NSString stringWithFormat:@"%@ 调用异常", ZLAdvTimeString()];
    }
}

#pragma mark - 自动回复（实验性）

static NSMutableDictionary<NSString *, NSNumber *> *gLastReplyTimes = nil;
static NSMutableSet<NSString *> *gHandledMessageKeys = nil;
static NSString *gLastReplyStatus = nil;
static id gCachedSendService = nil;

static id ZLFindSendService(void) {
    if (gCachedSendService) {
        return gCachedSendService;
    }
    NSArray<NSString *> *names = @[@"DTMessageService", @"DTMessageServiceV2", @"WKMessageService"];
    SEL sendSel = NSSelectorFromString(@"sendMessage:toConversation:successBlock:failureBlock:");
    for (NSString *name in names) {
        Class cls = NSClassFromString(name);
        if (!cls) {
            continue;
        }
        if (!class_getInstanceMethod(cls, sendSel)) {
            continue;
        }
        id instance = nil;
        @try {
            SEL sharedSel = NSSelectorFromString(@"sharedInstance");
            if ([cls respondsToSelector:sharedSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                instance = [(id)cls performSelector:sharedSel];
#pragma clang diagnostic pop
            }
            if (!instance) {
                instance = [[(id)cls alloc] init];
            }
        } @catch (__unused NSException *exception) {
            instance = nil;
        }
        if (instance && [instance respondsToSelector:sendSel]) {
            gCachedSendService = instance;
            return instance;
        }
    }
    return nil;
}

static id ZLBuildReplyMessage(NSString *text, NSString *convId) {
    Class msgClass = NSClassFromString(@"WKBizMessage");
    if (!msgClass) {
        msgClass = NSClassFromString(@"DTBizMessage");
    }
    if (!msgClass) {
        return nil;
    }
    id reply = nil;
    @try {
        reply = [[msgClass alloc] init];
    } @catch (__unused NSException *exception) {
        reply = nil;
    }
    if (!reply) {
        return nil;
    }
    NSDictionary *fields = @{
        @"content" : text ?: @"",
        @"isMine" : @YES,
        @"attachmentsType" : @0,
        @"messageType" : @0,
        @"attachmentsJson" : @"",
        @"recallStatus" : @0,
        @"sendStatus" : @0,
        @"messageId" : @0,
    };
    for (NSString *key in fields) {
        @try {
            [reply setValue:fields[key] forKey:key];
        } @catch (__unused NSException *exception) {
        }
    }
    @try {
        [reply setValue:[[NSUUID UUID] UUIDString] forKey:@"localMid"];
    } @catch (__unused NSException *exception) {
    }
    @try {
        [reply setValue:@((long long)([[NSDate date] timeIntervalSince1970] * 1000.0)) forKey:@"createdAt"];
    } @catch (__unused NSException *exception) {
    }
    if (convId.length > 0) {
        @try {
            [reply setValue:convId forKey:@"conversationId"];
        } @catch (__unused NSException *exception) {
        }
    }
    return reply;
}

static void ZLAttemptSendReply(NSString *text, id conversation, id latestMessage) {
    id service = ZLFindSendService();
    if (!service) {
        gLastReplyStatus = [NSString stringWithFormat:@"%@ 未找到发送接口", ZLAdvTimeString()];
        return;
    }
    NSString *convId = ZLConversationIdentifier(conversation, latestMessage);
    id replyMessage = ZLBuildReplyMessage(text, convId);
    if (!replyMessage) {
        gLastReplyStatus = [NSString stringWithFormat:@"%@ 构造回复消息失败", ZLAdvTimeString()];
        return;
    }
    @try {
        [service sendMessage:replyMessage
             toConversation:conversation
               successBlock:^(id result) {
                   dispatch_async(dispatch_get_main_queue(), ^{
                       gLastReplyStatus = [NSString stringWithFormat:@"%@ 回复成功", ZLAdvTimeString()];
                   });
               }
               failureBlock:^(id error) {
                   dispatch_async(dispatch_get_main_queue(), ^{
                       gLastReplyStatus = [NSString stringWithFormat:@"%@ 回复失败", ZLAdvTimeString()];
                   });
               }];
        gLastReplyStatus = [NSString stringWithFormat:@"%@ 已提交回复：「%@」", ZLAdvTimeString(), text];
    } @catch (__unused NSException *exception) {
        gLastReplyStatus = [NSString stringWithFormat:@"%@ 发送接口异常", ZLAdvTimeString()];
    }
}

static void ZLHandleAutoReplyInternal(id conversation, id latestMessage) {
    ZLConfig *config = [ZLConfig shared];
    if (!config.autoReplyEnabled) {
        return;
    }
    // 只回复别人发的文本消息
    id isMineObj = ZLAdvValue(latestMessage, @"isMine");
    if ([isMineObj respondsToSelector:@selector(boolValue)] && [isMineObj boolValue]) {
        return;
    }
    id attachType = ZLAdvValue(latestMessage, @"attachmentsType");
    if ([attachType respondsToSelector:@selector(longLongValue)] && [attachType longLongValue] != 0) {
        return;
    }
    NSString *content = ZLAdvString(ZLAdvValue(latestMessage, @"content"));
    if (content.length == 0) {
        return;
    }
    content = [content stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (content.length == 0) {
        return;
    }
    if ([content rangeOfString:@"撤回"].location != NSNotFound ||
        [content rangeOfString:@"红包"].location != NSNotFound) {
        return;
    }

    // 仅处理近期新消息（createdAt 可能是秒或毫秒）
    id createdObj = ZLAdvValue(latestMessage, @"createdAt");
    if ([createdObj respondsToSelector:@selector(longLongValue)]) {
        long long created = [createdObj longLongValue];
        if (created > 0) {
            NSTimeInterval seconds = created > 1000000000000LL ? (NSTimeInterval)created / 1000.0 : (NSTimeInterval)created;
            NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
            if (now - seconds > 120.0 || seconds - now > 300.0) {
                return;
            }
        }
    }

    // 去重
    if (!gHandledMessageKeys) {
        gHandledMessageKeys = [NSMutableSet set];
    }
    id midObj = ZLAdvValue(latestMessage, @"localMid");
    if (!midObj) {
        midObj = ZLAdvValue(latestMessage, @"messageId");
    }
    if (!midObj) {
        midObj = ZLAdvValue(latestMessage, @"messageID");
    }
    NSString *midText = ZLAdvString(midObj);
    if (midText.length == 0) {
        midText = [NSString stringWithFormat:@"%@|%@", content, createdObj ?: @""];
    }
    NSString *convKey = ZLConversationIdentifier(conversation, latestMessage);
    NSString *dedupeKey = [NSString stringWithFormat:@"%@|%@", convKey, midText];
    if ([gHandledMessageKeys containsObject:dedupeKey]) {
        return;
    }
    [gHandledMessageKeys addObject:dedupeKey];
    if (gHandledMessageKeys.count > 300) {
        [gHandledMessageKeys removeAllObjects];
        [gHandledMessageKeys addObject:dedupeKey];
    }

    // 关键词过滤（空 = 所有消息都回）
    NSString *keywords = config.autoReplyKeywords ?: @"";
    if (keywords.length > 0) {
        BOOL matched = NO;
        NSArray<NSString *> *parts = [keywords componentsSeparatedByCharactersInSet:
                                      [NSCharacterSet characterSetWithCharactersInString:@",，"]];
        for (NSString *part in parts) {
            NSString *keyword = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (keyword.length > 0 && [content rangeOfString:keyword].location != NSNotFound) {
                matched = YES;
                break;
            }
        }
        if (!matched) {
            return;
        }
    }

    // 冷却（同一会话）
    if (!gLastReplyTimes) {
        gLastReplyTimes = [NSMutableDictionary dictionary];
    }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    double cooldown = config.autoReplyCooldown > 0 ? config.autoReplyCooldown : 10.0;
    NSTimeInterval last = [gLastReplyTimes[convKey] doubleValue];
    if (now - last < cooldown) {
        return;
    }
    gLastReplyTimes[convKey] = @(now);

    NSString *replyText = config.autoReplyText;
    if (replyText.length == 0) {
        replyText = @"收到，稍后回复你";
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            ZLAttemptSendReply(replyText, conversation, latestMessage);
        } @catch (__unused NSException *exception) {
        }
    });
}

#pragma mark - 自动收款（UI 按钮自动点击，实验性）

static NSTimeInterval gLastCollectScanAt = 0;
static NSInteger gCollectCount = 0;
static NSString *gLastCollectStatus = nil;

static UIButton *ZLFindCollectButton(UIView *root, NSInteger depth) {
    if (!root || depth > 10) {
        return nil;
    }
    if ([root isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)root;
        if (!button.hidden && button.alpha > 0.01 && button.userInteractionEnabled && button.window != nil) {
            NSString *title = [button titleForState:UIControlStateNormal];
            if (title.length == 0) {
                title = [button titleForState:UIControlStateSelected];
            }
            title = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSArray<NSString *> *whitelist = @[@"确认收款", @"立即收款", @"确认收钱", @"接收转账", @"确认接收"];
            if (title.length > 0 && [whitelist containsObject:title]) {
                return button;
            }
        }
    }
    NSArray<UIView *> *subviews = root.subviews;
    for (NSInteger i = (NSInteger)subviews.count - 1; i >= 0; i--) {
        UIButton *found = ZLFindCollectButton(subviews[(NSUInteger)i], depth + 1);
        if (found) {
            return found;
        }
    }
    return nil;
}

static void ZLCollectTick(void) {
    if (![ZLConfig shared].autoCollect) {
        return;
    }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - gLastCollectScanAt < 1.5) {
        return;
    }
    gLastCollectScanAt = now;

    UIButton *target = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        if (scene.activationState != UISceneActivationStateForegroundActive) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.01) {
                continue;
            }
            target = ZLFindCollectButton(window, 0);
            if (target) {
                break;
            }
        }
        if (target) {
            break;
        }
    }
    if (!target) {
        return;
    }
    __weak UIButton *weakTarget = target;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIButton *button = weakTarget;
        if (!button || button.window == nil) {
            return;
        }
        NSString *title = [button titleForState:UIControlStateNormal];
        [button sendActionsForControlEvents:UIControlEventTouchUpInside];
        gCollectCount++;
        gLastCollectStatus = [NSString stringWithFormat:@"%@ 已点「%@」", ZLAdvTimeString(), title ?: @"收款"];
    });
}

void ZLAdvancedTick(void) {
    @try {
        ZLInstallAdvancedHooks();
        ZLCollectTick();
    } @catch (__unused NSException *exception) {
    }
}

#pragma mark - Hook 安装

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
        if (!gHookedConvDS) {
            Class cls = objc_getClass("DTConversationListDataSource");
            if (cls) {
                SEL sel = NSSelectorFromString(@"controller:didChangeObject:atIndex:forChangeType:newIndex:");
                Method method = class_getInstanceMethod(cls, sel);
                if (method) {
                    IMP orig = method_setImplementation(method, (IMP)ZLHook_ConvDidChange);
                    gOrigConvDidChange = (void (*)(id, SEL, id, id, unsigned long long, long long, unsigned long long))(void *)orig;
                    gHookedConvDS = (orig != NULL);
                }
            }
        }
    } @catch (__unused NSException *exception) {
    }
}

NSString *ZLAdvancedStatusText(void) {
    return [NSString stringWithFormat:@"防撤回：DTBizMessage %@ · 数据源 %@ · YYLabel %@ · 会话监听 %@",
            gHookedBiz ? @"✓" : @"未找到",
            gHookedDS ? @"✓" : @"未找到",
            gHookedYY ? @"✓" : @"未找到",
            gHookedConvDS ? @"✓" : @"未找到"];
}

NSString *ZLRedPacketStatusText(void) {
    BOOL factoryOK = (objc_getClass("DTRedEnvelopServiceFactory") != nil);
    NSString *text = [NSString stringWithFormat:@"会话监听 %@ · 红包服务 %@ · 已触发 %ld 次",
                      gHookedConvDS ? @"✓" : @"未找到",
                      factoryOK ? @"✓" : @"未找到",
                      (long)gRedPacketCount];
    if (gLastRedPacketStatus.length > 0) {
        text = [text stringByAppendingFormat:@" · %@", gLastRedPacketStatus];
    }
    return text;
}

NSString *ZLAutoReplyStatusText(void) {
    id service = ZLFindSendService();
    NSString *text = [NSString stringWithFormat:@"消息监听 %@ · 发送接口 %@",
                      gHookedConvDS ? @"✓" : @"未找到",
                      service ? @"✓" : @"未找到"];
    if (gLastReplyStatus.length > 0) {
        text = [text stringByAppendingFormat:@" · %@", gLastReplyStatus];
    }
    return text;
}

NSString *ZLAutoCollectStatusText(void) {
    NSString *text = [NSString stringWithFormat:@"已触发 %ld 次", (long)gCollectCount];
    if (gLastCollectStatus.length > 0) {
        text = [text stringByAppendingFormat:@" · %@", gLastCollectStatus];
    }
    return text;
}

#pragma mark - 自动发消息（钉钉群机器人 Webhook，v1.3.0）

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
            gLastAutoStatus = [NSString stringWithFormat:@"%@ %@", ZLAdvTimeString(), status];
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
    [out appendFormat:@"%@\n", ZLRedPacketStatusText()];
    [out appendFormat:@"%@\n", ZLAutoReplyStatusText()];
    [out appendFormat:@"%@\n", ZLAutoCollectStatusText()];
    ZLConfig *config = [ZLConfig shared];
    [out appendFormat:@"antiRecall=%d autoRedPacket=%d autoReply=%d autoCollect=%d autoSend=%d\n\n",
     config.antiRecall, config.autoRedPacket, config.autoReplyEnabled, config.autoCollect, config.autoSendEnabled];
    [out appendString:@"=== 相关类/方法（供适配） ===\n"];

    int classCount = objc_getClassList(NULL, 0);
    if (classCount > 0) {
        Class *classes = (Class *)malloc(sizeof(Class) * (NSUInteger)classCount);
        if (classes) {
            classCount = objc_getClassList(classes, classCount);
            NSArray<NSString *> *classKeywords = @[@"message", @"msg", @"recall", @"revoke", @"conversation",
                                                   @"chat", @"transfer", @"pay", @"wallet", @"envelope",
                                                   @"redpacket", @"send"];
            NSArray<NSString *> *selectorKeywords = @[@"recall", @"revoke", @"withdraw", @"sendmessage", @"sendmsg",
                                                      @"sendtext", @"pickredenvelop", @"transfer", @"collect",
                                                      @"receive", @"reply", @"send:", @"sendwith"];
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
