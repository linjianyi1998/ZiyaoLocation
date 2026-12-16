# 知遥定位 · 钉钉 9.0.2 虚拟定位插件（iOS）

- **作者**：知遥（GitHub：`linjianyi1998`）
- **版本**：v1.4.0（build 20261216）
- **适配**：钉钉 9.0.2（Bundle ID：`com.laiwang.DingTalk`）
- **目标环境**：iPhone 14 Pro · iOS 16.4.1 · Dopamine 无根越狱（`/var/jb`，arm64 / arm64e）
- **产出**：`ZiyaoLocation.dylib` + `ZiyaoLocation.plist`（过滤注入钉钉）+ `.deb` 安装包

---

## 一、功能

1. **悬浮窗可视化操作**（不依赖「设置」App 的偏好面板）
   - 右侧悬浮球「遥」：可拖动，点按展开面板
   - 面板顶部「知遥定位 v1.4.0」，可拖动标题栏移动
   - 四个页签：**定位** / **增强** / **更新日志** / **关于**
2. **定位页**
   - 状态卡片：已开启/未开启、当前伪装坐标、精度
   - 纬度 / 经度 / 精度（米）输入框（数字键盘 + 顶部「完成」按钮）
   - 「应用并开启」/「更新坐标」与「停止还原」
   - 常用地点列表（内置 6 个）：**点按即应用并开启**，**长按删除**，支持「＋ 将当前坐标保存为预设」（最多 10 条）
   - **地图选点**：点「地图选点 · 拖动地图选择位置」打开地图浮层 → 拖动地图让中心准星对准目标 → 底部实时显示中心坐标 → 「使用此位置」保存并开启（也有「回到当前」「取消」；首次点开才创建 `MKMapView`，不影响启动）
3. **增强页（v1.3.0 起，v1.4.0 扩展）**
   - **消息防撤回**开关：对方撤回时保留原消息气泡（参考开源 `DingDingPod`：`DTBizMessage.recallStatus` 强制 0 + `DTMessageControllerDataSource -setMessages:` 还原历史撤回 + `YYLabel` 提示文案改写）；开关下方实时显示三个 Hook 是否安装成功，类名变化时显示「未找到」
   - **自动抢红包（v1.4.0）**：开启后 Hook 会话列表更新，识别 `attachmentsJson` 中 contentType 901/902/905 的红包并调 `DTRedEnvelopServiceFactory defaultServiceIMP pickRedEnvelopCluster:clusterId:successBlock:failureBlock:` 自动领取；可选「包含自己发出的红包」；状态行显示会话监听/红包服务是否找到与触发次数
   - **自动收款（v1.4.0，实验性）**：开启后每约 1.5s 扫描钉钉窗口，出现标题为「确认收款 / 立即收款 / 确认收钱 / 接收转账 / 确认接收」的按钮时延迟 0.45s 自动点击；状态行显示触发次数
   - **收到消息自动回复（v1.4.0，实验性）**：监听会话更新里的新文本消息（非自己、非红包/撤回提示、2 分钟内），按「触发关键词（逗号分隔，留空=全部）」匹配、同会话冷却（默认 10s）、消息去重后，自动构造回复消息调用 `sendMessage:toConversation:successBlock:failureBlock:`（探测 `DTMessageService` / `DTMessageServiceV2` / `WKMessageService`）；状态行显示「消息监听 / 发送接口」是否找到与最近一次回复结果
   - **自动发消息（钉钉群机器人 Webhook）**：填 Webhook 地址、发送内容、间隔（≥10 秒，默认 60）→「保存并开启」；钉钉前台运行时定时 POST 文本消息到指定群；「停止发送」立即停；显示运行状态与上次结果
   - **运行诊断**：「导出诊断到 Documents/zll_diag.txt」，列出钉钉消息相关类名/方法，防撤回未命中时发给作者做版本适配
4. **更新日志页**：按版本列出改动
5. **关于页**：头像「遥」、作者「知遥」、版本 / 适配 / 注入方式 / GitHub
6. 配置持久化：写入钉钉容器内 `NSUserDefaults`（suite：`com.zhiyao.zllocation`），重启钉钉后保持上次状态与预设

## 二、注入与 Hook 原理

