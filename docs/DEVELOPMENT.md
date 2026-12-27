# 云鑫账单管家开发文档

## 1. 当前技术基线

| 项目 | 当前值 |
| --- | --- |
| macOS 开发工具 | Xcode 27.3 |
| 工程生成器 | XcodeGen 2.45.4（固定版本，本地与 CI 必须一致） |
| Swift | Swift 6 模式；当前工具链 6.3.3 |
| 最低系统 | iOS 17.0 |
| UI / 数据 | SwiftUI / SwiftData |
| 系统能力 | UserNotifications / LocalAuthentication / WidgetKit / App Groups |
| Bundle ID | `com.yunxin.creditcardmanager` |
| 版本 | `1.0.14 (23)` |
| 设备方向 | iPhone 竖屏 |

除 Apple 系统框架外，项目没有第三方运行时或测试依赖。`project.yml` 是工程配置的事实来源，显式固定 Xcode 版本、工程格式和中文产品名，避免不同 XcodeGen 默认值产生无关工程差异；生成的 `CreditCardManager.xcodeproj` 一并纳入 Git，方便直接打开。

## 2. 首次准备

1. 安装并启动 Xcode 27.3，确认已安装可用的 iOS Simulator Runtime。
2. 安装 XcodeGen **2.45.4**（固定版本，本地与 CI 必须一致；`Scripts/ci.sh` 会硬性断言此版本）。`brew install xcodegen` 装的是最新版，不保证匹配——装完务必核对版本，不符则改装 2.45.4：

   ```bash
   xcodegen --version   # 必须输出 2.45.4
   ```

   GitHub Actions 不用 brew：直接下载官方 Release ZIP（`yonaskolb/XcodeGen` 2.45.4）并校验固定 SHA-256（见 `.github/workflows/ci.yml`），确保托管 runner 与本地同一版本。

3. 在项目根目录生成工程：

   ```bash
   xcodegen generate --spec project.yml
   ```

如果本机没有模拟器运行时，可在 Xcode 的 Settings > Components 安装，也可执行：

```bash
xcodebuild -downloadPlatform iOS
```

## 3. 构建与运行

验证模拟器通用构建：

```bash
xcodebuild build \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -destination "generic/platform=iOS Simulator"
```

列出可用模拟器：

```bash
xcrun simctl list devices available
```

选择列表中的设备名运行，例如：

```bash
xcodebuild build \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -destination "platform=iOS Simulator,name=iPhone 17 Pro Max,OS=26.5"
```

### 统一 CI 脚本

本地与 CI 用同一入口 `Scripts/ci.sh`，依次执行：把当前工作树中已跟踪及未忽略的未跟踪文件复制到临时目录（排除 `.git`、生成的 `.xcodeproj` 和 `.gitignore` 已排除的 DerivedData 等产物），全新 `xcodegen generate` 后对整个 `.xcodeproj` 目录递归比对（Products 组按 locale 规范化，其余字节严格，含文件增删）、Release 无签名构建、Debug 模拟器构建、全部单元测试、全部 UI 测试、`PrivacyInfo.xcprivacy` 语义校验、App Icon 检查、`git diff --check`。

```bash
bash Scripts/ci.sh                # 完整流水线（默认跑全部 UI 测试，需完整 Xcode）
bash Scripts/ci.sh --smoke        # 快速流水线（仅跑代表性 UI 测试，其余步骤不变）
bash Scripts/ci.sh --static-only  # 只跑不依赖 xcodebuild 的静态检查
bash Scripts/ci.sh --self-test    # 只跑脚本级自测（pbxproj 规范化与目录比对组件）
bash Scripts/ci.sh --no-ui        # 除 UI 测试外的全部步骤
bash Scripts/ci.sh --ui-only 1/2  # 只跑第 1 组界面测试，共 2 组
```

