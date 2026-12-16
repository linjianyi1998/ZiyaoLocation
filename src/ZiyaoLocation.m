//
//  ZiyaoLocation.m
//  知遥定位 · 插件入口（dylib 加载时由 dyld 调用 constructor）
//

#import "ZLCommon.h"
#import "ZLConfig.h"
#import "ZLLocation.h"
#import "ZLOverlay.h"

__attribute__((constructor))
static void ZiyaoLocationInit(void) {
    @autoreleasepool {
        // 提前加载配置，保证 Hook 生效时即可读取开关状态
        (void)[ZLConfig shared];
        // 安装定位 Hook（CLLocationManager / CLLocation / AMapLocationManager）
        ZLInstallHooks();
        // 悬浮窗依赖 UIApplication / UIScene，推迟到主线程安装
        dispatch_async(dispatch_get_main_queue(), ^{
            [[ZLOverlayController shared] install];
        });
    }
}