| 层 | 目标 | 做法 |
|---|---|---|
| 1 | `-[CLLocationManager location]` | 开启时直接返回伪造 `CLLocation` |
| 2 | `-[CLLocationManager startUpdatingLocation]` | 调用原实现后注册管理器，1s 定时向 `delegate` 推送 `locationManager:didUpdateLocations:` |
| 3 | `-[CLLocationManager stopUpdatingLocation]` | 停止定时推送并移除记录 |
| 4 | `-[CLLocationManager requestLocation]` | 0.15s 后补推一次伪造位置 |
| 5 | `start/stopMonitoringSignificantLocationChanges` | 同上（显著位置变化通道） |
| 6 | `-[CLLocation coordinate / altitude / horizontalAccuracy / verticalAccuracy / speed / course / timestamp]` | **深度伪装**：应用直接读 `CLLocation` 属性也只看到伪造值 |
| 7 | `AMapLocationManager startUpdatingLocation / stopUpdatingLocation / location` | **高德定位兼容**：1s 定时向 `amapLocationManager:didUpdateLocation:(reGeocode:)` 推送伪造位置，压过高德网络定位结果 |
| 8 | `LAActionResponse -_callbackWithResult:keep:errorCode:errorMessage:` | **钉钉 JSAPI 定位回调**（参考开源钉钉打卡插件）：考勤 H5 走 `device.geolocation` 的 `get/start`，把回调字典里的 `latitude` / `longitude` / `accuracy` 改写为伪造值 |
| 9 | `DTBizMessage -setRecallStatus:` / `DTMessageControllerDataSource -setMessages:` / `YYLabel -setAttributedText:` | **消息防撤回**（v1.3.0，参考 `WJustin/DingDingPod`）：`antiRecall` 开启时，非自己发送的消息 `recallStatus` 强制 0；数据源加载时把已撤回历史消息 `recallStatus` 清 0 保留原气泡；撤回提示文案改写为「试图撤回一条消息（已拦截）」。类不存在时静默跳过，增强页显示「未找到」 |
| 11 | `DTConversationListDataSource -controller:didChangeObject:atIndex:forChangeType:newIndex:` | **自动抢红包 / 自动回复监听**（v1.4.0，参考 `yohunl/DingTalkNoJailTweak`）：会话对象 `latestMessage` → 红包解析 `attachmentsJson`（901/902/905）调红包服务；文本消息进入自动回复判断 |
| 12 | `DTRedEnvelopServiceFactory defaultServiceIMP` → `pickRedEnvelopCluster:clusterId:successBlock:failureBlock:` / `DTMessageService sendMessage:toConversation:successBlock:failureBlock:` | **钉钉内部服务动态调用**（v1.4.0）：红包领取；自动回复发送（类不存在时状态显示「未找到」，不崩溃） |
| 10 | 钉钉群机器人 Webhook（`https://oapi.dingtalk.com/robot/send?access_token=…`） | **自动发消息**（v1.3.0）：1s 定时器，`autoSendEnabled` 且钉钉前台活跃时按 `autoSendInterval`（≥10s）POST `{"msgtype":"text","text":{"content":…}}`；状态栏显示上次成功/失败 |

全部用 `objc/runtime.h` 的 `class_getInstanceMethod` + `method_setImplementation` 实现，**不需要 Substrate / Logos**，也无需链接任何私有框架。

> 悬浮界面不新建 UIWindow，直接作为穿透子视图挂到钉钉自己的 keyWindow 上，空白区域 `hitTest` 返回 `nil` 穿透给钉钉；1s 定时器维持它在最上层（弹窗/模态展示期间不抢层级），输入框直接用钉钉窗口的键盘，不抢 keyWindow、不改状态栏。

## 三、目录结构

```
ZiyaoLocation/
├── .github/workflows/build.yml   # GitHub Actions：云端编译 + Artifact + Tag 发 Release
├── scripts/build.sh              # 编译脚本（macOS/Xcode，CI 与本地通用）
├── scripts/make_deb.py           # 零依赖 .deb（ar + tar.gz）打包脚本
├── src/
│   ├── ZLCommon.h                # 版本/作者/宏
│   ├── ZLConfig.h / ZLConfig.m   # 配置、预设地点、更新日志数据
│   ├── ZLLocation.h / ZLLocation.m # 定位 Hook 核心
│   ├── ZLAdvanced.h / ZLAdvanced.m # 防撤回 / 自动发消息 / 运行诊断（v1.3.0）
│   ├── ZLOverlay.h / ZLOverlay.m # 悬浮球 + 面板 UI
│   └── ZiyaoLocation.m           # 入口（constructor）
├── ZiyaoLocation.plist           # 注入过滤器（只注入钉钉）
├── Makefile / control            # Theos 本地构建（可选）
└── README.md
```

