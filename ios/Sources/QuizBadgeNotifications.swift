import Observation
import SwiftUI
import UIKit
import UserNotifications

@MainActor @Observable final class QuizBadgeNotifications {
    static let shared = QuizBadgeNotifications()
    private(set) var enabled = UserDefaults.standard.bool(forKey: "quizBadgeEnabled")
    private(set) var saving = false
    var errorText: String?
    @ObservationIgnored private weak var store: QuizStore?
    private var token = UserDefaults.standard.string(forKey: "quizBadgeToken")
    private var registeredSignature: String?
    private var registeredAt = Date.distantPast
    private var registering = false
    private var requestedAppleRegistration = false
    private let badgeUpdates = NotificationBadgeQueue { count, completion in
        UNUserNotificationCenter.current().setBadgeCount(count) { _ in completion() }
    }
    private var owner = UserDefaults.standard.string(forKey: "quizBadgeOwner")
    private let installationID: String
    private var reminderEnabled: Bool { UserDefaults.standard.bool(forKey: "reminderEnabled") }
    private var reminder: [String: Any]? {
        guard reminderEnabled else { return nil }
        return ["hour": UserDefaults.standard.object(forKey: "reminderHour") as? Int ?? 8,
                "minute": UserDefaults.standard.object(forKey: "reminderMinute") as? Int ?? 0,
                "timeZone": TimeZone.current.identifier]
    }
    private var environment: String {
        Bundle.main.object(forInfoDictionaryKey: "QuizPushEnvironment") as? String ?? "development"
    }

    private init() {
        let defaults = UserDefaults.standard
        installationID = defaults.string(forKey: "quizBadgeInstallation") ?? UUID().uuidString
        defaults.set(installationID, forKey: "quizBadgeInstallation")
    }

