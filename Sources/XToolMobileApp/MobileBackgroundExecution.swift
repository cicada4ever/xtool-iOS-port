import BackgroundTasks
import Foundation
import UIKit

@MainActor
final class MobileBackgroundExecution {
    static let shared = MobileBackgroundExecution()

    private var pending: [String: (Any) -> Void] = [:]
    private var activeTask: Any?
    private var activeWorker: Task<Void, Never>?
    private var registered = false
    private var isPerforming = false

    private var taskIdentifierPrefix: String {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "sh.xtool.mobile"
        return "\(bundleIdentifier).continuedProcessingTask"
    }

    private var wildcardTaskIdentifier: String {
        taskIdentifierPrefix + ".*"
    }

    private init() {}

    func register() {
        guard !registered else { return }
        guard #available(iOS 26.0, *) else { return }

        registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: wildcardTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let continuedTask = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }

            Task { @MainActor [weak self] in
                self?.handle(continuedTask)
            }
        }
    }

    func perform(
        title: String,
        subtitle: String,
        onExpiration: @escaping @MainActor () -> Void = {},
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        guard !isPerforming else {
            throw MobileBackgroundExecutionError.operationAlreadyRunning
        }
        isPerforming = true
        defer { isPerforming = false }

        if #available(iOS 26.0, *), registered {
            do {
                try await performContinued(
                    title: title,
                    subtitle: subtitle,
                    onExpiration: onExpiration,
                    operation: operation
                )
                return
            } catch MobileBackgroundExecutionError.continuedTaskUnavailable {
                try await performWithUIKitAssertion(
                    title: title,
                    onExpiration: onExpiration,
                    operation: operation
                )
                return
            }
        }

        try await performWithUIKitAssertion(
            title: title,
            onExpiration: onExpiration,
            operation: operation
        )
    }

    func updateProgress(completed: Int, total: Int, subtitle: String) {
        guard #available(iOS 26.0, *), let activeTask = activeTask as? BGContinuedProcessingTask else { return }
        let safeTotal = max(total, 1)
        let safeCompleted = min(max(completed, 0), safeTotal)
        let units: Int64 = 10_000

        activeTask.progress.totalUnitCount = units
        activeTask.progress.completedUnitCount = Int64(
            (Double(safeCompleted) / Double(safeTotal) * Double(units)).rounded()
        )
        activeTask.updateTitle(activeTask.title, subtitle: subtitle)
    }

    @available(iOS 26.0, *)
    private func performContinued(
        title: String,
        subtitle: String,
        onExpiration: @escaping @MainActor () -> Void,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        let identifier = taskIdentifierPrefix + "." + UUID().uuidString

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pending[identifier] = { [weak self] taskValue in
                guard let task = taskValue as? BGContinuedProcessingTask else {
                    continuation.resume(throwing: MobileBackgroundExecutionError.continuedTaskUnavailable)
                    return
                }
                guard let self else {
                    task.setTaskCompleted(success: false)
                    continuation.resume(throwing: CancellationError())
                    return
                }

                self.activeTask = task
                task.progress.totalUnitCount = 10_000
                task.progress.completedUnitCount = 0
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        onExpiration()
                        self?.activeWorker?.cancel()
                    }
                }

                self.activeWorker = Task { @MainActor in
                    do {
                        try Task.checkCancellation()
                        try await operation()
                        try Task.checkCancellation()
                        task.setTaskCompleted(success: true)
                        self.activeTask = nil
                        self.activeWorker = nil
                        continuation.resume()
                    } catch {
                        task.setTaskCompleted(success: false)
                        self.activeTask = nil
                        self.activeWorker = nil
                        continuation.resume(throwing: error)
                    }
                }
            }

            let request = BGContinuedProcessingTaskRequest(
                identifier: identifier,
                title: title,
                subtitle: subtitle
            )
            request.strategy = .fail

            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                pending.removeValue(forKey: identifier)
                continuation.resume(throwing: MobileBackgroundExecutionError.continuedTaskUnavailable)
            }
        }
    }

    @available(iOS 26.0, *)
    private func handle(_ task: BGContinuedProcessingTask) {
        guard let launch = pending.removeValue(forKey: task.identifier) else {
            task.setTaskCompleted(success: false)
            return
        }
        launch(task)
    }

    private func performWithUIKitAssertion(
        title: String,
        onExpiration: @escaping @MainActor () -> Void,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        let handle = MobileBackgroundOperationHandle()
        let identifier = UIApplication.shared.beginBackgroundTask(withName: title) {
            Task { @MainActor in
                onExpiration()
                handle.cancel()
            }
        }

        defer {
            if identifier != .invalid {
                UIApplication.shared.endBackgroundTask(identifier)
            }
        }

        let worker = Task { @MainActor in
            try Task.checkCancellation()
            try await operation()
            try Task.checkCancellation()
        }
        handle.set(worker)
        try await worker.value
    }
}

@MainActor
private final class MobileBackgroundOperationHandle {
    private var worker: Task<Void, Error>?
    private var expired = false

    func set(_ worker: Task<Void, Error>) {
        self.worker = worker
        if expired {
            worker.cancel()
        }
    }

    func cancel() {
        expired = true
        worker?.cancel()
    }
}

private enum MobileBackgroundExecutionError: Error {
    case continuedTaskUnavailable
    case operationAlreadyRunning
}

@MainActor
final class MobileApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MobileBackgroundExecution.shared.register()
        return true
    }
}
