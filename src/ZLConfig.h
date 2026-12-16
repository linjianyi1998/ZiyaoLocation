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
@property (nonatomic, strong, readonly) NSArray<ZLPreset *> *presets; // 常用地点

+ (instancetype)shared;
- (void)save;
- (void)addPresetWithName:(NSString *)name latitude:(double)latitude longitude:(double)longitude;
- (void)removePresetAtIndex:(NSUInteger)index;
- (NSArray<NSDictionary *> *)changelog;

@end
