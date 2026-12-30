import AppKit

/// VoiceOver duyurusu; testler yerine bir liste koyar
/// A VoiceOver announcement; tests put a list in its place
enum Announcer {
    @MainActor static var say: (String) -> Void = { text in
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }
}
