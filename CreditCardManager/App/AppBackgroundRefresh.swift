import BackgroundTasks
import OSLog
import SwiftData

struct BackgroundRefreshResult: Equatable {
    let didReconcilePlans: Bool
    let notificationReport: NotificationReconcileReport?
    let wasCancelled: Bool

    var taskSucceeded: Bool {
        didReconcilePlans && notificationReport?.isSuccessful == true && !wasCancelled
    }

    var requiresAttention: Bool {
        notificationReport?.requiresAttention == true
    }
}

/// 后台机会由系统决定；此处只在获得运行时间时补齐账期并差量重排提醒。
@MainActor
enum AppBackgroundRefresh {
    static let taskIdentifier = "com.yunxin.creditcardmanager.refresh"

    private static let refreshInterval: TimeInterval = 6 * 60 * 60
    private static var didRegister = false

    static func register(
        isUITesting: Bool,
        containerProvider: @escaping @MainActor () -> ModelContainer?,
        scheduler: NotificationScheduler
    ) -> Bool {
        guard !isUITesting else { return false }
        guard !didRegister else { return true }
        didRegister = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: .main
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task { @MainActor in
                // 先续约再工作：即使本轮因文件保护或到期失败，系统仍有下一次尝试机会。
                scheduleNext(isUITesting: false)
                return await run(container: containerProvider(), scheduler: scheduler)
            }
            refreshTask.expirationHandler = { @Sendable in work.cancel() }
            Task {
                let result = await work.value
                refreshTask.setTaskCompleted(success: result.taskSucceeded)
            }
        }
        guard didRegister else {
            Logger.backgroundRefresh.error("后台账期刷新任务注册失败")
            return false
        }
        return true
    }

    static func scheduleNext(isUITesting: Bool) {
        guard !isUITesting, didRegister else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: refreshInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Logger.backgroundRefresh.error(
                "后台账期刷新请求提交失败: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// 使用独立 ModelContext，避免把前台未保存表单写盘或因后台失败 rollback 前台编辑。
    static func run(
        container: ModelContainer?,
        scheduler: NotificationScheduler
    ) async -> BackgroundRefreshResult {
        guard !Task.isCancelled else {
            return BackgroundRefreshResult(didReconcilePlans: false, notificationReport: nil, wasCancelled: true)
        }
        guard let container else {
            Logger.backgroundRefresh.error("后台账期刷新未取得已打开的数据存储")
            return BackgroundRefreshResult(didReconcilePlans: false, notificationReport: nil, wasCancelled: false)
        }

        let context = ModelContext(container)
        let didReconcilePlans: Bool
        do {
            try BillPlanCoordinator(modelContext: context).reconcile()
            didReconcilePlans = true
        } catch {
            Logger.backgroundRefresh.error(
                "后台周期账期对账失败: \(String(describing: error), privacy: .public)"
            )
            didReconcilePlans = false
        }

        guard !Task.isCancelled else {
            return BackgroundRefreshResult(
                didReconcilePlans: didReconcilePlans,
                notificationReport: nil,
                wasCancelled: true
            )
        }
        let report = await NotificationCoordinator(
            modelContext: context,
            scheduler: scheduler
        ).reconcile()
        let wasCancelled = Task.isCancelled
        if !report.isSuccessful {
            Logger.backgroundRefresh.error("后台提醒同步失败: \(report.failures.count, privacy: .public) 项")
        } else if report.isAtCapacity {
            Logger.backgroundRefresh.warning("后台提醒同步受容量限制: 近期 \(report.nearTermUncoveredBillCount, privacy: .public) 笔账单无提醒")
        }
        return BackgroundRefreshResult(
            didReconcilePlans: didReconcilePlans,
            notificationReport: report,
            wasCancelled: wasCancelled
        )
    }
}

private extension Logger {
    static let backgroundRefresh = Logger(
        subsystem: "com.yunxin.creditcardmanager",
        category: "BackgroundRefresh"
    )
}