模拟器选择：设 `SIM_UDID` 可显式指定某台模拟器；未设置时自动选中最新可用 iOS Runtime 上的 iPhone。用 `XCODEGEN` 指定 xcodegen 可执行文件、`DIFF_BASE` 指定 `git diff --check` 的基线 commit。脚本默认要求 Xcode 27.3，可用 `EXPECT_XCODE` 改为其他版本。GitHub Actions（`.github/workflows/ci.yml`）在推送 `main` 和提交 PR 时自动运行，固定使用 GitHub 托管 `macos-26`、`/Applications/Xcode_26.6.app` 和镜像内最新可用的 iPhone 模拟器，分为一个构建和单元测试任务及两个界面测试任务，分别运行 `--no-ui`、`--ui-only 1/2` 和 `--ui-only 2/2`，不依赖自托管 runner 或仓库变量。它不覆盖 iOS 27 和真机，发版前仍须在本机 iOS 27 模拟器跑全量单元 + UI 测试，并在 YunXin 真机跑全量单元测试；`--smoke`、`--static-only` 只用于本地快速反馈，不能代替完整结果。

日常调试推荐在 Xcode 中选择 `CreditCardManager` scheme 后运行。首次启动会请求通知权限；Face ID 仅在用户选择开启时触发身份验证。模拟器可测试界面和数据流程，Face ID、锁屏通知和后台交付应在真机复核。

## 4. 自动化测试

先查看可用模拟器并替换下列 `name` / `OS`，然后执行。

全量单元测试和 UI 测试：

```bash
rm -rf /tmp/CreditCardManagerDerivedData
xcodebuild test \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -destination "platform=iOS Simulator,name=iPhone 17 Pro Max,OS=26.5" \
  -derivedDataPath /tmp/CreditCardManagerDerivedData
```

仅运行单元测试：

```bash
xcodebuild test \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -destination "platform=iOS Simulator,name=iPhone 17 Pro Max,OS=26.5" \
  -only-testing:CreditCardManagerTests
```

仅运行 UI 测试：

```bash
xcodebuild test \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -destination "platform=iOS Simulator,name=iPhone 17 Pro Max,OS=26.5" \
  -only-testing:CreditCardManagerUITests
```

UI 测试使用内存数据库和本地测试替身，不弹出系统权限框，不会改动真实用户数据或通知。测试启动参数只在 `DEBUG` 编译中生效。

`DeviceSystemIntegrationUITests` 是单独的真机 opt-in 检查：只有向测试 runner 显式传入 `CCM_REAL_DEVICE_QA=1` 才会正常启动 App（不带 `-ui-testing`），验收系统文件导出；普通回归和模拟器均跳过。它不清库、不导入数据、不改系统权限，仅允许在“我的 iPhone”保存唯一名称的 JSON。通知送达用当天到期的真实账单在真机核对。执行时须独占已解锁的目标真机，不能和其它 App 的测试同时争用前台。

## 5. Release 校验

无需签名的 Release 编译检查：

```bash
rm -rf /tmp/CreditCardManagerRelease
xcodebuild build \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath /tmp/CreditCardManagerRelease \
  CODE_SIGNING_ALLOWED=NO
```

资源和隐私清单静态检查：

```bash
plutil -lint CreditCardManager/Resources/PrivacyInfo.xcprivacy
jq empty CreditCardManager/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json
sips -g pixelWidth -g pixelHeight -g format -g hasAlpha -g space \
  CreditCardManager/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
```

图标必须是 `1024×1024` 的 8-bit RGB PNG；`hasAlpha` 应为 `no`。

## 6. 真机签名与运行

项目当前使用 Automatic Signing，开发团队为 `GQ88TJ8DVY`。真机运行前：

1. 用数据线或已配对的无线连接接入 iPhone，并在手机上信任此 Mac、开启开发者模式。
2. 执行 `xcrun devicectl list devices`，确认目标设备状态为 `connected`。
3. 在 Xcode 的 Signing & Capabilities 中确认开发团队和 Bundle ID 可用。
4. 选择真机运行，或用设备标识构建：

   ```bash
   xcodebuild build \
     -project CreditCardManager.xcodeproj \
     -scheme CreditCardManager \
     -destination "id=<DEVICE_IDENTIFIER>" \
     -allowProvisioningUpdates
   ```

