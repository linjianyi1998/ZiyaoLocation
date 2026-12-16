//
//  ZLAdvanced.h
//  知遥定位 · 增强功能（消息防撤回 / 自动发消息 / 运行诊断）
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

/// 启动/保持自动发消息定时器（幂等，需主线程调用）
void ZLSyncAutoSendTimer(void);

/// 重置下次发送时间（启用/保存配置后调用，让首次发送立即触发）
void ZLAutoSendResetSchedule(void);

/// 上次自动发送结果（无则为空串）
NSString *ZLAutoSendLastStatus(void);

/// 导出运行诊断到 App Documents/zll_diag.txt，返回文件路径
NSString *ZLExportRuntimeDiagnostics(void);

/// 每秒 tick（由悬浮层定时器调用）：负责自动收款按钮扫描等
void ZLAdvancedTick(void);

/// 各自动功能状态描述（供增强页显示）
NSString *ZLRedPacketStatusText(void);
NSString *ZLAutoReplyStatusText(void);
NSString *ZLAutoCollectStatusText(void);
