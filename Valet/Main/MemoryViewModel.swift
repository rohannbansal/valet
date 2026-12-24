import Foundation
import Observation
import ValetCore

/// A sentence for the user, and the technical reason, which is kept for a tooltip.
struct ErrorLine: Equatable {
    let message: String
    var detail: String?

    init(_ message: String, detail: (any Error)? = nil) {
        self.message = message
        self.detail = detail?.localizedDescription
    }
}

/// What the Memory page shows and changes.
@MainActor
@Observable
final class MemoryViewModel {
    private(set) var facts: [MemoryFact] = []
    var filter: MemoryFilter = .all
    /// Why saving the row being edited failed. Shown in that row.
    private(set) var editError: ErrorLine?
    /// Any other failure (confirm, forget, reset, load): a muted line under the list, never in an edit row.
    /// The facts stay on screen when it is set.
    private(set) var pageError: ErrorLine?

    @ObservationIgnored private let store: MemoryStore?
    /// Changes the setting behind a setup answer together with its fact; nil when settings or memory are missing.
    @ObservationIgnored private let recorder: OnboardingRecorder?
    @ObservationIgnored private let refreshTrustMode: @MainActor () -> Void
    @ObservationIgnored private let answerChanged: @MainActor (String) -> Void

    /// - Parameters:
    ///   - recorder: saves and clears setup answers; nil when settings or memory could not be opened.
    ///   - refreshTrustMode: called after a setup answer changes, so the sidebar and popover follow.
    ///   - answerChanged: called with the question's id after an answer is saved or cleared, so the app follows
    ///     (usage, models, the brief's schedule).
    init(store: MemoryStore?, recorder: OnboardingRecorder? = nil,
         refreshTrustMode: @escaping @MainActor () -> Void = {},
         answerChanged: @escaping @MainActor (String) -> Void = { _ in }) {
        self.store = store
        self.recorder = recorder
        self.refreshTrustMode = refreshTrustMode
        self.answerChanged = answerChanged
    }

    var visibleFacts: [MemoryFact] { filter.visibleFacts(in: facts) }

    var needsConfirmingCount: Int { MemoryFilter.needsConfirmingCount(in: facts) }

    /// Reads every fact again.
    func load() {
        guard let store else {
            pageError = ErrorLine("Valet could not open its memory.")
            return
        }
        do {
            facts = try store.all()
            pageError = nil
        } catch {
            pageError = ErrorLine("Valet could not read its memory.", detail: error)
        }
        // The "Needs confirming" chip disappears at zero, so a filter on it must not stay selected.
        filter = filter.resolved(for: facts)
    }

    func confirm(_ fact: MemoryFact) {
        change { try $0.confirm(id: fact.id) }
    }

    /// Saves the new text. Returns false, and sets `editError`, when it was not saved.
    @discardableResult
    func edit(_ fact: MemoryFact, text: String) -> Bool {
        clearEditError()
        guard let store else {
            editError = ErrorLine("Valet could not open its memory.")
            return false
        }
        do {
            try store.edit(id: fact.id, text: text)
        } catch MemoryError.emptyText {
            editError = ErrorLine("A fact cannot be empty.")
            return false
        } catch {
            editError = ErrorLine("Valet could not save that.", detail: error)
            return false
        }
        load()
        return true
    }

    func forget(_ fact: MemoryFact) {
        change { try $0.delete(id: fact.id) }
    }

    // MARK: Setup answers

    /// The setup question behind a fact; its answer is changed as a choice, not as text.
    func question(for fact: MemoryFact) -> OnboardingQuestion? {
        fact.key.flatMap(OnboardingQuestion.question(forFactKey:))
    }

    /// The choice ids saved for a question, or nil, with `pageError` set, when the editor cannot open.
    func savedChoiceIDs(for question: OnboardingQuestion) -> Set<String>? {
        guard let recorder else {
            pageError = ErrorLine("Valet could not open its settings.")
            return nil
        }
        do {
            let known = Set(question.choices.map(\.id))
            return Set(try recorder.savedChoiceIDs(for: question)).intersection(known)
        } catch {
            pageError = ErrorLine("Valet could not read your earlier answer.", detail: error)
            return nil
        }
    }

    /// Saves the choices as the real setting and its fact. Returns false, and sets `editError`, when not saved.
    @discardableResult
    func saveAnswer(_ question: OnboardingQuestion, choiceIDs: [String]) -> Bool {
        clearEditError()
        return changeAnswer(question, inEditRow: true) { try $0.record(question, choiceIDs: choiceIDs) }
    }

    /// Clears the setting and its fact together.
    func resetAnswer(_ question: OnboardingQuestion) {
        changeAnswer(question, inEditRow: false) { try $0.skip(question) }
    }

    @discardableResult
    private func changeAnswer(_ question: OnboardingQuestion, inEditRow: Bool, _ action: (OnboardingRecorder) throws -> Void) -> Bool {
        guard let recorder else {
            fail(ErrorLine("Valet could not open its settings."), inEditRow: inEditRow)
            return false
        }
        do {
            try action(recorder)
        } catch {
            fail(ErrorLine("Valet could not save that.", detail: error), inEditRow: inEditRow)
            return false
        }
        load()
        refreshTrustMode()
        answerChanged(question.id)
        return true
    }

    /// Another row was asked to open while the open edit has unsaved changes. Both stay as they are.
    /// The page line says it too, so it shows when a filter hides the open row.
    func refuseSecondEdit() {
        editError = Self.openEditFirst
        pageError = Self.openEditFirst
    }

    private static let openEditFirst = ErrorLine("Save or cancel the open edit first.")

    /// Forgets the errors of an edit that is closed or opened afresh.
    func clearErrors() {
        editError = nil
        pageError = nil
    }

    /// Forgets the error shown in the edit row, and the page line if it is the "open edit" reminder,
    /// when that edit is cancelled. Other page errors stay.
    func clearEditError() {
        editError = nil
        if pageError == Self.openEditFirst { pageError = nil }
    }

    private func change(_ action: (MemoryStore) throws -> Void) {
        guard let store else {
            pageError = ErrorLine("Valet could not open its memory.")
            return
        }
        do {
            try action(store)
        } catch {
            pageError = ErrorLine("Valet could not save that.", detail: error)
            return
        }
        load()
    }

    private func fail(_ line: ErrorLine, inEditRow: Bool) {
        if inEditRow { editError = line } else { pageError = line }
    }
}
