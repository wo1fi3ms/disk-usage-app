import AppKit
import BrowseCore
import SwiftUI
import TrashCore

/// Pencerenin yaptırabildikleri; resimler boş işler koyar
/// What the sheet can ask for; the pictures put stand-ins in their place
struct TrashSheetActions {
    var confirm: () -> Void = {}
    var cancel: () -> Void = {}
    var done: () -> Void = {}
    var openTrash: () -> Void = {}
    /// `nil` ise şimdi yapılamaz ve düğmesi gösterilmez / `nil` if it cannot be done now; the
    /// button is then not shown
    var scanAgain: (() -> Void)? = {}
    var reviewAgain: (() -> Void)? = {}
}

/// Pencereye taşıma penceresini bağlar. Ekranların üstündedir: disk çıkarılsa da sonuç kalır.
/// Ties the sheet of a move to the window. It is above the screens: a result stays if the disk
/// is ejected.
struct TrashSheetPresentation: ViewModifier {
    let session: SessionModel
    let openTrash: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: isShown) {
                TrashSheet(phase: session.trash.phase, actions: actions)
                    .interactiveDismissDisabled(session.trash.isMoving)
            }
            // Taşıma sürerken pencere kapatılamaz; sonuç kaybolmasın
            // The window cannot be closed while a move runs, so that the result is not lost
            .windowDismissBehavior(session.trash.blocksQuit ? .disabled : .automatic)
    }

    private var isShown: Binding<Bool> {
        Binding {
            session.trash.isActive
        } set: { isShown in
            if !isShown {
                session.trash.cancel()
                session.trash.dismiss()
            }
        }
    }

    private var actions: TrashSheetActions {
        TrashSheetActions(
            confirm: { session.trash.confirm() },
            cancel: { session.trash.cancel() },
            done: { session.trash.dismiss() },
            openTrash: openTrash,
            scanAgain: session.canFollowUpTrash ? { session.rescanAfterTrash() } : nil,
            reviewAgain: session.canFollowUpTrash ? { session.reviewTrashAgain() } : nil)
    }
}

/// Taşıma penceresi: denetleniyor, onay, taşınıyor, sonuç
/// The sheet of a move: checking, confirmation, moving, result
struct TrashSheet: View {
    let phase: TrashFlow.Phase
    let actions: TrashSheetActions
    /// Taşı düğmesi, onay görünür görünmez basılamaz: biraz önceki düğmeye yapılan ikinci bir
    /// tıklama ya da basılan bir boşluk tuşu onay sayılmasın
    /// The move button cannot be pressed the moment the confirmation appears: a second click
    /// meant for the button that was there, or a Space, is not to count as a confirmation
    var armDelay: Duration = .seconds(1)

    static let width: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .idle:
                EmptyView()
            case .reviewing(let count):
                progress(Text("Checking \(count) items…"))
                HStack {
                    Spacer()
                    Button("Cancel", action: actions.cancel)
                        .keyboardShortcut(.defaultAction)
                }
                .background { escape(actions.cancel) }
            case .confirming(let confirmation):
                ConfirmationContent(
                    confirmation: confirmation, actions: actions, armDelay: armDelay)
            case .moving(let count):
                progress(Text("Moving \(count) items to the Trash…"))
                Text("The app cannot be quit until this ends.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .finished(let result):
                ResultContent(result: result, actions: actions)
            }
        }
        .padding(16)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func progress(_ text: Text) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            text.font(.headline)
        }
    }
}

/// Esc tuşu; düğmenin kendisi görünmez / The Escape key; the button itself is not seen
@MainActor
private func escape(_ action: @escaping () -> Void) -> some View {
    Button("Cancel", action: action)
        .keyboardShortcut(.cancelAction)
        .focusable(false)
        .opacity(0)
        .accessibilityHidden(true)
}

/// Uzun listeler kayar, kısa olanlar kendi boyunda kalır. Kayan listenin altında, aşağıda
/// daha fazlası olduğu yazıyla söylenir: kaydırma çubuğu görünmeyebilir.
///
/// Long lists scroll, short ones keep their own height. Under a list that scrolls, words say
/// that there is more below, as the scroll bar may not be seen.
private struct Scrolling<Content: View>: View {
    var note = Text("Scroll to see the whole list.")
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            VStack(alignment: .leading, spacing: 4) {
                ScrollView { content }
                    .scrollIndicators(.visible)
                note
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxHeight: 300)
    }
}

private struct ItemRow<Detail: View>: View {
    var symbol: String?
    var symbolLabel = ""
    let item: TrashItem
    var trailing: String
    @ViewBuilder var detail: Detail

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .frame(width: 14)
                        .accessibilityLabel(symbolLabel)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: item.location.joined(separator: " › "))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detail
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: trailing)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.vertical, 6)
            .help(item.path)
            .accessibilityElement(children: .combine)
            Divider()
        }
    }
}

private func size(of item: TrashItem) -> String {
    Texts.size(item.size, isLowerBound: item.isLowerBound, isUnknown: item.isSizeUnknown)
}

