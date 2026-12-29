import SwiftUI

@main
struct DiskUsageApp: App {
    var body: some Scene {
        // Ürün adı çevrilmez, tek yerden gelir (Config/App.xcconfig)
        // The product name is not translated and comes from one place (Config/App.xcconfig)
        Window(Text(verbatim: Self.displayName), id: "main") {
            ContentView()
        }
        .defaultSize(width: 720, height: 480)
    }

    private static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
    }
}
