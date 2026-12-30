import AppKit
import Testing
@testable import MacHub

/// Where the mouse goes down on the shelf decides whether macOS moves the window or the files.
enum Marked { @TaskLocal static var name = "" }

/// More of them than the Mac has cores, each waiting for a task: on the threads tasks share, none of them would ever end.
@Test func workThatWaitsLeavesRoomForTasks() async {
    let ended = await Marked.$name.withValue("here") {
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<ProcessInfo.processInfo.activeProcessorCount * 2 {
                group.addTask {
                    await OwnThread.run {
                        let done = DispatchSemaphore(value: 0)
                        Task.detached { done.signal() }
                        return done.wait(timeout: .now() + 30) == .success && Marked.name == "here"
                    }
                }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
    }
    #expect(ended.count == ProcessInfo.processInfo.activeProcessorCount * 2 && !ended.contains(false))
    let cancelled = Task { () -> Bool in
        try? await Task.sleep(for: .seconds(30))
        return await OwnThread.run { Task.isCancelled }
    }
    cancelled.cancel()
    #expect(await cancelled.value)
}

@MainActor @Test func draggingAllFilesDoesNotMoveTheShelf() throws {
    ShelfStore.shared.items = [URL(fileURLWithPath: "/etc/hosts"), URL(fileURLWithPath: "/etc/services")]
    defer { ShelfStore.shared.items = [] }
    let shelf = ShelfContentView(frame: NSRect(x: 0, y: 0, width: ShelfContentView.width, height: 190))
    shelf.reload()
    shelf.layoutSubtreeIfNeeded()
    let button = try #require(shelf.subviews.first { $0 is ShelfDragAllView })
    for x in stride(from: button.frame.minX + 2, to: button.frame.maxX, by: 10) {
        let hit = try #require(shelf.hitTest(NSPoint(x: x, y: button.frame.midY)))
        #expect(hit is ShelfDragAllView && !hit.mouseDownCanMoveWindow)
    }
    let row = try #require(shelf.hitTest(NSPoint(x: 100, y: 120)))
    #expect(!row.mouseDownCanMoveWindow)      // one file on its own
    #expect(shelf.mouseDownCanMoveWindow)      // the background still moves the shelf
}

/// Without a main menu ⌘V does nothing in a text field, such as the one for the API key.
@MainActor @Test func theUsualKeysWorkInTextFields() {
    let keys = AppDelegate.mainMenu().items.flatMap { $0.submenu?.items ?? [] }.filter { $0.action != nil }.map(\.keyEquivalent)
    #expect(Set(keys).isSuperset(of: ["x", "c", "v", "a", "z", "Z", "w", "q", ","]))
}