不要把个人证书、Provisioning Profile 或 Apple 账号凭据提交到仓库。App Store 归档应由有分发权限的账号在 Xcode 中执行 Product > Archive，并在提交前复核版本号、签名和隐私问卷。

## 7. 目录结构

```text
CreditCardManager/
  App/          App 入口、首次引导/锁定状态和三标签根界面（待办 / 账单 / 我的）
  Domain/       金额、状态、日期和表单校验规则
  Features/     待办、本月明细、账单列表/账单详情/单期详情、账单表单、我的（通知 / 备份与恢复）与隐私界面
  Models/       SwiftData 模型
  Resources/    App Icon、AccentColor 和 PrivacyInfo.xcprivacy
  Services/     本地通知调度和 Face ID 应用锁
  Shared/       主 App 与 Widget 共用的脱敏快照结构
CreditCardManagerWidget/  桌面小组件（只读 App Group 快照）
CreditCardManagerTests/     规则、持久化、通知和会话单元测试
CreditCardManagerUITests/   端到端 UI 流程测试
docs/                      开发文档
project.yml                XcodeGen 工程定义
```

## 8. 数据、通知和权限约定

- 金额统一使用 `Decimal`，首版仅按人民币汇总。
- 日期固定按北京时间：App 和小组件启动时调用 `BeijingTime.useAsDefault()`。UI 测试推算日期也要用北京时间。
- SwiftData 当前使用 `AppSchemaV5`，通过 `AppSchemaMigrationPlan` 从 V1 经 V1.5 / V2 / V3 / V4 迁移到 V5（1.0.12 未改 Schema）；禁止删除旧 Store、失败后新建空库或要求用户重录。
- `Bill` 表示独立账期实例。计划账期唯一键为 `<plan UUID>:<occurrenceIndex>`；无计划旧账单为 `legacy:<bill UUID>`。`scheduledDueDate` 是规则原始日期，`dueDate` 是用户可编辑的实际日期。
- 周期对账会补齐规则生效日起至今天的全部账期，并预生成最多 12 个未来账期，已操作的未来账期另行保留。计划编辑只替换纯净未来账期，不改历史、逾期、已还款、已编辑或跳过账期。
- 账单状态由金额和日期实时计算；首页所有待还金额统一使用 `BillRules.remaining(amount:paid:)`。
- 到期提醒标识遵循 `ccm.bill.<UUID>.day.<offset>`。待补催填为 `fill.0`/`fill.1`/`fill.3`（需 `CreditCard.statementDay`）。逾期提醒按全局频率使用稳定 token：`od1`（每天一次）、`od2`（每两天一次）、`od3`（每天三次）；选「关闭」则不产生逾期标识。
- 「1 小时后提醒」和「明天再提醒」共用 `ccm.snooze.<UUID>`，内容和角标按送达时刻的最新账单生成。1.0.12 起是写死送达时刻的日历触发器（「通知」页可列出准确时间）；不参与账单提醒的公平排序，但会占用待发容量；账单还清或删除时必须一并精确清理。写入后读回核对时间、内容、类别及账期版本。若收紧隐私时无法安全更新延后提醒，则移除旧请求，保留提示直至用户关闭或清空数据。
- 主 App 与 Widget 都必须带 `group.com.yunxin.creditcardmanager` entitlement；新增机器或发版前用 `-allowProvisioningUpdates` 刷新两个 target 的 profile，并核对签名 entitlements。Widget 不得直接读取或迁移生产 SwiftData Store，只读未来 35 天候选快照并按日筛选 7 天窗口。
- 本地通知采用差量对账：`NotificationScheduler.reconcile` 只处理 `ccm.bill.` 前缀，比较 identifier、标题、正文、触发时间、账期版本和展示属性后分类 unchanged / new / changed / stale；通常先 add/upsert，再删 stale；容量不足时先确认腾位，新增失败或未入队时恢复被腾位和覆盖的旧请求并报告。普通 reconcile **禁止** `removeAllPending`。
- 常规排程用 60 个名额，扣除延后等非账单请求。优先近期到期当天，当前账单保留当天或首次催还，再保留一次提前提醒和近期仅有的一条，然后给每个计划的下一期保留到期当天。其余按近期、当前期和远期分配，当天优先于重复提醒。仍有未来账期没有到期当天提醒时，在最早缺口前一天安排 `ccm.reopen`，不计入 60 条。待发请求 3 秒内到点时，先等送达再重排。实际当日缺口由 `missingDueDays` 报告，不能拿催填代替。对账时刚送达的通知不应撤回别的未来提醒。前台跨日也会刷新。首页和账期详情按提醒时刻更新，通知页随队列变化读取最新报告和待发请求，读取操作不会再次触发对账。通知页平时只显示下一条提醒，近 7 天内有缺口、对账失败或延后提醒被取消时才显示「需要处理」，远期未排入不提示。「缺少到期当天提醒」在前台重新核对权限，不沿用进入页面时的列表。
- 全局偏好 `NotificationPreferences`（UserDefaults）：默认逾期「每天一次」、隐私「显示名称隐藏金额」。设置变更后立即差量重排。同步已有计划失败时，须先还原提前天数、小时和分钟再回滚，避免 iOS 26 重新把内存字段标记为待保存。
- 通知权限请求提醒、声音和角标。角标只显示逾期与今天到期的笔数。前台的账单与延后提醒同时请求横幅、声音和通知中心列表。
- 通知拒绝不影响记账；待办页提示条和「我的 → 通知」页都可跳转系统设置。只因未授权导致的对账失败（`failedOnlyForAuthorization`）不弹「提醒未生效」。
- 单测重点：`CreditCardManagerTests/NotificationSchedulerTests`（频率、隐私、公平分配、差量同步、并发 cancel）。
- Face ID 是可选应用锁，不用于支付或登录。
- 删除账单（`BillDeletion`）或整个计划（`BillPlanDeletion`）时先成功保存数据库变更，再取消对应本地通知；清空全部数据成功后清 Widget 缓存和本 App 全部待发/已投递通知。保存失败不提前删除提醒。

