import Foundation

/// The words on the Ideas screen.
public enum IdeaCopy {
    /// `ready` means Claude Code is ready.
    public static func listStatus(_ idea: Idea, hold: HoldReason?, ready: Bool) -> String {
        switch idea.status {
        case .new:
            switch hold {
            case .paused?: return "Waiting: Valet is paused"
            case .focus?: return "Waiting: your Focus is on"
            case .allowanceSpent?: return "Waiting: today's allowance is used"
            case .rateLimited?: return "Waiting: Claude's usage limit was reached"
            case nil: break
            }
            if !ready { return "Waiting: Claude Code is not ready" }
            return "Waiting to be thought about"
        case .thinking: return "Thinking now"
        case .ready: return "Plan ready"
        case .failed: return "Could not think about this"
        }
    }

    /// Short enough for one line: "Plan ready · today, 9:12 am", "Plan ready · yesterday", "Plan ready · 14 Nov";
    /// a Think harder plan says "Deeper plan" instead of "Plan ready".
    public static func eyebrow(_ idea: Idea, now: Date, calendar: Calendar) -> String {
        let head = idea.thoughtBy == "thinkHarder" ? "Deeper plan" : "Plan ready"
        guard let at = idea.thoughtAt else { return head }
        let when: String
        if calendar.isDate(at, inSameDayAs: now) {
            when = "today, \(Glance.time(at, calendar: calendar))"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(at, inSameDayAs: yesterday) {
            when = "yesterday"
        } else {
            when = JournalCopy.dayTitle(at, now: now, calendar: calendar)
        }
        return "\(head) · \(when)"
    }

    /// `added` is how many steps are already in Tasks.
    public static func addStepsLabel(total: Int, added: Int) -> String {
        let left = total - added
        if added == 0 { return left == 1 ? "Add the step as a task" : "Add the \(left) steps as tasks" }
        return left == 1 ? "Add the other step as a task" : "Add the other \(left) steps as tasks"
    }

    public static let stepsAdded = "All steps are in Tasks"
    public static let thinkHarderNote = "Uses Opus, which costs more of your Claude usage."
    public static let replyPlaceholder = "Reply to refine the plan"

    public static func waitingDetail(_ idea: Idea) -> String {
        let n = idea.plan?.steps.count ?? 0
        return "Plan ready · \(n) \(n == 1 ? "step" : "steps")"
    }

    /// Why a run failed, in words for the idea's detail.
    public static func problem(for error: any Error) -> String {
        if let error = error as? JobError {
            switch error {
            case .timedOut: return "Claude took too long."
            case .rateLimited: return "Claude's usage limit was reached."
            case .failed, .reportedError: return "Claude Code reported an error."
            case .unreadableOutput: return "Claude's answer was unreadable."
            }
        }
        if error as? IdeaJobError == .unreadable { return "Claude's answer was unreadable." }
        return "Something went wrong."
    }

    public static let blankReply = "Type a reply first."
}
