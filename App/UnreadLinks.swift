import BrowseCore
import ScanCore
import SwiftUI

/// Okunamayan bir satırın ayrıntısından listeye ve rehbere / From the detail of an unread row to
/// the list and the guide
struct UnreadDetailLinks: View {
    let states: [ItemState]
    let path: String
    @Environment(\.unreadContext) private var context

    var body: some View {
        if states.contains(.privacyDenied) {
            Button("How to Allow Access…", action: context.showGuide)
        }
        if states.contains(where: Self.unread.contains), isListed {
            Button("Show Unread Folders", action: context.showList)
        }
    }

    /// Bu satır ya da altındaki bir klasör listede mi
    /// Whether this row, or a folder below it, is in the list
    private var isListed: Bool {
        let below = path.hasSuffix("/") ? path : path + "/"
        return context.unread.reasons.contains { reason in
            context.unread.entries(of: reason).contains {
                $0.path == path || $0.path.hasPrefix(below)
            }
        }
    }

    private static let unread: Set<ItemState> = [
        .privacyDenied, .permissionDenied, .readFailed, .partlyRead,
    ]
}

/// "Taramada görülemeyen" satırının olası nedenleri / The likely reasons of the "not seen" line
struct UnreadNotSeenReasons: View {
    let use: DiskUse
    @Environment(\.unreadContext) private var context

    var body: some View {
        if case .notSeen(let bytes, let isAtLeast) = use.unseen, bytes > 0 || isAtLeast {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(
                    NotSeenReason.likely(unread: context.unread, usedChange: use.usedChange),
                    id: \.self
                ) { reason in
                    Text(verbatim: "• " + Texts.keyed(reason.labelKey))
                }
                if isAtLeast {
                    Text(Texts.keyed(NotSeenReason.atLeastKey))
                        .padding(.top, 2)
                }
                if context.unread.count > 0 {
                    Button("Show Unread Folders", action: context.showList)
                        .padding(.top, 4)
                }
                if context.unread.has(.privacy) {
                    Button("How to Allow Access…", action: context.showGuide)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
