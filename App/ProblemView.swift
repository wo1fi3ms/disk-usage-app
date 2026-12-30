import BrowseCore
import SwiftUI

/// Hata ve boş durumlar: ne olduğu, ne yapılacağı ve onu yapan düğmeler
/// Errors and empty states: what happened, what to do, and the buttons that do it
struct ProblemView: View {
    let problem: Problem
    let retry: (() -> Void)?
    let backToResult: (() -> Void)?
    let chooseFolder: () -> Void
    let backToStart: () -> Void
    var showGuide: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(Texts.keyed(problem.titleKey))
                .font(.title3.weight(.medium))
                .accessibilityAddTraits(.isHeader)
            Text(Texts.keyed(problem.adviceKey))
                .foregroundStyle(.secondary)
            if let code = problem.errorCode {
                Text("Error \(Int(code))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if problem == .privacyDenied, let showGuide {
                Button("How to Allow Access…", action: showGuide)
                    .padding(.top, 6)
            }
            HStack(spacing: 8) {
                // Escape bir adım geri gider / Escape goes one step back
                if let backToResult {
                    Button("Back to Result", action: backToResult)
                        .keyboardShortcut(.cancelAction)
                    Button("Back to Start", action: backToStart)
                } else {
                    Button("Back to Start", action: backToStart)
                        .keyboardShortcut(.cancelAction)
                }
                if let retry {
                    Button("Try Again", action: retry)
                        .keyboardShortcut("r")
                }
                Button("Choose Folder…", action: chooseFolder)
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.primaryButton.color)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 10)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var symbol: String {
        switch problem {
        case .emptyFolder: "folder"
        case .permissionDenied, .privacyDenied, .unreadable: "lock"
        case .notDownloaded: "icloud"
        case .diskEjected: "eject"
        case .diskRenamed: "externaldrive.badge.questionmark"
        case .networkVolume: "network"
        case .stuckWorkers: "hourglass"
        case .notAFolder, .folderGone, .cannotOpen: "questionmark.folder"
        case .memoryLimit, .downloadsNotOff, .scanFailed: "exclamationmark.triangle"
        }
    }
}