## 四、云端编译（GitHub Actions，账号 linjianyi1998）

1. 在 GitHub 新建仓库 `ZiyaoLocation`（Public / Private 均可，`github.com/new`）。
2. 在项目目录执行（Git 已登录的话直接推送即可；`D:\代码工坊\ZiyaoLocation`）：

```bash
cd D:/代码工坊/ZiyaoLocation
git init
git branch -M main
git add .
git commit -m "feat: 知遥定位 v1.4.0（钉钉 9.0.2）"
git remote add origin https://github.com/linjianyi1998/ZiyaoLocation.git
git push -u origin main
```

3. push 后 Actions 自动运行 `Build ZiyaoLocation`（`macos-15-intel` + Xcode `xcrun iphoneos clang`，`codesign` ad-hoc 伪签，Python 直接生成 `.deb`，**不依赖 brew / Theos / dpkg**），约 1~2 分钟。
4. 下载产物：仓库 **Actions → 最新一次运行 → Artifacts → `ZiyaoLocation-v1.4.0-buildN`**，包含：
   - `ZiyaoLocation.dylib`（arm64 单架构，已伪签，TrollFools 注入用这个）
   - `ZiyaoLocation-hookonly.dylib`（排障版：只装 Hook、不建悬浮窗，用于判断闪退是否来自悬浮窗）
   - `ZiyaoLocation-diag1-config.dylib` / `ZiyaoLocation-diag2-emptyview.dylib` / `ZiyaoLocation-diag3-uiheld.dylib`（v1.1.2 分段排障版，见「八、排障」）
   - `ZiyaoLocation_1.4.0_iphoneos-arm64.deb`
   - `ZiyaoLocation_1.4.0.zip`（dylib + plist）
5. 想要一键发布 Release：

```bash
git tag v1.4.0 && git push origin v1.4.0
```

工作流检测到 `v*` tag 会用 `softprops/action-gh-release` 把 `.deb` / `.zip` 挂到 Release。

> 不想用命令行推仓库也可以：网页端 New repository 后，把整个 `ZiyaoLocation` 文件夹拖进上传页（含 `.github` 目录）同样会触发 Actions。

## 五、安装到手机（Dopamine 无根越狱）

先把 Artifact 解压，把 `.deb`（或 `.zip`）传到手机。三种方式任选：

**方式 A：Filza 直接装 deb（推荐）**
1. 用 Filza 打开 `ZiyaoLocation_1.4.0_iphoneos-arm64.deb` → 点右上角「安装」。
2. 回到桌面触发注销（Dopamine 里 Respring，或终端 `killall -9 SpringBoard`）。

**方式 B：NewTerm / SSH 用 dpkg 装**

```bash
dpkg -i /var/mobile/Documents/ZiyaoLocation_1.4.0_iphoneos-arm64.deb
killall -9 SpringBoard
```

**方式 C：手动放文件（zip）**

```bash
mkdir -p /var/jb/Library/TweakInject
cp ZiyaoLocation.dylib ZiyaoLocation.plist /var/jb/Library/TweakInject/
chown 0:0 /var/jb/Library/TweakInject/ZiyaoLocation.*
chmod 755 /var/jb/Library/TweakInject/ZiyaoLocation.dylib
chmod 644 /var/jb/Library/TweakInject/ZiyaoLocation.plist
ldid -S /var/jb/Library/TweakInject/ZiyaoLocation.dylib   # 若已伪签可省略
killall -9 SpringBoard
```

安装完成后**上滑划掉钉钉后台重新打开**（如果之前开着），右侧会出现绿色/深色悬浮球「遥」。

## 六、使用步骤

1. 首次使用先给钉钉定位权限（不过即使不给，插件也会向钉钉的定位代理推送伪造坐标，属于额外收益）。
2. 打开钉钉 → 点右侧悬浮球「遥」展开面板。
3. 定位页：
   - 直接点某个常用地点（如「上海·外滩」）→ 立即应用并开启（悬浮球变绿，状态卡片显示「已开启 · 正在伪装位置」）；
   - 或手动输入纬度 / 经度 / 精度 → 点「应用并开启」；
   - 想保存新地点：填好坐标 → 点「＋ 将当前坐标保存为预设」→ 起名字保存；
   - 删除预设：在预设行上长按 → 删除。
