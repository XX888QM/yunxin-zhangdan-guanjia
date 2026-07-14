# 信用卡管家

信用卡管家是一款 iOS 离线账单记录与本地还款提醒工具。用户手动录入信用卡基础信息、账单和还款记录，App 在设备本地计算待还金额与状态，并通过 iOS 本地通知提醒还款。

## 首版功能

- 管理信用卡：银行名称、昵称、可选尾号、可选额度、账单日、还款日和通用颜色。
- 管理账单：账单月份、金额、已还金额、应还日和备注。
- 记录部分或全部还款，自动显示未还、部分已还、已还清和已逾期状态。
- 首页汇总本月待还、已还、最近还款日和近期账单。
- 在应还日前 7 天、3 天、1 天和当天上午 9:00 安排本地通知。
- 可选 Face ID 应用锁、应用内隐私政策和一键清空全部本地数据。

## 隐私与产品边界

- 无账号、无服务器、无广告、无分析 SDK，也不上传、分享或销售用户数据。
- 不连接银行、邮箱或短信；不自动抓取账单。
- 不执行还款、支付、转账、办卡、贷款、征信或投资服务。
- 不保存完整卡号、CVV、密码或验证码，只允许用户选填卡号后四位。
- 所有数据使用 SwiftData 保存在当前设备；提醒使用 iOS 本地通知。

## 运行要求

- iOS 17.0 或更高版本
- macOS + Xcode 26.6
- XcodeGen 2.44.1

项目使用 SwiftUI、SwiftData、UserNotifications 和 LocalAuthentication，不包含第三方依赖。

## 快速开始

```bash
xcodegen generate --spec project.yml
xcodebuild build \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -destination "generic/platform=iOS Simulator"
```

随后可用 Xcode 打开 `CreditCardManager.xcodeproj`，选择 iOS 17+ 模拟器或已配置签名的 iPhone 运行。

## 文档

- [开发、构建和测试](docs/DEVELOPMENT.md)
- [App Store 审核说明](docs/APP_STORE_REVIEW.md)
