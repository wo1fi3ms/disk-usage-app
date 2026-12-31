import BrowseCore
import Foundation
import ScanCore
import SwiftUI

/// İzin rehberinin ve okunamayanlar listesinin resimleri; veriler uydurmadır
/// The pictures of the access guide and the unread list; the data is made up
@MainActor
func permissionPictures() -> [Picture] {
    let opener = SettingsOpener { _ in false }
    let versions = [("before-27-3", 27, 2), ("from-27-3", 27, 3)].map {
        name, major, minor in
        (
            name,
            PermissionGuide(
                version: OperatingSystemVersion(
                    majorVersion: major, minorVersion: minor, patchVersion: 0))
        )
    }
    var result: [Picture] = []
    for (name, guide) in versions {
        for opened in [false, true] {
            result.append(
                Picture(
                    name: "permission-intro-\(name)\(opened ? "-opened" : "")",
                    size: CGSize(width: 900, height: opened ? 620 : 600)
                ) {
                    AnyView(
                        PermissionIntroView(
                            guide: guide, opener: opener, didOpen: {}, scan: {}, back: {},
                            opened: opened))
                })
        }
        result.append(
            Picture(name: "permission-sheet-\(name)", size: CGSize(width: 540, height: 480)) {
                AnyView(
                    PermissionGuideSheet(
                        guide: guide, opener: opener, didOpen: {}, rescan: {}, close: {}))
            })
    }
    result.append(
        Picture(name: "unread-list", size: CGSize(width: 980, height: 700)) {
            browse {
                openBoth($0)
                $0.isUnreadListShown = true
            }
        })
    result.append(
        Picture(name: "unread-list-selected", size: CGSize(width: 900, height: 520)) {
            browse {
                $0.isUnreadListShown = true
                $0.reveal(Sample.tree.node("Workshop", "Locked notes"))
            }
        })
    result.append(
        Picture(name: "unread-not-seen", size: CGSize(width: 980, height: 940)) {
            browse { openBoth($0) }
        })
    result.append(
        Picture(name: "unread-detail-row", size: CGSize(width: 980, height: 760)) {
            browse {
                $0.reveal(Sample.tree.node("Workshop", "Build caches", "private cache"))
            }
        })
    result.append(
        Picture(name: "permission-problem", size: CGSize(width: 900, height: 520)) {
            AnyView(
                ProblemView(
                    problem: .privacyDenied, retry: {}, backToResult: nil, chooseFolder: {},
                    backToStart: {}, showGuide: {}))
        })
    return result
}
