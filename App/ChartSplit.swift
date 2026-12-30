import AppKit
import BrowseCore
import ScanCore
import SwiftUI

/// Liste ile ayrıntı paneli ve aralarında sürüklenen ayırıcı. Panel pencereyle büyür; kullanıcı
/// ayırıcıyı sürükleyince o genişlik saklanır, çift tıklayınca unutulur.
///
/// The list and the detail panel with a divider to drag between them. The panel grows with the
/// window; a width the user dragged to is kept, and forgotten on a double click.
struct ChartSplit<Leading: View, Panel: View>: View {
    let browser: BrowserModel
    let reveal: @MainActor (NodeID) -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let panel: () -> Panel

    /// 0: sürüklenmedi / 0: not dragged
    @AppStorage("detailPanelWidth") private var chosen = 0.0

    var body: some View {
        GeometryReader { proxy in
            // Listeye kalan en az genişlik ayırıcıdan sonradır
            // The least width of the list is what is left after the divider
            let available = proxy.size.width - ChartDividerView.width
            let width = ChartPanel.width(available: available, chosen: chosen)
            HStack(spacing: 0) {
                leading()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ChartDivider(width: width) { wanted in
                    chosen =
                        wanted.map { ChartPanel.width(available: available, chosen: $0) }
                        ?? 0
                }
                .frame(width: ChartDividerView.width)
                panel()
                    .environment(browser)
                    .environment(
                        \.chartPlace,
                        ChartPlace(
                            size: CGSize(width: width, height: proxy.size.height), reveal: reveal)
                    )
                    .frame(width: width)
            }
            // Menüden genişletme ve daraltma / Widening and narrowing from the menu
            .onChange(of: browser.panelRequest) { _, request in
                guard let request else {
                    return
                }
                chosen =
                    switch request.change {
                    case .wider: ChartPanel.width(available: available, chosen: width + 48)
                    case .narrower: ChartPanel.width(available: available, chosen: width - 48)
                    case .automatic: 0
                    }
            }
        }
    }
}

/// Ayırıcı; `AppKit`, çünkü altındaki liste de `AppKit`'tir
/// The divider; `AppKit`, as the list beside it is
private struct ChartDivider: NSViewRepresentable {
    let width: Double
    /// `nil`: kendiliğinden genişliğe dön / `nil`: back to the automatic width
    let resize: (Double?) -> Void

    func makeNSView(context: Context) -> ChartDividerView {
        ChartDividerView()
    }

    func updateNSView(_ view: ChartDividerView, context: Context) {
        view.panelWidth = width
        view.resize = resize
    }
}

final class ChartDividerView: NSView {
    static let width: CGFloat = 7
    /// Klavye ve VoiceOver adımı / The step of the keyboard and VoiceOver
    private static let step = 24.0

    var panelWidth = 0.0
    var resize: (Double?) -> Void = { _ in }
    private var start: (x: CGFloat, width: Double)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .columnResize)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            resize(nil)
            start = nil
            return
        }
        start = (event.locationInWindow.x, panelWidth)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else {
            return
        }
        // Sola sürüklemek paneli genişletir / Dragging left widens the panel
        resize(start.width + Double(start.x - event.locationInWindow.x))
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }

    override func accessibilityLabel() -> String? {
        String(localized: "Width of the detail panel")
    }

    override func accessibilityValue() -> Any? {
        Int(panelWidth.rounded())
    }

    override func accessibilityPerformIncrement() -> Bool {
        resize(panelWidth + Self.step)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        resize(panelWidth - Self.step)
        return true
    }
}
