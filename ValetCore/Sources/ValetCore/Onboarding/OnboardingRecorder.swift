import Foundation

/// Saves onboarding answers as a setting (for code to read) and a memory fact (for Claude to read).
/// The two are written in one transaction, so a failed write leaves both as they were.
/// The stores must share one database.
public struct OnboardingRecorder: Sendable {
    private let settings: SettingsStore
    private let memory: MemoryStore

    public init(settings: SettingsStore, memory: MemoryStore) {
        // One transaction can only cover both writes if both stores use the same database.
        precondition(settings.database.queue === memory.database.queue, "settings and memory must share a database")
        self.settings = settings
        self.memory = memory
    }

    /// Saves the answer. An empty selection, or one with no valid choice, clears the answer like `skip`.
    /// Unknown ids and repeats are dropped; a single-answer question keeps its first id.
    public func record(_ question: OnboardingQuestion, choiceIDs: [String]) throws {
        let ids = Self.normalized(choiceIDs, for: question)
        guard let fact = question.factText(for: ids) else {
            try skip(question)
            return
        }
        try settings.database.queue.write { db in
            try SettingsStore.set(settingKey(question), ids.joined(separator: ","), in: db)
            try memory.upsert(
                key: factKey(question), text: fact, category: question.category, source: .onboarding, in: db)
        }
    }

    public func skip(_ question: OnboardingQuestion) throws {
        try settings.database.queue.write { db in
            try SettingsStore.set(settingKey(question), nil, in: db)
            try memory.remove(key: factKey(question), in: db)
        }
    }

    public func savedChoiceIDs(for question: OnboardingQuestion) throws -> [String] {
        guard let value = try settings.string(settingKey(question)), !value.isEmpty else { return [] }
        return value.components(separatedBy: ",")
    }

    private static func normalized(_ choiceIDs: [String], for question: OnboardingQuestion) -> [String] {
        let known = Set(question.choices.map(\.id))
        var seen: Set<String> = []
        let ids = choiceIDs.filter { known.contains($0) && seen.insert($0).inserted }
        guard question.allowsMany else { return Array(ids.prefix(1)) }
        return ids
    }

    private func settingKey(_ question: OnboardingQuestion) -> String { "answer.\(question.id)" }
    private func factKey(_ question: OnboardingQuestion) -> String { "onboarding.\(question.id)" }
}
