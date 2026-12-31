import AppKit
import AVFoundation
import MacHubCore
import SwiftUI

/// What macOS lets Mac Hub do. Checking a permission never asks for it.
enum Permission: String, CaseIterable, Identifiable {
    case accessibility, screen, microphone, camera, finder
    enum State { case allowed, off, notAsked }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: Self.accessibilityPage().name
        case .screen: "Screen Recording"
        case .microphone: "Microphone"
        case .camera: "Camera"
        case .finder: "Automation (Finder)"
        }
    }
    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screen: "rectangle.dashed.badge.record"
        case .microphone: "mic"
        case .camera: "camera"
        case .finder: "folder"
        }
    }
    var purpose: String {
        switch self {
        case .accessibility: "Pastes dictated and cleaned text, scrolls during a scrolling capture, clicks for the auto clicker, and opens the wheels with keys alone, such as ⌘⇧."
        case .screen: "Scrolling captures, QR codes and copying text from the screen. Restart Mac Hub after you allow it."
        case .microphone: "Dictation."
        case .camera: "The Mirror tool."
        case .finder: "Opens the wheel for the files selected in Finder, empties the Trash and ejects disks."
        }
    }

    /// How to allow it, when macOS doesn't make that clear by itself.
    var steps: String? { self == .accessibility ? Self.accessibilityPage().steps : nil }

    /// What System Settings calls the Accessibility permission. macOS renamed it in 27.0 and again in 27.3.
    /// Since 27.3 macOS shows no question and adds no switch: people add the app to the list themselves.
    static func accessibilityPage(on v: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> (name: String, steps: String?) {
        switch (v.majorVersion, v.minorVersion) {
        case (...26, _): ("Accessibility", nil)
        case (27, ..<3): ("Device Control and Data Access", nil)
        default: ("System & App Protection Override", "In System Settings, click +, choose Mac Hub, then Override (or Bypass) System Protections. Click OK on each warning, then Allow. Every app with this permission gets the same warnings. With Choose Apps, pasting and clicking may not work.")
        }
    }

    var state: State {
        switch self {
        // macOS doesn't tell "off" from "never asked" for these two.
        case .accessibility: AXIsProcessTrusted() ? .allowed : .off
        case .screen: CGPreflightScreenCaptureAccess() ? .allowed : .off
        case .microphone: Self.capture(.audio)
        case .camera: Self.capture(.video)
        case .finder:
            switch Self.finderStatus(ask: false) {
            case noErr: .allowed
            case OSStatus(errAEEventWouldRequireUserConsent): .notAsked
            default: .off
            }
        }
    }

    /// Asks macOS for the permission. Once it has been refused, only System Settings can turn it on, so that opens instead.
    @MainActor func request() async {
        let before = state
        switch self {
        case .accessibility: QuillController.requestAccessibility()   // also adds Mac Hub to the list
        case .screen: CGRequestScreenCaptureAccess()
        case .microphone where before == .notAsked: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .camera where before == .notAsked: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .finder where before == .notAsked: _ = await OwnThread.run { Self.finderStatus(ask: true) }   // waits for the answer
        default: break
        }
        if before == .off { NSWorkspace.shared.open(settingsURL) }
    }

    private var settingsURL: URL {
        let page = switch self {
        case .accessibility: "Accessibility"
        case .screen: "ScreenCapture"
        case .microphone: "Microphone"
        case .camera: "Camera"
        case .finder: "Automation"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(page)")!
    }

    private static func capture(_ type: AVMediaType) -> State {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .off
        }
    }

    private static func finderStatus(ask: Bool) -> OSStatus {
        let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        return AEDeterminePermissionToAutomateTarget(finder.aeDesc, typeWildCard, typeWildCard, ask)
    }
}

/// Settings → Permissions: what is allowed and what is missing.
struct PermissionsPane: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        _ = ui.permissionChecks   // read the states again after a change
        return Page(title: "Permissions") {
            Card {
                ForEach(Permission.allCases) { PermissionRow(permission: $0, ui: ui) }
                Text("Each one is only needed for the features listed with it. You can change them at any time in System Settings → Privacy & Security.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in ui.permissionChecks += 1 }
    }
}

struct PermissionRow: View {
    let permission: Permission
    let ui: SettingsModel

    var body: some View {
        _ = ui.permissionChecks
        let state = permission.state
        return HStack(spacing: 12) {
            Image(systemName: permission.symbol).frame(width: 24).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.title)
                Text(permission.purpose).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if state != .allowed, let steps = permission.steps {
                    Text(steps).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            switch state {
            case .allowed: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .off: Label("Off", systemImage: "xmark.circle.fill").foregroundStyle(.orange)
            case .notAsked: Text("Not asked yet").foregroundStyle(.secondary)
            }
            if state != .allowed {
                Button(state == .off ? "Open Settings…" : "Allow…") {
                    Task { await permission.request(); ui.permissionChecks += 1 }
                }
            }
        }
        .padding(.vertical, 2)
        .setting(Setting(permission))
    }
}
