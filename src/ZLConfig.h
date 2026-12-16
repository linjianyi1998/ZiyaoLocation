//
//  ZLConfig.h
//  知遥定位 · 配置存储（坐标 / 开关 / 预设地点 / 更新日志）
//

#import "ZLCommon.h"

@interface ZLPreset : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) double latitude;
@property (nonatomic, assign) double longitude;
+ (instancetype)presetWithName:(NSString *)name latitude:(double)latitude longitude:(double)longitude;
- (NSDictionary *)dictionary;
+ (instancetype)presetWithDictionary:(NSDictionary *)dictionary;
@end

@interface ZLConfig : NSObject

@property (nonatomic, assign) BOOL enabled;       // 是否开启伪装
@property (nonatomic, assign) BOOL deepMode;      // 深度伪装：同时 Hook CLLocation 坐标读取
@property (nonatomic, assign) double latitude;    // 伪装纬度
@property (nonatomic, assign) double longitude;   // 伪装经度
@property (nonatomic, assign) double accuracy;    // 水平/垂直精度（米）

// ---- 增强功能（v1.3.0）----
@property (nonatomic, assign) BOOL antiRecall;           // 消息防撤回
@property (nonatomic, assign) BOOL autoSendEnabled;      // 自动发消息（钉钉群机器人 Webhook）
@property (nonatomic, copy) NSString *autoSendWebhook;   // 群机器人 Webhook 地址
@property (nonatomic, copy) NSString *autoSendContent;   // 发送内容
@property (nonatomic, assign) double autoSendInterval;   // 发送间隔（秒，>=10）

// ---- 自动化功能（v1.4.0）----
@property (nonatomic, assign) BOOL autoRedPacket;          // 自动抢红包
@property (nonatomic, assign) BOOL autoRedPacketOwner;     // 抢自己发的红包
@property (nonatomic, assign) BOOL autoCollect;            // 自动收款（自动点「确认收款」）
@property (nonatomic, assign) BOOL autoReplyEnabled;       // 收到消息自动回复
@property (nonatomic, copy) NSString *autoReplyKeywords;   // 关键词（逗号分隔，空=全部消息）
@property (nonatomic, copy) NSString *autoReplyText;       // 回复内容
@property (nonatomic, assign) double autoReplyCooldown;    // 同一会话冷却秒数（默认 10）

@property (nonatomic, strong, readonly) NSArray<ZLPreset *> *presets; // 常用地点

+ (instancetype)shared;
- (void)save;
- (void)addPresetWithName:(NSString *)name latitude:(double)latitude longitude:(double)longitude;
- (void)removePresetAtIndex:(NSUInteger)index;
- (NSArray<NSDictionary *> *)changelog;

@end
