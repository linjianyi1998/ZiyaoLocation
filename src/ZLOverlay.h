//
//  ZLOverlay.h
//  悬浮窗（可视化 UI）管理器
//

#import <Foundation/Foundation.h>

@interface ZLOverlayController : NSObject
+ (instancetype)shared;
/// 注册通知并在合适的时机创建悬浮窗（幂等）
- (void)install;
@end
