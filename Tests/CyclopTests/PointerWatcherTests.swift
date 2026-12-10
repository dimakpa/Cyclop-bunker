import AppKit
import Testing
@testable import Cyclop

@MainActor
struct PointerWatcherTests {
    private func watcher() -> PointerWatcher {
        let watcher = PointerWatcher()
        watcher.openRect = CGRect(x: 40, y: 90, width: 20, height: 10)
        watcher.closeRect = CGRect(x: 0, y: 0, width: 100, height: 100)
        return watcher
    }

    @Test func hoveringReopensPanelAfterItClosedBehindTheWatcher() {
        let watcher = watcher()
        watcher.setInside(true)
        watcher.isPanelOpen = { false }
        var changes: [Bool] = []
        watcher.onChange = { changes.append($0) }
        watcher.sample(CGPoint(x: 50, y: 95), at: Date())
        #expect(changes == [true])
    }

    @Test func collapsedPanelUsesNotchTargetEvenWhenWatcherWasInside() {
        let watcher = watcher()
        watcher.setInside(true)
        watcher.isPanelOpen = { false }
        var changes: [Bool] = []
        watcher.onChange = { changes.append($0) }
        let now = Date()
        watcher.sample(CGPoint(x: 50, y: 50), at: now)
        watcher.sample(CGPoint(x: 50, y: 50), at: now.addingTimeInterval(0.1))
        #expect(changes == [false])
        #expect(!watcher.isInside)
    }

    @Test func expandedPanelKeepsHoverAcrossItsWholeBody() {
        let watcher = watcher()
        watcher.isPanelOpen = { true }
        var changes: [Bool] = []
        watcher.onChange = { changes.append($0) }
        let now = Date()
        watcher.sample(CGPoint(x: 50, y: 50), at: now)
        watcher.sample(CGPoint(x: 50, y: 50), at: now.addingTimeInterval(0.1))
        #expect(changes == [true])
        #expect(watcher.isInside)
    }

    @Test func aPassingPointerDoesNotSkipTheOpeningDelay() {
        let watcher = watcher()
        watcher.isPanelOpen = { false }
        var changes: [Bool] = []
        watcher.onChange = { changes.append($0) }
        let now = Date()
        watcher.sample(CGPoint(x: 50, y: 95), at: now)
        watcher.sample(CGPoint(x: 50, y: 95), at: now.addingTimeInterval(0.01))
        #expect(changes.isEmpty)
        watcher.sample(CGPoint(x: 10, y: 10), at: now.addingTimeInterval(0.02))
        watcher.sample(CGPoint(x: 50, y: 95), at: now.addingTimeInterval(0.03))
        watcher.sample(CGPoint(x: 50, y: 95), at: now.addingTimeInterval(0.1))
        #expect(changes == [true])
    }
}
