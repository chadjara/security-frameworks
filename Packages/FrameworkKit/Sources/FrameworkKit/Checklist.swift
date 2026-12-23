import Foundation

/// Where a checklist item comes from.
public enum ChecklistKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// A suggested next step written for this app.
    case step
    /// A step the user added.
    case custom
    /// One of NIST's assessment objectives (SP 800-53A, SP 800-171A).
    case check
    /// A CSF 2.0 implementation example. Examples are optional, so they never count toward progress.
    case example

    public var countsTowardProgress: Bool { self != .example }
}

/// One line of a requirement's checklist, with the user's progress applied.
public struct ChecklistItem: Sendable, Hashable, Identifiable {
    /// Stable within a requirement, for example `step:1`, `check:b[02]`, or `custom:<UUID>`.
    public let id: String
    public let kind: ChecklistKind
    /// NIST's label, when there is one.
    public let label: String?
    /// May contain `{{param:ID}}` tokens; see `ParameterText`.
    public let text: String
    public let isDone: Bool
}

/// What the user recorded for one checklist item. Only items the user has touched have a mark.
public struct ChecklistMark: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var isDone: Bool
    /// The text of a step the user added.
    public var text: String?
    /// A deleted custom step is kept as a marker so that merging an older copy does not bring it back.
    public var isRemoved: Bool
    public var addedAt: Date?
    public var updatedAt: Date

    public init(id: String, isDone: Bool, text: String? = nil, isRemoved: Bool = false, addedAt: Date? = nil,
                updatedAt: Date) {
        self.id = id
        self.isDone = isDone
        self.text = text
        self.isRemoved = isRemoved
        self.addedAt = addedAt
        self.updatedAt = updatedAt
    }
}

/// Checklist progress for one requirement. Each item carries its own time stamp, so two people can
/// work through the same requirement and merge without losing each other's progress.
public struct ChecklistMarks: Sendable, Hashable {
    static let customPrefix = "custom:"

    private var byID: [String: ChecklistMark] = [:]

    public init() {}

    public init(_ marks: [ChecklistMark]) { merge(marks) }

    /// Unreadable data is treated as no progress.
    public init(data: Data?) {
        self.init(data.flatMap { try? JSONDecoder().decode([ChecklistMark].self, from: $0) } ?? [])
    }

    public var isEmpty: Bool { byID.isEmpty }

    /// Sorted by ID, so equal progress always encodes the same way.
    public var all: [ChecklistMark] { byID.values.sorted { $0.id < $1.id } }

    /// `nil` when nothing has been recorded.
    public var encoded: Data? {
        guard !isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(all)
    }

    public var lastUpdated: Date? { byID.values.map(\.updatedAt).max() }

    public func isDone(_ id: String) -> Bool { byID[id]?.isDone ?? false }

    /// Steps the user added, oldest first.
    var customSteps: [ChecklistMark] {
        byID.values.filter { $0.id.hasPrefix(Self.customPrefix) && !$0.isRemoved && $0.text != nil }
            .sorted { ($0.addedAt ?? .distantPast, $0.id) < ($1.addedAt ?? .distantPast, $1.id) }
    }

    public mutating func setDone(_ id: String, _ done: Bool, now: Date = Date()) {
        if var mark = byID[id] {
            guard mark.isDone != done, !mark.isRemoved else { return }
            mark.isDone = done
            mark.updatedAt = now
            byID[id] = mark
        } else if done {
            byID[id] = ChecklistMark(id: id, isDone: true, updatedAt: now)
        }
    }

    /// Adds a step and returns its ID, or `nil` if the text is blank.
    @discardableResult
    public mutating func addStep(_ text: String, uuid: UUID = UUID(), now: Date = Date()) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let id = Self.customPrefix + uuid.uuidString
        byID[id] = ChecklistMark(id: id, isDone: false, text: trimmed, addedAt: now, updatedAt: now)
        return id
    }

    public mutating func removeStep(_ id: String, now: Date = Date()) {
        guard id.hasPrefix(Self.customPrefix), let mark = byID[id], !mark.isRemoved else { return }
        byID[id] = ChecklistMark(id: id, isDone: false, isRemoved: true, addedAt: mark.addedAt, updatedAt: now)
    }

    /// Keeps the newest mark for each item. Returns how many items changed.
    @discardableResult
    public mutating func merge(_ incoming: [ChecklistMark]) -> Int {
        var changed = 0
        for mark in incoming {
            if let local = byID[mark.id], local.updatedAt >= mark.updatedAt { continue }
            byID[mark.id] = mark
            changed += 1
        }
        return changed
    }
}

