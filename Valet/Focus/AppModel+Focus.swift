import Foundation
import os
import ValetCore

/// Follows the user's Focus: keeps notices back and, when the filter says so, holds background work.
extension AppModel {
    private static let focusLog = Logger(subsystem: "io.github.rohannbansal.valet", category: "focus")
    private static let holdsKey = "focus.holdsNotices"

    /// At launch: what was true at the last quit holds until macOS says which filter is on now. A Focus that ended while
    /// Valet was closed is noticed here.
    func startFollowingFocus() {
        focusHoldsNotices = ((try? settings?.string(Self.holdsKey)) ?? nil) == "on"
        notifier.keep = { [weak self] change in self?.keepNotice(change) ?? false }
        Task {
            // Throws when no Focus with Valet's filter is on.
            let filter = try? await ValetFocusFilter.current
            focusChanged(holdsNotices: filter?.holdNotices ?? false, pausesWork: filter?.pauseWork ?? false)
        }
    }

    func focusChanged(holdsNotices: Bool, pausesWork: Bool) {
        guard let settings else { return }
        Self.focusLog.notice("focus: holds notices \(holdsNotices, privacy: .public), pauses work \(pausesWork, privacy: .public)")
        focusHoldsNotices = holdsNotices
        try? settings.set(Self.holdsKey, holdsNotices ? "on" : nil)
        if !holdsNotices { releaseHeldNotices() }
        let paused = (try? settings.focusPausesWork()) ?? false
        guard paused != pausesWork else { return }
        try? settings.setFocusPausesWork(pausesWork)
        focusPauseChanged(ended: !pausesWork)
    }

    /// Records a notice instead of posting it, while a Focus holds them. False means post it.
    private func keepNotice(_ change: (inout HeldNotices) -> Void) -> Bool {
        guard focusHoldsNotices, let settings, var held = try? settings.heldNotices() else { return false }
        change(&held)
        guard (try? settings.setHeldNotices(held)) != nil else { return false }
        Self.focusLog.info("focus: notice held")
        return true
    }

    /// One notice for everything held that the user has not seen meanwhile.
    private func releaseHeldNotices() {
        guard let settings, let held = try? settings.heldNotices(), !held.isEmpty else { return }
        try? settings.setHeldNotices(HeldNotices())
        let today = DayDate(Date(), calendar: .valet)
        let left = held.stillNews(
            today: today,
            briefSeen: ((try? briefStore?.brief(for: today)) ?? nil)?.seenAt != nil,
            reviewSeen: ((try? reviewStore?.review(for: today)) ?? nil)?.seenAt != nil,
            unseenIdeas: Set(((try? ideaStore?.unseenReady()) ?? []).map(\.id)),
            readyWork: Set(((try? workActions?.ready()) ?? []).map(\.id)),
            readyOvernight: (try? overnightStore?.readyCount()) ?? 0)
        guard let summary = left.summary else {
            Self.focusLog.notice("focus: held notices are no longer news")
            return
        }
        Self.focusLog.notice("focus: telling \(summary, privacy: .public)")
        notifier.postHeld(summary: summary, link: left.link)
    }
}
