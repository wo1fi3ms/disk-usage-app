import AppKit
import BrowseCore
import ScanCore
import SwiftUI

/// Grafiğin paneldeki yeri hakkında bildikleri / What a chart knows about its place
struct ChartPlace {
    /// Panelin genişliği ve görünen yüksekliği / The width and visible height of the panel
    var size = CGSize(width: ChartPanel.minimumWidth, height: 600)
    var reveal: @MainActor (NodeID) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var chartPlace = ChartPlace()
    /// Grafiğin menüsünün ve VoiceOver eyleminin taşıma komutu
    /// The move command of the chart's menu and VoiceOver action
    @Entry var chartTrash = TrashCommand()
    /// Saklanan seçim yerine; resimler için / In place of the stored choice, for the pictures
    @Entry var chartKindOverride: ChartKind?
}

/// Ayrıntı panelinin başındaki bölüm: görünüm seçici, grafik ve altındaki açıklama
/// The top of the detail panel: the view picker, the chart and the line below it
struct ChartSection: View {
    @Environment(BrowserModel.self) private var browser: BrowserModel?
    @Environment(\.chartPlace) private var place
    @Environment(\.chartKindOverride) private var override
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @AppStorage(ChartKind.storageKey) private var stored: String?
    @State private var cache = ChartSceneCache()

    var body: some View {
        if let browser {
            let kind = override ?? ChartKind(stored: stored)
            // Panelin 14 puanlık boşluğunun 10'u kalır / 10 of the panel's 14 points stay
            let fitted = ChartPanel.layout(
                kind, width: place.size.width - 20, panelHeight: place.size.height)
            let scene = cache.scene(
                kind, of: browser, size: fitted.size, text: ChartStyle.text,
                otherDataName: Texts.keyed(ItemState.otherSystemData.shortKey))
            VStack(spacing: 8) {
                ChartKindSwitch(kind: kind) { stored = $0.rawValue }
                    .fixedSize()
                ChartCanvas(
                    browser: browser, scene: scene, scale: fitted.scale,
                    framed: scene.framedIndex(in: browser), reveal: place.reveal
                )
                .frame(
                    width: scene.size.width * fitted.scale + 2 * ChartPanel.margin,
                    height: scene.size.height * fitted.scale + 2 * ChartPanel.margin)
                caption(scene)
                Divider()
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, -4)
        }
    }

    /// Uzun ad ortadan kısaltılır; tamamı hemen alttaki özettedir
    /// A long name is shortened in the middle; it is whole in the summary right below
    private static func short(_ name: String) -> String {
        name.count <= 40 ? name : "\(name.prefix(20))…\(name.suffix(19))"
    }

    private func caption(_ scene: ChartScene) -> some View {
        let name = Self.short(scene.folderName)
        return VStack(spacing: 2) {
            if scene.hasLargest,
                differentiate || DisplayOptions.current.differentiateWithoutColour
            {
                Text(
                    "Inside \(name) · blue with a line inside: the largest item and the largest inside it"
                )
            } else if scene.hasLargest {
                Text("Inside \(name) · blue: the largest item and the largest inside it")
            } else {
                Text("Inside \(name)")
            }
            switch scene.note {
            case .empty: Text("This folder is empty")
            case .takesNoSpace: Text("Nothing here takes space on disk.")
            case .state(let state): Text(Texts.keyed(state.explanationKey))
            case nil: EmptyView()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Görünüm seçici. `AppKit`, çünkü `SwiftUI`'nin parçalı seçicisi macOS'ta simgeyle adı birlikte
/// göstermez.
///
/// The view switch. `AppKit`, as `SwiftUI`'s segmented picker shows no icon beside a title on
/// macOS.
private struct ChartKindSwitch: NSViewRepresentable {
    let kind: ChartKind
    let choose: (ChartKind) -> Void

    final class Coordinator: NSObject {
        var choose: (ChartKind) -> Void = { _ in }

        @MainActor @objc func changed(_ control: NSSegmentedControl) {
            guard ChartKind.allCases.indices.contains(control.selectedSegment) else {
                return
            }
            choose(ChartKind.allCases[control.selectedSegment])
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = ChartKind.allCases.count
        control.trackingMode = .selectOne
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed)
        for (segment, kind) in ChartKind.allCases.enumerated() {
            let (title, symbol) =
                switch kind {
                case .nodes: (String(localized: "Nodes"), "point.3.connected.trianglepath.dotted")
                case .ring: (String(localized: "Ring"), "chart.pie")
                }
            control.setLabel(title, forSegment: segment)
            control.setImage(
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                forSegment: segment)
            control.setImageScaling(.scaleProportionallyDown, forSegment: segment)
        }
        // Erişilebilirlik öğesi denetim değil hücresidir; ad ona da verilir
        // The accessibility element is the cell and not the control; it gets the name too
        control.setAccessibilityLabel(String(localized: "View"))
        control.cell?.setAccessibilityLabel(String(localized: "View"))
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.choose = choose
        control.selectedSegment = ChartKind.allCases.firstIndex(of: kind) ?? 0
    }
}
