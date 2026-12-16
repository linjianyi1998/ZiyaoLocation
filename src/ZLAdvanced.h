//
//  ZLAdvanced.h
//  知遥定位 · 增强功能（消息防撤回 / 自动抢红包 / 自动收款 / 自动回复 / 运行诊断）
//
//  防撤回思路参考开源 iOS 钉钉插件 WJustin/DingDingPod：
//    - DTBizMessage.recallStatus（>0 表示被撤回）与 isMine
//    - DTMessageControllerDataSource -setMessages:
//  类名/属性若在 9.0.2 变化，Hook 会静默跳过，并在界面状态里显示「未找到」。
//

#import "ZLCommon.h"

/// 安装/重试安装防撤回相关 Hook（幂等，可随时调用）
void ZLInstallAdvancedHooks(void);

/// 防撤回 Hook 安装状态（用于界面显示）
NSString *ZLAdvancedStatusText(void);

/// 导出运行诊断到 App Documents/zll_diag.txt，返回文件路径
NSString *ZLExportRuntimeDiagnostics(void);

/// 每秒 tick（由悬浮层定时器调用）：负责自动收款按钮扫描等
void ZLAdvancedTick(void);

/// 各自动功能状态描述（供增强页显示）
NSString *ZLRedPacketStatusText(void);
NSString *ZLAutoReplyStatusText(void);
NSString *ZLAutoCollectStatusText(void);