    func setEnabled(_ value: Bool, store: QuizStore) async {
        guard !saving else { return }
        saving = true; defer { saving = false }
        self.store = store
        errorText = nil
        if value {
            guard store.isSignedIn, !store.isDemo, !store.isReviewAccount, let account = store.accountID else { return }
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.badge])
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                guard settings.badgeSetting == .enabled else {
                    errorText = "Allow badges for 00Quiz in Settings, then turn this on again."
                    return
                }
                guard store.accountID == account, store.isSignedIn else { return }
                owner = account
                UserDefaults.standard.set(account, forKey: "quizBadgeOwner")
                enabled = true
                UserDefaults.standard.set(true, forKey: "quizBadgeEnabled")
                registerWithAppleIfNeeded()
            } catch { errorText = error.localizedDescription; return }
        } else {
            enabled = false
            UserDefaults.standard.set(false, forKey: "quizBadgeEnabled")
        }
        registeredSignature = nil
        await synchronize(store)
    }

    func synchronize(_ store: QuizStore) async {
        self.store = store
        guard store.isSignedIn, !store.isDemo, !store.isReviewAccount, let account = store.accountID else {
            clearLocalBadge(); return
        }
        if let owner, owner != account { reset() }
        if enabled || reminderEnabled {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard store.accountID == account else { return }
            if enabled && settings.badgeSetting != .enabled {
                enabled = false
                UserDefaults.standard.set(false, forKey: "quizBadgeEnabled")
                registeredSignature = nil
                errorText = "Badges are off in Settings."
            }
            if reminderEnabled && settings.alertSetting != .enabled {
                UserDefaults.standard.set(false, forKey: "reminderEnabled")
                registeredSignature = nil
                errorText = "Allow alerts for 00Quiz in Settings to use a morning reminder."
            }
            if enabled || reminderEnabled {
                if owner == nil { owner = account; UserDefaults.standard.set(account, forKey: "quizBadgeOwner") }
                registerWithAppleIfNeeded()
            }
        }
        updateLocalBadge(store)
        guard let token, owner == account, !registering else { return }
        let reminder = self.reminder
        let reminderSignature = reminder.map { "\($0["hour"]!):\($0["minute"]!)-\($0["timeZone"]!)" } ?? "off"
        let signature = "\(account)-\(token)-\(enabled)-\(environment)-\(reminderSignature)"
        guard signature != registeredSignature || Date.now.timeIntervalSince(registeredAt) > 12 * 3600 else { return }
        registering = true; defer { registering = false }
        do {
            try await store.setQuizBadgeDevice(installationID: installationID, token: token, environment: environment, enabled: enabled, reminder: reminder)
            guard store.accountID == account else { return }
            registeredSignature = signature; registeredAt = .now
            // Migrate the old repeating local reminder only after the server
            // has accepted this device's conditional reminder configuration.
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["daily-quiz"])
            errorText = nil
        } catch is CancellationError {
        } catch {
            errorText = enabled || reminderEnabled ? "Could not save notification settings. We’ll retry when the app is active."
                : "Notifications turned off here. Open the app online to finish turning them off on the server."
        }
    }

    func didRegister(_ data: Data) {
        requestedAppleRegistration = true
        token = data.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(token, forKey: "quizBadgeToken")
        if let store { Task { await synchronize(store) } }
    }

    func didFailRegistration() {
        requestedAppleRegistration = false
        if enabled || reminderEnabled { errorText = "Could not connect to Apple notifications. We’ll retry when the app is active." }
    }

    private func registerWithAppleIfNeeded() {
        // didRegister synchronizes our backend. Requesting Apple registration
        // again from that synchronization would recursively trigger didRegister.
        guard !requestedAppleRegistration else { return }
        requestedAppleRegistration = true
        UIApplication.shared.registerForRemoteNotifications()
    }

    func quizChanged(_ store: QuizStore) {
        updateLocalBadge(store)
    }

    func quizSaved(_ store: QuizStore) {
        // Request the clear now, without keeping the saved answer busy while
        // the notification service responds (or fails to respond).
        updateLocalBadge(store)
        if store.todaysQuiz?.isFullyAnswered == true {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["daily-quiz"])
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["daily-quiz", "00quiz-reminder-\(store.localDay)"])
        }
    }

    private func updateLocalBadge(_ store: QuizStore) {
        badgeUpdates.update { [weak self, weak store] in
            guard let self, let store else { return nil }
            if !self.enabled || !store.isSignedIn || store.isDemo || store.isReviewAccount { return 0 }
            // Preserve an incoming badge until today's state is known.
            guard store.hasCheckedTodaysQuiz || store.todaysQuiz != nil else { return nil }
            return store.todaysQuiz.map { $0.isFullyAnswered ? 0 : 1 } ?? 0
        }
    }

    func shouldPresentReminder() async -> Bool {
        guard let store else { return true }
        guard store.isSignedIn, !store.isDemo else { return false }
        if store.todaysQuiz?.isFullyAnswered == true { return false }
        await store.refresh()
        return store.todaysQuiz?.isFullyAnswered != true
    }

    func receivedPush() async {
        guard let store else { if !enabled { clearLocalBadge() }; return }
        await store.refresh()
        updateLocalBadge(store)
    }

    func reset() {
        enabled = false; owner = nil; registeredSignature = nil
        requestedAppleRegistration = false
        UserDefaults.standard.set(false, forKey: "reminderEnabled")
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["daily-quiz"])
        UserDefaults.standard.removeObject(forKey: "quizBadgeEnabled")
        UserDefaults.standard.removeObject(forKey: "quizBadgeOwner")
        token = nil
        UserDefaults.standard.removeObject(forKey: "quizBadgeToken")
        clearLocalBadge()
    }

    private func clearLocalBadge() {
        badgeUpdates.update { 0 }
    }
}

final class QuizAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in QuizBadgeNotifications.shared.didRegister(deviceToken) }
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in QuizBadgeNotifications.shared.didFailRegistration() }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.identifier == "daily-quiz" || notification.request.content.userInfo["quizReminder"] as? Bool == true {
            Task { @MainActor in
                let show = await QuizBadgeNotifications.shared.shouldPresentReminder()
                completionHandler(show ? [.banner, .sound] : [])
            }
            return
        }
        // Foreground pushes reconcile with the server so a queued pending push
        // cannot restore the badge after this device has completed the quiz.
        Task { @MainActor in await QuizBadgeNotifications.shared.receivedPush(); completionHandler([]) }
    }
}

struct QuizBadgeSettingsView: View {
    @Environment(QuizStore.self) private var store
    @State private var badges = QuizBadgeNotifications.shared
    var body: some View {
        Form {
            Section {
                Toggle("Badge when today’s quiz is ready", isOn: Binding(get: { badges.enabled }, set: { value in
                    Task { await badges.setEnabled(value, store: store) }
                }))
                .disabled(badges.saving || store.isDemo || store.isReviewAccount)
            } footer: {
                Text("Off by default. Show a 1 on this device’s app icon while today’s quiz is unfinished. It clears when you finish all five questions. No banner or sound.")
            }
            if let error = badges.errorText { Section { Text(error).foregroundStyle(.secondary) } }
            Section { Link("Open notification settings", destination: URL(string: UIApplication.openNotificationSettingsURLString)!) }
            if store.isDemo || store.isReviewAccount { Text("Quiz badges are unavailable in sample accounts.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Quiz badge")
    }
}
