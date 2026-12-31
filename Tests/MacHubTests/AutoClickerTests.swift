import AppKit
import Foundation
import Testing
@testable import MacHub

/// Fake click, pointer, trust, toast and Esc. No real mouse events are posted.
@MainActor
final class ClickRig {
    var pointer = CGPoint(x: 100, y: 100)
    var clicks: [CGPoint] = []
    var said: [(String, Bool)] = []
    var trusted = true
    var prompts = 0
    var escHandler: (() -> Void)?
    var registered = 0
    var unregistered: [UInt32] = []
    var onClick: ((Int) -> Void)?
    var onSay: ((String) -> Void)?
    var onLook: (() -> Void)?

    lazy var clicker = AutoClicker(
        click: { [unowned self] p in self.clicks.append(p); self.onClick?(self.clicks.count) },
        pointer: { [unowned self] in defer { self.onLook?() }; return self.pointer },
        trusted: { [unowned self] in self.trusted },
        prompt: { [unowned self] in self.prompts += 1 },
        tick: 0.01,
        say: { [unowned self] text, ok in self.said.append((text, ok)); self.onSay?(text) },
        registerEsc: { [unowned self] handler in self.registered += 1; self.escHandler = handler; return 7 },
        unregisterEsc: { [unowned self] id in self.unregistered.append(id) })

    var lastToast: String? { said.last?.0 }

    /// Lets the timers run until the clicker stops, with a cap so a broken test cannot hang.
    func waitUntilStopped() async {
        var n = 0
        while clicker.isRunning && n < 1000 { try? await Task.sleep(for: .milliseconds(5)); n += 1 }
    }
}

@MainActor @Test func settingsReadTheFieldsAndClampThem() {
    let missing = AutoClicker.settings([:])
    #expect(missing.speed == 10 && missing.count == 100)
    for junk in ["abc", "nan", "inf", ""] {
        let s = AutoClicker.settings(["speed": junk, "count": junk])
        #expect(s.speed == 10 && s.count == 100)
    }
    let low = AutoClicker.settings(["speed": "-3", "count": "-3"])
    #expect(low.speed == 0.1 && low.count == 1)
    let zero = AutoClicker.settings(["speed": "0", "count": "0"])
    #expect(zero.speed == 0.1 && zero.count == 1)
    let big = AutoClicker.settings(["speed": "1e9", "count": "1e9"])
    #expect(big.speed == 50 && big.count == 100_000)
    let normal = AutoClicker.settings(["speed": "25", "count": "40"])
    #expect(normal.speed == 25 && normal.count == 40)
}

@MainActor @Test func clicksExactlyCountTimesAtTheAnchorThenStops() async {
    let rig = ClickRig()
    rig.clicker.toggle(params: ["speed": "50", "count": "5"])
    #expect(rig.clicker.isRunning)
    await rig.waitUntilStopped()
    #expect(rig.clicks.count == 5)
    #expect(rig.clicks.allSatisfy { $0 == CGPoint(x: 100, y: 100) })
    #expect(rig.unregistered == [7])
    #expect(!rig.clicker.isRunning)
    #expect(rig.lastToast == "Auto clicker done · 5 clicks")
}

@MainActor @Test func pointerMovedFarStopsBeforeTheNextClick() async {
    let rig = ClickRig()
    rig.onClick = { n in if n == 3 { rig.pointer.x += 20 } }
    rig.clicker.toggle(params: ["speed": "50", "count": "10"])
    await rig.waitUntilStopped()
    #expect(rig.clicks.count == 3)
    #expect(rig.unregistered == [7])
    #expect(rig.lastToast == "Auto clicker stopped · 3 clicks")
}

@MainActor @Test func smallWobbleDoesNotStop() async {
    let rig = ClickRig()
    rig.onClick = { n in if n == 3 { rig.pointer.x += 5 } }
    rig.clicker.toggle(params: ["speed": "50", "count": "10"])
    await rig.waitUntilStopped()
    #expect(rig.clicks.count == 10)
    #expect(rig.lastToast == "Auto clicker done · 10 clicks")
}

@MainActor @Test func movingDuringCountdownIsAllowedAndClicksWhereItEnded() async {
    let rig = ClickRig()
    rig.onSay = { text in if text.contains("in 2") { rig.pointer = CGPoint(x: 300, y: 300) } }
    rig.clicker.toggle(params: ["speed": "50", "count": "3"])
    await rig.waitUntilStopped()
    #expect(rig.clicks.count == 3)
    #expect(rig.clicks.allSatisfy { $0 == CGPoint(x: 300, y: 300) })
}

@MainActor @Test func escDuringCountdownMakesNoClicks() async {
    let rig = ClickRig()
    rig.onSay = { text in if text.contains("in 2") { rig.escHandler?() } }
    rig.clicker.toggle(params: ["speed": "50", "count": "5"])
    await rig.waitUntilStopped()
    #expect(rig.clicks.isEmpty)
    #expect(!rig.clicker.isRunning)
    #expect(rig.unregistered == [7])
    #expect(rig.lastToast == "Auto clicker stopped · 0 clicks")
}

@MainActor @Test func toggleWhileRunningStops() {
    let rig = ClickRig()
    rig.clicker.toggle(params: [:])
    #expect(rig.clicker.isRunning)
    rig.clicker.toggle(params: [:])
    #expect(!rig.clicker.isRunning)
    #expect(rig.unregistered == [7])
    #expect(rig.lastToast == "Auto clicker stopped · 0 clicks")
}

@MainActor @Test func untrustedMakesNoClicksAndRegistersNothing() {
    let rig = ClickRig()
    rig.trusted = false
    rig.clicker.toggle(params: ["count": "3"])
    #expect(!rig.clicker.isRunning)
    #expect(rig.registered == 0)
    #expect(rig.prompts == 1)
    #expect(rig.clicks.isEmpty)
    #expect(rig.lastToast == "Mac Hub isn’t allowed to click yet. See Settings → Permissions")
    #expect(rig.said.last?.1 == false)
}

@MainActor @Test func slowClickingNoticesTheMouseAtOnce() async {
    let rig = ClickRig()
    // The mouse moves right after the clicker has looked where to click, however busy this Mac is.
    rig.onLook = { [unowned rig] in rig.pointer.x += 50 }
    rig.clicker.toggle(params: ["speed": "0.1", "count": "5"])   // one click every 10 seconds
    await rig.waitUntilStopped()      // gives up before the first click would come
    #expect(!rig.clicker.isRunning)
    #expect(rig.clicks.isEmpty)
    #expect(rig.pointer.x == 200)      // the spot, then one look
}