public struct ChecklistProgress: Sendable, Hashable {
    public let done: Int
    public let total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }

    init(_ items: [ChecklistItem]) {
        self.init(done: items.filter(\.isDone).count, total: items.count)
    }

    public var isComplete: Bool { total > 0 && done == total }
    public var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
}

/// Everything there is to work through for one requirement.
public struct Checklist: Sendable, Hashable {
    /// Suggested steps, then steps the user added.
    public let steps: [ChecklistItem]
    /// NIST's assessment objectives. Empty for CSF, which has none.
    public let checks: [ChecklistItem]
    /// CSF implementation examples.
    public let examples: [ChecklistItem]

    public init(_ requirement: Requirement, marks: ChecklistMarks = ChecklistMarks()) {
        func item(_ id: String, _ kind: ChecklistKind, _ label: String?, _ text: String) -> ChecklistItem {
            ChecklistItem(id: id, kind: kind, label: label, text: text, isDone: marks.isDone(id))
        }
        func nist(_ items: [TextItem], _ kind: ChecklistKind) -> [ChecklistItem] {
            items.flatMap(\.flattened).filter { $0.text != nil }.enumerated().map { index, entry in
                item("\(kind.rawValue):\(entry.label ?? "#\(index + 1)")", kind, entry.label,
                     Self.readable(entry.text ?? ""))
            }
        }
        steps = (requirement.editorial?.nextSteps ?? []).enumerated().map { index, text in
            item("step:\(index + 1)", .step, nil, text)
        } + marks.customSteps.map { item($0.id, .custom, nil, $0.text ?? "") }
        checks = nist(requirement.objectives, .check)
        examples = nist(requirement.examples, .example)
    }

    /// Every item, in the order shown.
    public var all: [ChecklistItem] { steps + checks + examples }

    /// Items that count toward progress: everything except optional examples.
    public var counted: [ChecklistItem] { steps + checks }

    public var progress: ChecklistProgress { ChecklistProgress(counted) }
    public var stepProgress: ChecklistProgress { ChecklistProgress(steps) }
    public var checkProgress: ChecklistProgress { ChecklistProgress(checks) }

    /// The next thing to do: the first open step, then the first open check.
    public var nextOpen: ChecklistItem? { counted.first { !$0.isDone } }

    /// Whether the work recorded here supports calling the requirement implemented. NIST's checks
    /// decide when there are any; otherwise every step has to be done.
    public var supportsImplemented: Bool { checks.isEmpty ? stepProgress.isComplete : checkProgress.isComplete }

    /// NIST writes objectives as lowercase clauses that end in a semicolon ("account creation is
    /// audited;"). Shown as sentences.
    static func readable(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["; and", "; or", ";", ":", "."] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        guard !text.isEmpty else { return raw }
        return text.sentenceCased + "."
    }
}

extension String {
    /// Uppercases the first letter and leaves the rest alone, so acronyms survive.
    public var sentenceCased: String { prefix(1).uppercased() + dropFirst() }
}

extension Requirement {
    public func checklist(_ marks: ChecklistMarks = ChecklistMarks()) -> Checklist { Checklist(self, marks: marks) }

    /// Things that could show this requirement is in place: NIST's own list where it publishes one,
    /// otherwise the list written for this app.
    public var evidenceIdeas: [String] {
        (evidenceExamples.isEmpty ? editorial?.evidence ?? [] : evidenceExamples).map(\.sentenceCased)
    }

    /// Whether `evidenceIdeas` comes from NIST.
    public var evidenceIdeasAreFromNIST: Bool { !evidenceExamples.isEmpty }

    /// Who an assessor would talk to about this requirement, according to NIST.
    public var peopleToAsk: [String] { interviewExamples.map(\.sentenceCased) }
}
