import Foundation
import Testing
@testable import ValetCore

@Suite struct BriefViewTests {
    private func todo(_ id: Int64, done: Bool = false) -> ToDo {
        ToDo(id: id, title: "Task \(id)", notes: "", due: nil, source: .form,
             createdAt: Date(timeIntervalSince1970: 0), doneAt: done ? Date(timeIntervalSince1970: 5) : nil)
    }

    private func lead(kind: String = "todo", ref: Int64 = 1) -> BriefContent.Lead {
        .init(kind: kind, ref: ref, title: "Lead", detail: "", offer: "Add it?", offerKind: "task", offerTitle: "Lead")
    }

    private func content(lead: BriefContent.Lead? = nil, todos: [Int64] = [], updates: [BriefContent.Update] = [])
        -> BriefContent {
        BriefContent(opener: "Hi.", lead: lead, todos: todos.map { .init(id: $0, note: " note ") }, updates: updates)
    }

    @Test func tickedTodoStaysAndShowsDone() {
        let resolved = BriefView.resolve(content(todos: [1, 2]), todos: [1: todo(1, done: true), 2: todo(2)],
                                         ideaExists: { _ in true }, leadState: .open)
        #expect(resolved.todos.map(\.id) == [1, 2])
        #expect(resolved.todos[0].todo.doneAt != nil && resolved.todos[1].todo.doneAt == nil)
        #expect(resolved.todos[0].note == "note")
    }

    @Test func noteIsHiddenOnceTheTodoIsDueAfterTheBriefDay() {
        let day = DayDate(string: "2026-11-26")!
        let tomorrow = DayDate(string: "2026-11-27")!
        func due(_ d: DayDate?) -> ToDo {
            ToDo(id: 1, title: "Task 1", notes: "", due: d, source: .form,
                 createdAt: Date(timeIntervalSince1970: 0), doneAt: nil)
        }
        func note(_ d: DayDate?) -> String {
            BriefView.resolve(content(todos: [1]), todos: [1: due(d)], ideaExists: { _ in true },
                              leadState: .open, day: day).todos[0].note
        }
        #expect(note(day) == "note")
        #expect(note(nil) == "note")
        #expect(note(tomorrow) == "")
    }

    @Test func noteTheTodoAlreadySaysShowsOnce() {
        let t = ToDo(id: 1, title: "Task 1", notes: "note", due: nil, source: .form,
                     createdAt: Date(timeIntervalSince1970: 0), doneAt: nil)
        let resolved = BriefView.resolve(content(todos: [1]), todos: [1: t], ideaExists: { _ in true }, leadState: .open)
        #expect(resolved.todos[0].note == "")
    }

    @Test func deletedTodoIsHidden() {
        let resolved = BriefView.resolve(content(todos: [1, 2]), todos: [2: todo(2)],
                                         ideaExists: { _ in true }, leadState: .open)
        #expect(resolved.todos.map(\.id) == [2])
    }

    @Test func deletedIdeaUpdateIsHidden() {
        let updates: [BriefContent.Update] = [
            .init(key: "idea-1", source: "ideas", title: "Gone", detail: ""),
            .init(key: "idea-2", source: "ideas", title: "Here", detail: ""),
            .init(key: "batch-3", source: "tidy", title: "Tidy", detail: "")]
        let resolved = BriefView.resolve(content(updates: updates), todos: [:], ideaExists: { $0 == 2 },
                                         leadState: .open)
        #expect(resolved.updates.map(\.key) == ["idea-2", "batch-3"])
    }

    @Test func leadWithMissingRefHasNoButton() {
        let missing = BriefView.resolve(content(lead: lead(ref: 7)), todos: [:], ideaExists: { _ in true }, leadState: .open)
        #expect(missing.lead?.actionable == false)
        let idea = BriefView.resolve(content(lead: lead(kind: "idea", ref: 4)), todos: [:], ideaExists: { _ in false },
                                     leadState: .open)
        #expect(idea.lead?.actionable == false)
        let present = BriefView.resolve(content(lead: lead(ref: 1)), todos: [1: todo(1)], ideaExists: { _ in false },
                                        leadState: .open)
        #expect(present.lead?.actionable == true)
    }

    @Test func dismissedLeadIsHidden() {
        let resolved = BriefView.resolve(content(lead: lead()), todos: [1: todo(1)], ideaExists: { _ in true },
                                         leadState: .dismissed)
        #expect(resolved.lead == nil)
    }

    @Test func doneLeadShowsAdded() {
        let resolved = BriefView.resolve(content(lead: lead()), todos: [1: todo(1)], ideaExists: { _ in true },
                                         leadState: .done)
        #expect(resolved.lead?.state == .done)
    }
}
