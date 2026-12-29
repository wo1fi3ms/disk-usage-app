import Testing

@testable import FileAccess

/// Panel kurulmaz; AppKit'in varsayılanlarıyla başlayan bir yerine geçen
/// No panel is made; a stand-in that starts with the defaults of AppKit
@MainActor
private final class PanelSettings: FolderPanel {
    var canChooseDirectories = false
    var canChooseFiles = true
    var allowsMultipleSelection = false
    var canDownloadUbiquitousContents = true
    var canResolveUbiquitousConflicts = true
}

@MainActor @Test func thePanelNeitherDownloadsNorResolvesAnything() {
    let panel = PanelSettings()

    OpenPanelLocationAccess.configure(panel)

    #expect(!panel.canDownloadUbiquitousContents)
    #expect(!panel.canResolveUbiquitousConflicts)
    #expect(panel.canChooseDirectories)
    #expect(!panel.canChooseFiles)
    #expect(!panel.allowsMultipleSelection)
}
