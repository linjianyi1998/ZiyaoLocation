//
//  ZLLocation.h
//  定位伪装核心：Hook 安装 / 伪造位置生成 / 开关控制
//

#import "ZLCommon.h"

/// 根据当前配置生成伪造的 CLLocation 对象
CLLocation *ZLMakeFakeLocation(void);

/// 安装定位相关 Hook（CLLocationManager / CLLocation / AMapLocationManager）
void ZLInstallHooks(void);

/// 开启伪装：向所有已记录的管理器立即推送一次伪造位置
void ZLSpoofDidEnable(void);

/// 停止伪装：把最近一次真实位置推回给代理，让应用恢复正常定位
void ZLSpoofDidDisable(void);
