import Foundation

nonisolated enum StackProcessingScheduler {
    static func run(
        plan: StackMemoryPlanner.Plan,
        cancellation: CancellationState,
        operation: @escaping @Sendable (_ worker: Int, _ workerCount: Int) -> Bool
    ) -> Bool {
        guard plan.workerCount > 0, plan.tileHeight > 0, plan.tileCount > 0 else { return false }
        let queue = OperationQueue()
        queue.name = "Astrux.StackTiles"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = plan.workerCount
        let completion = CompletionState()

        for worker in 0..<plan.workerCount {
            queue.addOperation {
                guard !cancellation.isCancelled, operation(worker, plan.workerCount) else {
                    completion.fail()
                    return
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return !completion.hasFailed && !cancellation.isCancelled
    }

    final class CancellationState: @unchecked Sendable {
        // The queue is joined before this task handle's owning operation returns.
        private let task: UnsafeCurrentTask?

        init(task: UnsafeCurrentTask?) {
            self.task = task
        }

        var isCancelled: Bool {
            task?.isCancelled ?? false
        }
    }

    private final class CompletionState: @unchecked Sendable {
        private let lock = NSLock()
        private var failed = false

        var hasFailed: Bool {
            lock.withLock { failed }
        }

        func fail() {
            lock.withLock { failed = true }
        }
    }
}
