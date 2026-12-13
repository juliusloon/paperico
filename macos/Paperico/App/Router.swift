import SwiftUI

enum WorkspaceMenuSection: Equatable { case pages, directory }

@MainActor
@Observable
final class WorkspaceChrome {
    var menuSection: WorkspaceMenuSection?
    var compactSidebarExpanded = false
    var readerCanToggleMargin = false
    var readerOutlineVisible = false
    var readerToggleMarginRequest = 0
    var readerInspectorOverlayVisible = false
    var readerChemistryEvidence: [ReaderEvidence] = []

    func dismissMenu() { menuSection = nil }

    func toggleMenu(_ next: WorkspaceMenuSection) {
        menuSection = menuSection == next ? nil : next
    }

    func requestToggleReaderMargin() {
        readerToggleMarginRequest += 1
    }

    func resetReaderState() {
        readerCanToggleMargin = false
        readerOutlineVisible = false
        readerInspectorOverlayVisible = false
        readerChemistryEvidence = []
        if menuSection == .directory { menuSection = nil }
    }
}

/// Mirrors react-router routes: /, /library, /paper/:id, /settings, /methods.
@MainActor
@Observable
final class Router {
    enum Page: Hashable {
        case library
        case methods
        case relations
        case reactions
        case settings
        case reader(paperId: String)
    }

    enum Inspector: String, CaseIterable {
        case overview = "概览", molecules = "分子", reactions = "反应"
    }
    struct Destination {
        var tab: Inspector
        var document: String? = nil
        var item: String? = nil
        var showConversation = false
    }
    var page: Page = .library
    // A library lens retains the collection, scroll position and filters of its parent.
    var workspace: Page {
        switch page {
        case .relations, .reactions: .library
        default: page
        }
    }
    /// Root view identity keeps LibraryPage alive across .library / .relations / .reactions.
    var viewIdentity: String {
        switch page {
        case .library, .relations, .reactions: "library-desk"
        case .methods: "methods"
        case .settings: "settings"
        case .reader(let id): "reader-\(id)"
        }
    }
    var sidebarCollapsed = false
    let chrome = WorkspaceChrome()
    var returnPage: Page = .library
    var inspector = Destination(tab: .overview)
    var relationFocus: String?
    var relationMode = "graph"
    var relationKind = "all"
    var relationSearch = ""
    var reactionSearch = ""
    var reactionTypeFilter = "all"
    var reactionViewMode = "reactions"
    var librarySearch = ""
    var libraryDomain = ""
    var libraryStatus = "all"
    var librarySort = "recent"
    var libraryPosition: String?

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
        chrome.compactSidebarExpanded = false
        chrome.dismissMenu()
        if case .reader = page {
            switch self.page {
            case .reader: break
            default: returnPage = self.page
            }
            if page != self.page {
                inspector = Destination(tab: .overview)
                chrome.readerInspectorOverlayVisible = false
                chrome.readerChemistryEvidence = []
            }
        } else {
            chrome.resetReaderState()
        }
        libraryManagement = nil
        self.page = page
    }

    /// GlobalWorkspaceMenu offers a shortcut to the last opened paper (paperico:last-paper).
    var lastPaperId: String? {
        get { LocalPrefs.lastPaperId }
        set { LocalPrefs.lastPaperId = newValue }
    }
}
