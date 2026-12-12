import Foundation

enum ReaderAction: String, CaseIterable, Codable {
    case outline, inspector, document, language
    var title: String {
        switch self {
        case .outline: "展开或收起论文逻辑链"
        case .inspector: "展开或收起论文信息与问答"
        case .document: "切换文本与 PDF 阅读"
        case .language: "切换双语与原文阅读"
        }
    }
    var defaultKey: ReaderKey {
        switch self {
        case .outline: ReaderKey("L")
        case .inspector: ReaderKey("R")
        case .document: ReaderKey("2")
        case .language: ReaderKey("1")
        }
    }
}

struct ReaderKey: Equatable, Hashable, Codable {
    let key: String
    let option: Bool
    let control: Bool
    let command: Bool
    let shift: Bool

    init(_ key: String, option: Bool = true, control: Bool = false, command: Bool = false, shift: Bool = false) {
        self.key = key.uppercased()
        self.option = option
        self.control = control
        self.command = command
        self.shift = shift
    }

    var label: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }

    var valid: Bool {
        guard key.count == 1, "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".contains(key),
              option || control || command else { return false }
        // Keep native editing, navigation and workspace shortcuts available.
        if command && !option && !control && "12345ACFHMNOQSTVWXYZ".contains(key) { return false }
        return true
    }
}

struct ReaderShortcuts {
    static let storageKey = "paperico:reader-shortcuts"
    private var custom: [ReaderAction: ReaderKey] = [:]

    init(data: Data = Data()) {
        guard let decoded = try? JSONDecoder().decode([ReaderAction: ReaderKey].self, from: data) else { return }
        let keys = ReaderAction.allCases.map { decoded[$0] ?? $0.defaultKey }
        if keys.allSatisfy(\.valid), Set(keys).count == keys.count { custom = decoded }
    }

    subscript(_ action: ReaderAction) -> ReaderKey { custom[action] ?? action.defaultKey }
    func action(for key: ReaderKey) -> ReaderAction? { ReaderAction.allCases.first { self[$0] == key } }

    mutating func assign(_ key: ReaderKey, to action: ReaderAction) -> Bool {
        guard key.valid, self.action(for: key).map({ $0 == action }) ?? true else { return false }
        custom[action] = key
        return true
    }

    var data: Data { (try? JSONEncoder().encode(custom)) ?? Data() }
}
