# 云鑫账单管家

云鑫账单管家是一款 iOS 离线账单记录与本地还款提醒工具，同时管理信用卡账单和房租、话费等生活账单。用户手动录入账单计划，App 在设备本地按周期自动生成每期账单、计算待还金额与状态，并通过 iOS 本地通知提醒还款。

## 功能

- 同时管理信用卡账单和生活账单（房租、话费、宽带、物业、保险、自定义）。
- 账单计划支持不重复、每天、每周、每月、每年和每 N 周期；信用卡默认每期填写金额，生活账单可选固定金额或每期填写。
- 按计划自动生成每期账单，金额待填写时标记“待补金额”并仍安排提醒；历史、已还和单独编辑过的账单在计划修改时受保护。
- 记录部分或全部还款，自动显示待补、未还、部分已还、已还清和已逾期状态。
- 三标签结构：账单（仪表盘 + 信用卡/生活筛选）、统计（当月汇总与近六个月趋势）、我的（账单计划与信用卡管理、通知、Face ID、隐私、清空数据）。
- 在应还日前 7/3/1/0 天的自定义时间安排本地通知。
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