4. 面板太挡操作时点右上角「—」收成悬浮球（可拖动到任意位置），收起后钉钉界面恢复正常点击。
5. 恢复真实定位：展开面板 → 点「停止还原」（会立刻把最近一次真实定位回推给钉钉）。
6. 看改动去「更新日志」页；看作者信息去「关于」页。

## 七、常见问题

| 现象 | 排查 |
|---|---|
| TrollFools 注入后钉钉启动闪退 | ① TrollFools 里先把 `ZiyaoLocation.dylib` 移除并确认钉钉能正常打开（若仍闪退，是注入/重签把钉钉改坏，删除钉钉后用 TrollStore 重装再注入）；② 换 v1.1.2 及以后版本（构造器已不碰 UI / 偏好设置，悬浮窗等应用进入前台激活后才创建，带重试与异常保护）；③ 仍闪退就取崩溃日志：设置 → 隐私与安全性 → 分析与改进 → 分析数据 → 找 `DingTalk-*.ips` 最新一条，看 `exception` / `termination` 与线程 0 前几帧 |
| 打开钉钉没有悬浮球 | 确认 `/var/jb/Library/TweakInject/` 下同时存在 `ZiyaoLocation.dylib` 与 `ZiyaoLocation.plist`；确认 ElleKit / tweak 注入开启；部分环境扫描的是 `/var/jb/usr/lib/TweakInject/`，可把两个文件复制一份过去再注销 |
| 气泡出现但点开钉钉仍显示真实位置 | 先确认钉钉 Bundle ID 是 `com.laiwang.DingTalk`（Filza 进 `DingTalk.app/Info.plist` 看 `CFBundleIdentifier`）；再确认已点「应用并开启」且状态为绿色；打卡页面刷新一次（退出页面重进） |
| 定位又跳回真实地点 | 钉钉走的高德网络定位（WiFi/基站）可能在两次推送间隙刷新，插件每秒覆盖一次；若仍抖动，可开启「深度伪装」（默认开），或在弱网/飞行模式下再试 |
| 插件不加载 / 钉钉闪退 | 钉钉可能检测越狱，用 Dopamine 的隐藏越狱（Hide Jailbreak）或 Choicy 等工具屏蔽检测后重试；确认 dylib 已 `ldid -S` 伪签 |
| 面板展开时钉钉点不动 | v1.1.0 起不会（v1.1.2 修复递归后可正常使用）：浮层挂在钉钉同一窗口内，只有面板矩形区域接管触摸，其它区域照常操作钉钉 |
| 点「应用并开启」弹「坐标无效」 | 纬度范围 -90~90，经度 -180~180，必须是纯数字（小数点用 `.`） |

## 八、排障记录：注入后钉钉启动闪退

**✅ 根因已定位并修复（2026-12-16，崩溃日志确认）**：
- 真机崩溃日志 `DingTalk-2026-12-16-164254.ips`：`EXC_BAD_ACCESS (SIGSEGV) / KERN_PROTECTION_FAILURE`，崩溃地址落在 thread 0 的 Stack Guard 栈保护区；调用栈为 `-[ZLPassView setCollapsed:]` 无限重复（offset 55264 → 55320 → 55320 …）→ **栈溢出**。
- 原因：自定义 setter `- (void)setCollapsed:` 里误写 `self.collapsed = collapsed;`，再次调用自身，且 `_collapsed` ivar 从未更新，判断条件永远不成立 → 无限递归。**v1.0.0–v1.1.1 所有带悬浮界面的版本都有此 bug**；与独立 UIWindow、钉钉检测、TrollFools 注入都无关（hookonly 不执行 overlay 代码所以正常）。
- v1.1.2 修复：`@synthesize collapsed = _collapsed;`，setter 内直接改 `_collapsed`，初始化也直接 `_collapsed = YES`。悬浮层保持无窗口方案。
- v1.1.1 的 3 个分段排障 dylib（diag1-config / diag2-emptyview / diag3-uiheld）保留，后续排查可继续用。

后续如再遇问题，排查顺序：

1. **先确认是不是注入本身的问题**：TrollFools → 钉钉 → 移除 `ZiyaoLocation.dylib` → 划掉钉钉后台重开。
   - 移除后仍闪退：TrollFools 重签把钉钉改坏了，删掉钉钉后用 TrollStore 重装再注入。
   - 移除后正常：继续第 2 步。