/// Neden, sayısı ve ilk örnekleriyle / A reason with its count and first examples
private func words(for concern: Concern, about item: TrashItem) -> String {
    let sentence = Texts.phrase(concern.kind.phrase)
    // Tek bulgu öğenin kendisiyse adı yinelenmez
    // With the item itself as the only finding, its name is not repeated
    if concern.count == 1, concern.examples.map(displayName) == [item.name] {
        return sentence
    }
    var examples = concern.examples.map(displayName).joined(separator: ", ")
    if concern.count > concern.examples.count {
        examples += ", …"
    }
    return sentence + " " + String(localized: "Found \(concern.count): \(examples)")
}

private struct ConfirmationContent: View {
    let confirmation: TrashConfirmation
    let actions: TrashSheetActions
    let armDelay: Duration

    private enum Focus { case cancel }
    @FocusState private var focus: Focus?
    /// Onayın göründüğü ve düğmenin açıldığı an, sistemin açık kalma süresiyle
    /// When the confirmation appeared and when the button came on, in system uptime
    @State private var shownAt: TimeInterval = 0
    @State private var armedAt: TimeInterval?

    init(confirmation: TrashConfirmation, actions: TrashSheetActions, armDelay: Duration) {
        self.confirmation = confirmation
        self.actions = actions
        self.armDelay = armDelay
        _armedAt = State(initialValue: armDelay == .zero ? 0 : nil)
    }

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: 16, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            // Aynı pencerede içerik değişir; VoiceOver'a söylenir
            // The content changes within the same sheet; VoiceOver is told
            .onAppear { Announcer.say(spokenQuestion) }
        Scrolling(note: scrollNote) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(confirmation.movable) { entry in
                    ItemRow(item: entry.item, trailing: size(of: entry.item)) {
                        ForEach(entry.concerns, id: \.kind) { concern in
                            warning(words(for: concern, about: entry.item))
                        }
                    }
                }
                if !confirmation.blocked.isEmpty {
                    if !confirmation.movable.isEmpty {
                        Text("These will not be moved:")
                            .fontWeight(.medium)
                            .padding(.top, 10)
                    }
                    ForEach(confirmation.blocked) { entry in
                        ItemRow(
                            symbol: "xmark", symbolLabel: String(localized: "not moved"),
                            item: entry.item, trailing: size(of: entry.item)
                        ) {
                            Text(verbatim: Texts.phrase(entry.phrase))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        if !confirmation.enclosed.isEmpty {
            let names = confirmation.enclosed.prefix(5).map(\.name).joined(separator: ", ")
            Text(
                "\(confirmation.enclosed.count) selected items are inside a selected folder and go with it: \(names)"
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !confirmation.movable.isEmpty {
            facts
        }
        buttons
    }

    /// Taşınmayanlar listenin sonundadır / What is not moved is at the end of the list
    private var scrollNote: Text {
        confirmation.movable.isEmpty || confirmation.blocked.isEmpty
            ? Text("Scroll to see the whole list.")
            : Text("Scroll to see the whole list, including what will not be moved.")
    }

    /// Sorulan, neyin taşınacağını da söyler: VoiceOver imleci başka yerde olabilir
    /// The spoken question also says what would move: the VoiceOver cursor may be elsewhere
    private var spokenQuestion: String {
        let names = confirmation.movable.prefix(3).map(\.item.name)
        let rest = confirmation.movable.count - names.count
        if rest > 0 {
            return
                "\(title) \(names.joined(separator: ", ")) \(String(localized: "and \(rest) more"))"
        }
        return names.isEmpty ? title : "\(title) \(ListFormatter.localizedString(byJoining: names))"
    }

    private var title: String {
        let count = confirmation.movable.count
        return count > 0
            ? String(localized: "Move \(count) items to the Trash?")
            : String(localized: "\(confirmation.blocked.count) items cannot be moved to the Trash")
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 4) {
            let total = Texts.size(
                confirmation.total.bytes, isLowerBound: confirmation.total.isLowerBound,
                isUnknown: false)
            Text("Total \(total).")
                .foregroundStyle(.primary)
            Text("Space is freed only when the Trash is emptied.")
            if confirmation.freedAtLeast > 0 {
                Text("Emptying it then frees at least \(Texts.size(confirmation.freedAtLeast)).")
            } else {
                Text("How much that frees cannot be promised.")
            }
            Text(
                "It can be less than the total where hard links, copies or snapshots hold the same data."
            )
            Text("What is inside folders may have changed since the scan.")
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityLabel(String(localized: "Warning"))
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
        .padding(.top, 2)
    }

    /// Varsayılan düğme İptal'dir. Taşı düğmesinin kısayolu yoktur.
    /// Cancel is the default button. The move button has no shortcut.
    private var buttons: some View {
        HStack {
            Spacer()
            if confirmation.needsRescan, let scanAgain = actions.scanAgain {
                Button("Scan Again", action: scanAgain)
            }
            if confirmation.movable.isEmpty {
                Button("Close", action: actions.cancel)
                    .keyboardShortcut(.defaultAction)
                    .focused($focus, equals: .cancel)
            } else {
                Button("Move to Trash") {
                    // Açma düğmesine çift tıklamanın ikincisi onay sayılmaz
                    // The second click of a double click on the opening button confirms nothing
                    if !isRepeatedClick(NSApp.currentEvent), !isEarly(NSApp.currentEvent) {
                        actions.confirm()
                    }
                }
                .disabled(armedAt == nil)
                Button("Cancel", action: actions.cancel)
                    .keyboardShortcut(.defaultAction)
                    .focused($focus, equals: .cancel)
            }
        }
        .padding(.top, 4)
        .background { escape(actions.cancel) }
        .defaultFocus($focus, .cancel)
        // İçerik açık bir pencerede değişince varsayılan odak uygulanmayabilir
        // The default focus may not be applied when the content changes in an open sheet
        .onAppear {
            focus = .cancel
            shownAt = ProcessInfo.processInfo.systemUptime
        }
        .task {
            try? await Task.sleep(for: armDelay)
            if !Task.isCancelled, armedAt == nil {
                armedAt = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    /// Pencere takılmışken yapılıp sonradan ulaşan tıklama ya da tuş
    /// A click or key made while the window was stalled, arriving only afterwards
    private func isEarly(_ event: NSEvent?) -> Bool {
        let types: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp]
        guard let event, let armedAt, types.contains(event.type) else {
            return false
        }
        return event.timestamp > shownAt && event.timestamp < armedAt
    }

    private func isRepeatedClick(_ event: NSEvent?) -> Bool {
        guard let event, [.leftMouseDown, .leftMouseUp].contains(event.type) else {
            return false
        }
        return event.clickCount > 1
    }
}

private struct ResultContent: View {
    let result: TrashResult
    let actions: TrashSheetActions

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: 16, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .onAppear { Announcer.say(title) }
        Scrolling {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(result.entries) { entry in
                    row(entry)
                }
            }
        }
        if !result.entries(.moved).isEmpty {
            let total = result.movedTotal
            Text(
                "\(Texts.size(total.bytes, isLowerBound: total.isLowerBound, isUnknown: false)) in the Trash"
            )
            .font(.title2.weight(.medium))
            .monospacedDigit()
            .padding(.top, 4)
            Text("No space has been freed yet. To undo, use “Put Back” in Finder.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Çıkış bu yüzden reddedilir; nedeni burada yazar
        // Quitting is refused over this; the reason is written here
        if !result.entries(.unclear).isEmpty {
            Text("Close this result before quitting the app.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if result.needsRescan, actions.scanAgain != nil {
            Text("Scan again to see the disk as it is now.")
                .fixedSize(horizontal: false, vertical: true)
        }
        buttons
    }

    private var title: String {
        let moved = result.entries(.moved).count
        let notMoved = result.entries(.notMoved).count
        let unclear = result.entries(.unclear).count
        var parts: [String] = []
        if moved > 0 {
            parts.append(String(localized: "\(moved) items moved"))
        }
        if notMoved > 0 {
            parts.append(String(localized: "\(notMoved) items not moved"))
        }
        if unclear > 0 {
            parts.append(String(localized: "\(unclear) items to check"))
        }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    private func row(_ entry: TrashResult.Entry) -> some View {
        let symbol: String
        let label: String
        let trailing: String
        switch entry.status {
        case .moved:
            (symbol, label, trailing) = (
                "checkmark", String(localized: "moved"), size(of: entry.item)
            )
        case .notMoved:
            (symbol, label, trailing) = (
                "xmark", String(localized: "not moved"),
                isStillThere(entry.outcome) ? String(localized: "in place") : ""
            )
        case .unclear:
            (symbol, label, trailing) = ("questionmark", String(localized: "to check"), "")
        }
        return ItemRow(
            symbol: symbol, symbolLabel: label, item: entry.item, trailing: trailing
        ) {
            ForEach(entry.phrases, id: \.self) { phrase in
                Text(verbatim: Texts.phrase(phrase))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(entry.newConcerns, id: \.kind) { concern in
                Text(verbatim: words(for: concern, about: entry.item))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Yerinde durduğu bilinen öğe / An item that is known to be where it was
    private func isStillThere(_ outcome: TrashOutcome) -> Bool {
        switch outcome {
        case .notMoved(.failed), .notMoved(.needsConfirmation): true
        case .notMoved(.blocked(let reason)):
            if case .notVerified = reason { false } else { true }
        default: false
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if !result.entries(.moved).isEmpty || !result.entries(.unclear).isEmpty {
                Button("Open Trash", action: actions.openTrash)
            }
            if result.needsRescan, let scanAgain = actions.scanAgain {
                Button("Scan Again", action: scanAgain)
            }
            if !result.toReviewAgain.isEmpty, let reviewAgain = actions.reviewAgain {
                Button("Review Again", action: reviewAgain)
            }
            Button("OK", action: actions.done)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 4)
        .background { escape(actions.done) }
    }
}
