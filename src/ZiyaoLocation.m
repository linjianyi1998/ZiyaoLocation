//
//  ZiyaoLocation.m
//  知遥定位 · 插件入口（dylib 加载时由 dyld 调用 constructor）
//
//  v1.0.1 加固：
//    - 构造器只做 Hook 安装，不触碰 UI / NSUserDefaults，降低启动期风险
//    - 全部包 @try/@catch，异常绝不外抛到宿主
//    - 悬浮窗延后到主线程 + 应用激活后再创建（详见 ZLOverlay.m）
//

#import "ZLCommon.h"
#import "ZLConfig.h"
#import "ZLLocation.h"
#import "ZLOverlay.h"

__attribute__((constructor))
static void ZiyaoLocationInit(void) {
    @autoreleasepool {
        @try {
            ZLInstallHooks();
        } @catch (__unused NSException *exception) {
            // 忽略：Hook 安装失败也不能影响钉钉启动
        }
#if defined(ZL_DIAG_MODE)
        dispatch_async(dispatch_get_main_queue(), ^{
            @try {
                ZLRunDiagnostic((NSInteger)(ZL_DIAG_MODE));
            } @catch (__unused NSException *exception) {
            }
        });
#elif !defined(ZL_DISABLE_OVERLAY)
        dispatch_async(dispatch_get_main_queue(), ^{
            @try {
                [[ZLOverlayController shared] install];
            } @catch (__unused NSException *exception) {
            }
        });
#endif
    }
}