2. **区分是悬浮窗还是 Hook**：TrollFools 注入 `ZiyaoLocation-hookonly.dylib`（只装 Hook、不建悬浮窗）。
   - hookonly 也闪退 → 不是悬浮窗 UI 的问题，优先考虑钉钉对「多加载的 dylib / 主程序被改写」的检测（TrollFools 注入的 dylib 会出现在 `_dyld_image_count` 镜像枚举里，主程序页哈希也与官方不同），或把崩溃日志发我定位。
   - hookonly 能正常进钉钉 → 问题在悬浮窗，换回完整版 `ZiyaoLocation.dylib` 并抓日志。
3. **取崩溃日志**：设置 → 隐私与安全性 → 分析与改进 → 分析数据 → 搜 `DingTalk`，找最新一条 `DingTalk-*.ips`，重点看：`exception`（类型）、`termination`（reason）、`faultingThread` 以及该线程前 20 帧里是否出现 `ZiyaoLocation`。

参考的开源实现（自动抢红包/自动回复 v1.4.0 新增对照）：

- `yohunl/DingTalkNoJailTweak`（iOS 钉钉自动抢红包，Aspects）：Hook `DTConversationListDataSource -controller:didChangeObject:atIndex:forChangeType:newIndex:`；`WKBizMessage.attachmentsJson` 解析 `contentType`(901/902/905) + `attachments[0].extension.{clusterid,sid,congrats,sname}` + `isMine`；调 `[DTRedEnvelopServiceFactory defaultServiceIMP] pickRedEnvelopCluster:sid clusterId:clusterId successBlock:nil failureBlock:nil]`
- `zhuyongqing/DingTalkHook`（钉钉 class-dump 头文件集）：`DTSendMessageService`、`DTMessageService`（`sendMessage:toConversation:successBlock:failureBlock:`）、`WKMessageService`、`DTRedEnvelopServiceFactory`/`DTRedEnvelopServiceIMP` 等旧版接口签名（仅作运行时探测候选）
- Android `DingTalkPlus`/`Xposed-Rimet`：防撤回/自动回复/自动抢红包的功能设计与触发条件参考（类名为混淆 smali，不直接用于 iOS）

参考的开源实现（防撤回 v1.3.0 新增对照）：

- `WJustin/DingDingPod`（iOS 钉钉防撤回/抢红包，2018，MonkeyDev/CaptainHook）：`DTBizMessage.recallStatus`/`isMine`/`content`，`DTMessageControllerDataSource -setMessages:`（克隆原消息 + recallStatus 标记），`DTMessageBaseViewController -receivedMessageNoticeUpdateNotification:`，`YYLabel -setAttributedText:` 改「撤回了一条消息」文案；`DTRedEnvelopServiceIMP -pickRedEnvelopCluster:clusterId:successBlock:failureBlock:` 抢红包
- `DingTalkPlus` / `Xposed-Rimet`（Android Xposed，可参考功能设计）：防撤回由协议层/数据库保留原文；自动回复按关键词/全部消息触发、带冷却与范围；自动已读、红点清理、定位模拟等
- Android 版类名为混淆后的 smali 名（`MessageDs.recall` 等），不可直接用于 iOS，只作机制对照

参考的开源实现（定位/JSAPI，v1.0.2 起）：

- `zjjno/DingTalkHook`：Hook `LAActionResponse -_callbackWithResult:keep:errorCode:errorMessage:`，`pluginName == device.geolocation` 时改写回调字典的 `latitude/longitude/address...`
- `xhzth7091/DingTalkOnlyGPS`：Hook `AMapLocationManager` 的 `locationManager:didUpdateLocations:` 替换为伪造 `CLLocation`
- `hackxhj/DingTalkDaKa-Tweak.xm`：早期版本改 `DTMapViewSignInController -nearByPOIs` 里的 `AMapPOI` 坐标
- 逆向分析文章（掘金/语雀）：实测钉钉考勤 H5 的定位请求链路 `LAPluginInstanceCollector -handleJavaScriptRequest:callback:` → `LAPLocationInfo` → `AMapLocationManager`，以及每版类名会变、需重新抓包/断点确认

## 九、说明

- 本插件仅供个人学习、技术研究与自己设备的调试使用，请勿用于违反钉钉服务条款或法律法规的场景。
- 插件不联网、不上传任何数据，所有坐标只保存在钉钉本机容器内。
