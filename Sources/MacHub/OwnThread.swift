import Foundation

/// Swift runs all tasks on as few threads as the Mac has cores, and many of Apple's tools (text recognition, video export, the check of a
/// signature) need one of those to finish. Work that waits for such a tool on one of them can stand still for ever, and the rest of the app
/// with it. So work that waits gets a thread of its own here. It still sees whether its task was cancelled, and the task's values.
actor OwnThread {
    private nonisolated let queue = DispatchSerialQueue(label: "Mac Hub work")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private func perform<T>(_ work: () throws -> T) rethrows -> T { try work() }

    static func run<T>(_ work: () throws -> T) async rethrows -> T { try await OwnThread().perform(work) }
}
