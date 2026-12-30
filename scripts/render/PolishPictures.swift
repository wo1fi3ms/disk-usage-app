import AppKit
import BrowseCore
import SwiftUI

/// Klavye odağı, sağ tık işareti ve "Renk Olmadan Ayırt Et" resimleri
/// Pictures of the keyboard focus, the mark of a right click and "Differentiate Without Colour"
@MainActor
func polishPictures() -> [Picture] {
    let tree = Sample.tree
    let size = CGSize(width: 980, height: 700)
    func result(_ select: @escaping @MainActor (BrowserModel) -> Void = { _ in }) -> AnyView {
        browse {
            openBoth($0)
            select($0)
        }
    }
    func down(_ view: NSView) {
        let characters = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 125)!
        view.window?.makeFirstResponder(view)
        view.keyDown(with: event)
    }
    var pictures = [
        Picture(
            name: "polish-focus-list", size: size, view: { result() },
            prepare: { root in
                if let outline = find(NSOutlineView.self, in: root) {
                    down(outline)
                }
            }),
        Picture(
            name: "polish-list-scrolled", size: CGSize(width: 900, height: 520),
            view: { result() },
            prepare: { root in
                if let outline = find(NSOutlineView.self, in: root) {
                    outline.scrollRowToVisible(outline.numberOfRows - 1)
                }
            }),
    ]
    for kind in ChartKind.allCases {
        func chartView(_ select: @escaping @MainActor (BrowserModel) -> Void = { _ in })
            -> AnyView
        {
            AnyView(result(select).environment(\.chartKindOverride, kind))
        }
        pictures += [
            Picture(
                name: "polish-focus-chart-\(kind.rawValue)", size: size, view: { chartView() },
                prepare: { root in
                    if let chart = find(ChartView.self, in: root) {
                        down(chart)
                        down(chart)
                    }
                }),
            Picture(
                name: "polish-menu-mark-\(kind.rawValue)", size: size,
                view: { chartView { $0.select(.item(tree.node("Film Archive"))) } },
                prepare: { root in
                    guard let chart = find(ChartView.self, in: root), let scene = chart.scene,
                        let window = chart.window,
                        let index = scene.elements.indices.last(where: {
                            scene.elements[$0].level == 1
                        }),
                        let click = NSEvent.mouseEvent(
                            with: .rightMouseDown,
                            location: chart.convert(chart.point(of: index), to: nil),
                            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    else {
                        print("no chart to mark")
                        return
                    }
                    _ = chart.menu(for: click)
                }),
            Picture(
                name: "polish-differentiate-\(kind.rawValue)", size: size,
                view: { chartView { $0.select(.item(tree.node("Workshop"))) } },
                options: DisplayOptions(differentiateWithoutColour: true)),
        ]
    }
    return pictures
}
