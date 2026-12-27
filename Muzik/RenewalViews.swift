import SwiftUI
import UserNotifications

extension Renewal {
    private static let names = (0..<3).map { "renewal-\($0)" }

    /// Replaces any earlier reminders, so renewing the app moves them to the new date.
    /// Returns false if notifications are turned off for Muzik.
    @MainActor
    static func schedule() async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: names)
        guard UserDefaults.standard.object(forKey: key) as? Bool ?? true, let expiry else { return true }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        for (name, date) in zip(names, reminders(for: expiry, now: Date())) {
            let content = UNMutableNotificationContent()
            content.title = "Renew Muzik"
            content.body = "Muzik stops opening on " + text(expiry)
                + ". Install it again with Sideloadly before then, and don't delete it. Already done? Open Muzik once."
            content.sound = .default
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: name, content: content, trigger: trigger))
        }
        return true
    }

    static func text(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
    }
}

/// Sets the reminders each time Muzik opens, and says so in the app when little time is left.
struct RenewalReminder: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Renewal.key) private var isOn = true
    @AppStorage("renewalShown") private var lastShown = 0.0
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .task { _ = await Renewal.schedule() }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { check() }
            }
            .alert("Renew Muzik soon", isPresented: $isShown) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Muzik stops opening on " + (Renewal.expiry.map(Renewal.text) ?? "")
                    + ". Install it again with Sideloadly before then. Don't delete it first, or your music goes with it.")
            }
    }

    /// Once a day at most.
    private func check() {
        let now = Date()
        guard isOn, let expiry = Renewal.expiry, Renewal.isSoon(expiry, now: now),
              now.timeIntervalSince1970 - lastShown > 20 * 3600 else { return }
        lastShown = now.timeIntervalSince1970
        isShown = true
    }
}

/// The part of Settings about renewing.
struct RenewalSection: View {
    @AppStorage(Renewal.key) private var isOn = true
    @State private var isBlocked = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let expiry = Renewal.expiry {
            Section {
                LabeledContent("Works until", value: Renewal.text(expiry))
                Toggle("Remind me to renew", isOn: $isOn)
                    .onChange(of: isOn) { update() }
                if isOn, isBlocked {
                    Button("Allow notifications for Muzik") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                }
            } header: {
                Text("Sideloadly")
            } footer: {
                Text("Install Muzik again with Sideloadly before this date, over the top of this one. Your music and settings stay. "
                    + "Open Muzik once afterwards, so the reminders move to the new date.")
            }
            .task { isBlocked = await !Renewal.schedule() }
        }
    }

    private func update() {
        Task { isBlocked = await !Renewal.schedule() }
    }
}
