import Foundation
import Observation
import ValetCore

/// A waiting batch with what the page needs to show it.
struct TidyCard: Identifiable, Equatable {
    let batch: StoredBatch
    let preview: TidyPreview

    var id: Int64 { batch.id }

    /// The line under the heading: what was looked at, why Valet asks, and the safety promise.
    var message: String {
        TrustGate.message(lookedAt: batch.lookedAt, reasons: batch.askReasons.compactMap(AskReason.init(rawValue:)),
                         kind: batch.kind)
    }

    var changeCount: Int { preview.all.count }
}

/// What the Tidy page shows and does.
@MainActor
@Observable
final class TidyViewModel {
    /// One entry per batch the page has shown: waiting, or applied just now.
    enum Entry: Identifiable, Equatable {
        case waiting(TidyCard)
        case done(id: Int64, ApplyReport)

        var id: Int64 {
            switch self {
            case .waiting(let card): card.id
            case .done(let id, _): id
            }
        }
    }

    private(set) var entries: [Entry] = []
    /// True while a decision or a run is in progress, so buttons cannot start a second one.
    private(set) var isWorking = false
    /// Why a decision or a save failed: a plain sentence under the page, the detail is its tooltip.
    private(set) var pageError: ErrorLine?
    /// Why the waiting batches could not be read. Kept apart so a reload never hides a failed decision.
    private(set) var loadError: ErrorLine?
    /// Said when a suggestion was replaced while the page showed it.
    private(set) var notice: String?

    @ObservationIgnored private let engine: TidyEngine?
    @ObservationIgnored private let store: TidyStore?
    @ObservationIgnored private let recorder: OnboardingRecorder?
    @ObservationIgnored private let home: URL
    /// Takes a new waiting count and asks the page to reload.
    @ObservationIgnored private let didChange: @MainActor () -> Void
    @ObservationIgnored private let runTidy: @MainActor (TidyTrigger) async -> Void

    init(engine: TidyEngine?, store: TidyStore?, recorder: OnboardingRecorder?, home: URL,
         didChange: @escaping @MainActor () -> Void,
         runTidy: @escaping @MainActor (TidyTrigger) async -> Void) {
        self.engine = engine
        self.store = store
        self.recorder = recorder
        self.home = home
        self.didChange = didChange
        self.runTidy = runTidy
    }

    var shownError: ErrorLine? { pageError ?? loadError }

    var cards: [TidyCard] {
        entries.compactMap { if case .waiting(let card) = $0 { card } else { nil } }
    }

    /// Reads the waiting batches again, newest first. Lines for batches applied on this page stay.
    func load() {
        guard let store else {
            loadError = ErrorLine("Valet could not open its tidy suggestions.")
            return
        }
        do {
            let waiting = try store.waiting().reversed().map { batch in
                TidyCard(batch: batch, preview: TidyPreview(
                    operations: try store.operations(batch: batch.id), leftInPlace: batch.leftInPlace, home: home))
            }
            let finished = entries.filter { if case .done = $0 { true } else { false } }
            entries = finished + waiting.map(Entry.waiting)
            loadError = nil
        } catch {
            loadError = ErrorLine("Valet could not read its tidy suggestions.", detail: error)
        }
    }

    func apply(_ card: TidyCard) async {
        await decide(card) { engine in
            let report = try await engine.apply(batch: card.id)
            self.replace(card.id, with: .done(id: card.id, report))
        } failure: { ErrorLine("Valet could not apply those changes.", detail: $0) }
    }

    func skip(_ card: TidyCard) async {
        await decide(card) { engine in
            try await engine.skip(batch: card.id)
            self.replace(card.id, with: nil)
        } failure: { ErrorLine("Valet could not skip that.", detail: $0) }
    }

    func neverSuggest(_ card: TidyCard) async {
        await decide(card) { engine in
            try await engine.neverSuggest(batch: card.id)
            self.replace(card.id, with: nil)
        } failure: { ErrorLine("Valet could not save that.", detail: $0) }
    }

    /// Saves how the folder is grouped, then runs a tidy for that folder alone, so the model is asked about it
    /// and not about every folder again.
    func chooseGrouping(folder: URL, choiceID: String) async {
        guard !isWorking else { return }
        guard let recorder else {
            pageError = ErrorLine("Valet could not open its settings.")
            return
        }
        pageError = nil
        notice = nil
        do {
            try recorder.record(OnboardingQuestion.grouping(folder: folder), choiceIDs: [choiceID])
        } catch {
            pageError = ErrorLine("Valet could not save that.", detail: error)
            return
        }
        await tidy(.userFolder(folder))
    }

    /// "Tidy now": looks through all the folders at once.
    func tidyNow() async {
        await tidy(.user)
    }

    private func tidy(_ trigger: TidyTrigger) async {
        guard !isWorking else { return }
        isWorking = true
        notice = nil
        await runTidy(trigger)
        isWorking = false
        load()
    }

    private func decide(_ card: TidyCard, _ action: (TidyEngine) async throws -> Void,
                        failure: (any Error) -> ErrorLine) async {
        guard !isWorking else { return }
        guard let engine else {
            pageError = ErrorLine("Valet could not open its tidy suggestions.")
            return
        }
        isWorking = true
        pageError = nil
        notice = nil
        do {
            try await action(engine)
        } catch TidyEngineError.notWaiting {
            load()
            notice = "This suggestion changed. Showing the newest one."
        } catch {
            pageError = failure(error)
        }
        isWorking = false
        didChange()
    }

    private func replace(_ id: Int64, with entry: Entry?) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if let entry { entries[index] = entry } else { entries.remove(at: index) }
    }
}
