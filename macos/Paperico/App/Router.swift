import SwiftUI

/// Mirrors react-router routes: /, /library, /paper/:id, /settings, /methods.
@MainActor
@Observable
final class Router {
    enum Page: Hashable {
        case home
        case library
        case methods
        case relations
        case experiments
        case settings
        case reader(paperId: String)
    }

    enum Inspector: String, CaseIterable {
        case overview = "概览", molecules = "分子", experiments = "实验"
    }
    struct Destination {
        var tab: Inspector
        var document: String? = nil
        var item: String? = nil
        var showConversation = false
    }
    var page: Page = .home
    // A library lens retains the collection, scroll position and filters of its parent.
    var workspace: Page {
        switch page {
        case .relations, .experiments: .library
        default: page
        }
    }
    var returnPage: Page = .library
    var inspector = Destination(tab: .overview)
    var relationFocus: String?
    var relationMode = "graph"
    var relationKind = "all"
    var relationSearch = ""
    var experimentSearch = ""
    var librarySearch = ""
    var libraryDomain = ""
    var libraryStatus = "all"
    var librarySort = "recent"
    var comparison: [String] = []
    var comparing = false
    var libraryPosition: String?
    var recentPosition: String?

    func openPaper(_ id: String, in tab: Inspector, document: String? = nil, item: String? = nil, showConversation: Bool = false) {
        go(.reader(paperId: id))
        if page == .reader(paperId: id) {
            inspector = Destination(tab: tab, document: document, item: item, showConversation: showConversation)
        }
    }
    func explore(_ id: String) {
        go(.relations)
        if page == .relations {
            relationFocus = id
            relationMode = "graph"
            relationKind = "all"
            relationSearch = ""
        }
    }

    var pendingCitationSource: ChatSourceRef?
    var citationReturnPaperId: String?
    var libraryManagement: LibraryManagementSheet.Section?

    @ObservationIgnored var navigationGuard: ((Page) -> Bool)?
    func go(_ page: Page) {
        guard navigationGuard?(page) ?? true else { return }
        goWithoutGuard(page)
    }
    func goWithoutGuard(_ page: Page) {
        if case .reader = page {
            switch self.page {
            case .reader: break
            default: returnPage = self.page
            }
            if page != self.page { inspector = Destination(tab: .overview) }
        }
        libraryManagement = nil
        self.page = page
    }

    /// WorkspaceNav offers a shortcut to the last opened paper (paperico:last-paper).
    var lastPaperId: String? {
        get { LocalPrefs.lastPaperId }
        set { LocalPrefs.lastPaperId = newValue }
    }
}
