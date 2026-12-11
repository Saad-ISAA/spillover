import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import SpilloverCore
import UserNotifications

/// App-only preferences (UI behaviour). Routing state never lives here; it lives in ~/.spillover.
@MainActor
final class Preferences: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var showPercentInMenuBar: Bool {
        didSet { defaults.set(showPercentInMenuBar, forKey: "showPercentInMenuBar") }
    }

    @Published var notifyNearLimit: Bool {
        didSet {
            defaults.set(notifyNearLimit, forKey: "notifyNearLimit")
            if notifyNearLimit { LimitNotifier.requestAuthorization() }
        }
    }

    /// Keep the Dock icon after the window closes (it always shows while the window is open).
    @Published var alwaysInDock: Bool {
        didSet {
            defaults.set(alwaysInDock, forKey: "alwaysInDock")
            DockPresence.alwaysShown = alwaysInDock
        }
    }

    /// "system", "light" or "dark".
    @Published var appearance: String {
        didSet {
            defaults.set(appearance, forKey: "appearance")
            Self.apply(appearance: appearance)
        }
    }

    @Published private(set) var openAtLogin: Bool

    init() {
        showPercentInMenuBar = defaults.object(forKey: "showPercentInMenuBar") as? Bool ?? false
        notifyNearLimit = defaults.object(forKey: "notifyNearLimit") as? Bool ?? true
        let look = defaults.string(forKey: "appearance") ?? "system"
        appearance = look
        let dock = defaults.object(forKey: "alwaysInDock") as? Bool ?? false
        alwaysInDock = dock
        openAtLogin = Self.isBundled && SMAppService.mainApp.status == .enabled
        DockPresence.alwaysShown = dock
        Self.apply(appearance: look)
    }

    /// Login items and notifications need a real app bundle (not a bare development binary).
    nonisolated static var isBundled: Bool { Bundle.main.bundleIdentifier != nil }

    /// For SwiftUI scenes (the menu bar popover does not always inherit the app's appearance).
    var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    /// The window and the menu bar popover follow this; "system" follows macOS.
    static func apply(appearance: String) {
        switch appearance {
        case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        default: NSApplication.shared.appearance = nil
        }
    }

    func setOpenAtLogin(_ on: Bool) throws {
        guard Self.isBundled else { return }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// The Dock icon: shown while the Spillover window is open (so the window can be found with
/// Command-Tab and the Dock), or always if the user asks; otherwise the app lives in the menu bar.
@MainActor
enum DockPresence {
    static var alwaysShown = false { didSet { update() } }
    private static var windowOpen = false
    /// Opens the main window; set by a view that can open windows.
    static var openMainWindow: (() -> Void)?

    static func windowDidOpen() {
        windowOpen = true
        update()
    }

    static func windowDidClose() {
        windowOpen = false
        update()
    }

    /// Close the window and leave the Dock; the menu bar icon keeps running. The first time,
    /// say where Spillover went.
    static func retreatToMenuBar() {
        for window in NSApp.windows where window.isVisible && window.canBecomeMain {
            window.close()
        }
        windowOpen = false
        update()
        let key = "toldAboutMenuBar"
        guard !UserDefaults.standard.bool(forKey: key), Preferences.isBundled else { return }
        UserDefaults.standard.set(true, forKey: key)
        let content = UNMutableNotificationContent()
        content.title = "Spillover is still in the menu bar"
        content.body = "It keeps routing and watching limits. To quit completely, choose Quit Spillover in its menu."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }

    private static func update() {
        let policy: NSApplication.ActivationPolicy = alwaysShown || windowOpen ? .regular : .accessory
        guard NSApp != nil, NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular { NSApp.activate(ignoringOtherApps: true) }
    }
}

/// Posts a notification once per login change: an account that started holding another Claude
/// login (a sign-in that used the browser's account, say).
enum LoginNotifier {
    static func check(_ changes: [LoginWatch.Change], profiles: [Profile]) {
        guard Preferences.isBundled else { return }
        for c in changes {
            let key = "login-change-\(c.profileId)-\(c.to.fingerprint)-\(Int(c.at.timeIntervalSince1970))"
            guard !UserDefaults.standard.bool(forKey: key) else { continue }
            UserDefaults.standard.set(true, forKey: key)
            let name = profiles.first { $0.id == c.profileId }?.displayName ?? c.profileId
            let content = UNMutableNotificationContent()
            content.title = "\(name) is on another Claude login"
            content.body = "It changed from \(c.from.label) to \(c.to.label). If that is wrong, log it in again in Spillover's Accounts."
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
        }
    }
}

/// Posts a notification once per account, limit window and threshold, with a one-click action
/// that moves that account's folders and open chats to the account with the most room.
enum LimitNotifier {
    static let thresholds: [Double] = [80, 95]
    static let moveAction = "move"
    private static var categories: [String: UNNotificationCategory] = [:]

    /// Action buttons carry their title, so there is one category per target account.
    private static func category(movingTo target: Profile) -> String {
        let id = "near-limit-\(target.id)"
        if categories[id] == nil {
            let action = UNNotificationAction(identifier: moveAction, title: "Move work to \(target.displayName)", options: [])
            categories[id] = UNNotificationCategory(identifier: id, actions: [action], intentIdentifiers: [], options: [])
            UNUserNotificationCenter.current().setNotificationCategories(Set(categories.values))
        }
        return id
    }

    static func requestAuthorization() {
        guard Preferences.isBundled else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func check(snapshots: [String: UsageSnapshot], profiles: [Profile], policy: AutoPolicy, now: Date = Date()) {
        guard Preferences.isBundled else { return }
        let defaults = UserDefaults.standard
        var sent = Set(defaults.stringArray(forKey: "sentLimitNotifications") ?? [])
        for p in profiles {
            guard let s = snapshots[p.id] else { continue }
            for w in s.windows where w.kind != .spendLimit {
                let pct = w.effectivePercentage(at: now)
                if let cap = policy.caps[p.id]?.limit(for: w.kind), pct >= cap {
                    let key = "\(p.id)|\(w.kind.rawValue)|\(Int(w.resetsAt.timeIntervalSince1970))|cap"
                    if !sent.contains(key) {
                        sent.insert(key)
                        notifyCap(p, window: w, cap: cap, snapshots: snapshots, profiles: profiles, policy: policy, now: now, key: key)
                    }
                    continue
                }
                guard let threshold = thresholds.last(where: { pct >= $0 }) else { continue }
                let key = "\(p.id)|\(w.kind.rawValue)|\(Int(w.resetsAt.timeIntervalSince1970))|\(Int(threshold))"
                guard !sent.contains(key) else { continue }
                sent.insert(key)
                let content = UNMutableNotificationContent()
                content.title = "\(p.displayName): \(Int(pct.rounded()))% of \(w.kind.label.lowercased()) used"
                let others = profiles.filter { $0.id != p.id }
                if let target = policy.choose(profiles: others, snapshots: snapshots, now: now),
                    !policy.isOutOfRoom(snapshots[target.id], now: now)
                {
                    content.body = "Resets in \(Fmt.countdown(to: w.resetsAt, now: now)). \(target.displayName) has the most room."
                    content.categoryIdentifier = category(movingTo: target)
                    content.userInfo = ["from": p.id, "to": target.id]
                } else {
                    content.body = "Resets in \(Fmt.countdown(to: w.resetsAt, now: now)). No other account has much room either."
                }
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: key, content: content, trigger: nil))
            }
        }
        // Keep the memory small: only keys whose window has not reset yet matter.
        defaults.set(Array(sent), forKey: "sentLimitNotifications")
        prune(defaults, now: now)
    }

    /// An account reached a cap the user set: Spillover stops using it until the window resets.
    private static func notifyCap(
        _ p: Profile, window w: UsageWindow, cap: Double, snapshots: [String: UsageSnapshot], profiles: [Profile],
        policy: AutoPolicy, now: Date, key: String
    ) {
        let content = UNMutableNotificationContent()
        let which = w.kind == .sevenDay ? "weekly" : "5-hour"
        content.title = "\(p.displayName) reached its \(Int(cap))% \(which) cap"
        let pause = "Its chats pause and resume when it resets in \(Fmt.countdown(to: w.resetsAt, now: now))."
        if let target = policy.choose(profiles: profiles.filter { $0.id != p.id }, snapshots: snapshots, now: now),
            !policy.isOutOfRoom(snapshots[target.id], now: now)
        {
            content.body = "\(pause) \(target.displayName) has the most room."
            content.categoryIdentifier = category(movingTo: target)
            content.userInfo = ["from": p.id, "to": target.id]
        } else {
            content.body = pause
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }

    private static func prune(_ defaults: UserDefaults, now: Date) {
        let sent = Set(defaults.stringArray(forKey: "sentLimitNotifications") ?? [])
        let live = sent.filter { key in
            let parts = key.split(separator: "|")
            guard parts.count == 4, let t = Double(parts[2]) else { return false }
            return Date(timeIntervalSince1970: t) > now
        }
        defaults.set(Array(live), forKey: "sentLimitNotifications")
    }
}