## 9. 常见问题

### 工程生成后出现非预期 diff

确认使用 XcodeGen 2.45.4（固定版本，本地与 CI 必须一致）。生成后只应由 `project.yml` 决定工程设置。测试 target 必须保留 `GENERATE_INFOPLIST_FILE: YES`，单元测试必须保留中文产品路径对应的显式 `TEST_HOST`，主 target 必须保留英文 `PRODUCT_MODULE_NAME`。

### 找不到模拟器目标

先运行 `xcrun simctl list runtimes` 和 `xcrun simctl list devices available`。安装匹配 Runtime，或把命令中的设备名和系统版本替换为本机真实可用值。

### 真机签名失败

确认设备已连接、开发者模式已开启、团队证书有效且 Bundle ID 未冲突。必要时在 Xcode 账号设置刷新证书和 Profile，再重新生成工程并构建。

### UI 测试残留状态

UI 测试每次启动都会重置专用 UserDefaults suite，并使用内存数据库。若仍遇到模拟器系统状态异常，可先退出测试 App，再执行 `xcrun simctl shutdown <UDID>` 后重新启动模拟器。

### 本地通知没有按预期显示

先在「我的 → 通知」确认通知权限、横幅设置和下一条提醒的时间，再创建一笔临近到期的测试账单验证。专注模式、通知摘要、系统通知设置和用户修改系统时间都可能影响显示；本地通知属于 iOS 尽力交付，不应承诺绝对准时。
