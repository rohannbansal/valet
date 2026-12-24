import Foundation
import os
import UserNotifications
import ValetCore

/// Tells the user a plan is ready or the day's brief is written, and opens the idea or Today when the notice is
/// clicked. It asks for permission only when the user opts into a notice (turning Meeting packs on, choosing what
/// Valet may interrupt for, finishing setup), at a launch after setup, or the first time it would post, never at a
/// launch before setup. A refusal is silent
/// here; Settings shows a note about it.
@MainActor
final class ValetNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "notify")
    private nonisolated static let ideaKey = "ideaID"
    private nonisolated static let briefKey = "brief"
    private nonisolated static let reviewKey = "review"
    private nonisolated static let meetingKey = "meeting"
    private nonisolated static let overnightKey = "overnight"
    private nonisolated static let workKey = "workID"
    private nonisolated static let linkKey = "link"

    /// Called with the idea's id when the user clicks a notice. `AppModel` sets it.
    var open: (@MainActor (Int64) -> Void)?

    /// Called when the user clicks the brief notice. `AppModel` sets it.
    var openBrief: (@MainActor () -> Void)?

    /// Called when the user clicks the wrap or review notice. `AppModel` sets it.
    var openEvening: (@MainActor () -> Void)?

    /// Called when the user clicks the overnight notice. `AppModel` sets it.
    var openOvernight: (@MainActor () -> Void)?

    /// Called with the action's id when the user clicks a work notice. `AppModel` sets it.
    var openWork: (@MainActor (Int64) -> Void)?

    /// Called with the page a notice of held news opens. `AppModel` sets it.
    var openLink: (@MainActor (ValetLink) -> Void)?

    /// Records a notice instead of posting it while a Focus holds notices; true when it was kept. `AppModel` sets it.
    /// Meeting notices are never kept: they are useless late.
    var keep: (@MainActor ((inout HeldNotices) -> Void) -> Bool)?

    /// False in a debug check run, which must never show the system permission prompt: the notice is then logged and
    /// not shown. Always true otherwise.
    var asksPermission = true

    /// Takes the notification clicks. Call once at launch.
    func start() {
        UNUserNotificationCenter.current().delegate = self
        Self.log.info("start: delegate set")
    }

    private var pending: [Notice] = []
    private var posting = false

    /// Posts one "Plan ready" notice per idea, when the user's answer allows plans. Returns at once; posts are
    /// serialised so only one permission request is ever in flight.
    func postPlans(_ ideas: [Idea], answer: String?) {
        guard answer == "plans" || answer == "anything", !ideas.isEmpty else {
            Self.log.info("plans skipped: answer=\(answer ?? "none", privacy: .public) count=\(ideas.count)")
            return
        }
        if keep?({ $0.ideas.formUnion(ideas.map(\.id)) }) == true { return }
        pending += ideas.map(Notice.plan)
        drain()
    }

    /// Posts the brief notice when the user's answer allows it: "brief", "plans", "anything", or no answer yet.
    func postBrief(title: String, opener: String, answer: String?) {
        guard answer == nil || answer == "brief" || answer == "plans" || answer == "anything" else {
            Self.log.info("brief skipped: answer=\(answer ?? "none", privacy: .public)")
            return
        }
        if keep?({ $0.brief = DayDate(Date(), calendar: .valet) }) == true { return }
        pending.append(.brief(title: title, opener: opener))
        drain()
    }

    /// Posts the wrap or review notice, only for the answer "anything".
    func postReview(title: String, closing: String, answer: String?) {
        guard answer == "anything" else {
            Self.log.info("review skipped: answer=\(answer ?? "none", privacy: .public) (only anything posts it)")
            return
        }
        if keep?({ $0.review = DayDate(Date(), calendar: .valet) }) == true { return }
        pending.append(.review(title: title, closing: closing))
        drain()
    }

    /// Posts the one notice for the night's results, only for the answer "anything". There is no notice per job.
    func postOvernight(count: Int, answer: String?) {
        guard answer == "anything", count > 0 else {
            Self.log.info("overnight notice skipped: answer=\(answer ?? "none", privacy: .public) count=\(count)")
            return
        }
        if keep?({ $0.overnight = max($0.overnight, count) }) == true { return }
        pending.append(.overnight(count: count))
        drain()
    }

    /// Posts one notice for a work result that is ready, at "act with approval", only for the answer "anything".
    func postWork(title: String, kind: WorkKind, id: Int64, answer: String?) {
        guard answer == "anything" else {
            Self.log.info("work notice skipped: answer=\(answer ?? "none", privacy: .public)")
            return
        }
        if keep?({ $0.work.insert(id) }) == true { return }
        pending.append(.work(title: title, kind: kind, id: id))
        drain()
    }

    /// Posts one notice for everything a Focus held. Each part already passed the user's answer when it was kept.
    func postHeld(summary: String, link: ValetLink) {
        pending.append(.held(summary: summary, link: link))
        drain()
    }

    /// Posts the notice 15 minutes before a meeting. The user turned Meeting packs on, so it posts whatever the answer
    /// about interruptions is. A click opens Today. Returns true only when the notice was handed to the notification
    /// centre, so the caller can try again later when it was not (not allowed yet, or the add failed).
    func postMeeting(title: String, body: String) async -> Bool {
        let status = await requestPermissionIfNeeded()
        guard status == .authorized || status == .provisional else {
            Self.log.info("meeting notice not posted: authorization=\(status.rawValue)")
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [Self.meetingKey: true]
        return await add(UNNotificationRequest(identifier: "meeting-\(UUID().uuidString)", content: content, trigger: nil),
                         to: UNUserNotificationCenter.current())
    }

    private enum Notice {
        case review(title: String, closing: String)
        case plan(Idea)
        case brief(title: String, opener: String)
        case overnight(count: Int)
        case work(title: String, kind: WorkKind, id: Int64)
        case held(summary: String, link: ValetLink)
    }

    private func drain() {
        guard !posting else { return }
        posting = true
        Task {
            while !pending.isEmpty {
                let batch = pending
                pending = []
                await send(batch)
            }
            posting = false
        }
    }

    private var request: Task<UNAuthorizationStatus, Never>?

    /// Reads the notification status. When macOS has not been asked yet and this run may ask, shows the system
    /// prompt. Returns the status afterwards. Calls overlap safely: only one request is ever in flight.
    func requestPermissionIfNeeded() async -> UNAuthorizationStatus {
        if let request { return await request.value }
        let task = Task { @MainActor () -> UNAuthorizationStatus in
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined && self.asksPermission {
                do {
                    let granted = try await center.requestAuthorization(options: [.alert, .sound])
                    Self.log.info("authorization request: granted=\(granted)")
                } catch {
                    Self.log.error("authorization request failed: \(error.localizedDescription, privacy: .public)")
                }
                status = await center.notificationSettings().authorizationStatus
            }
            return status
        }
        request = task
        let status = await task.value
        request = nil
        return status
    }

    private func send(_ notices: [Notice]) async {
        let center = UNUserNotificationCenter.current()
        let status = await requestPermissionIfNeeded()
        Self.log.info("send \(notices.count) notice(s): authorization=\(status.rawValue)")
        guard status == .authorized || status == .provisional else {
            Self.log.info("not posted: authorization=\(status.rawValue)")
            return
        }
        for notice in notices {
            switch notice {
            case .brief(let title, let opener):
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = opener
                content.sound = .default
                content.userInfo = [Self.briefKey: true]
                await add(UNNotificationRequest(identifier: "brief", content: content, trigger: nil), to: center)
            case .review(let title, let closing):
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = closing
                content.sound = .default
                content.userInfo = [Self.reviewKey: true]
                await add(UNNotificationRequest(identifier: "review", content: content, trigger: nil), to: center)
            case .overnight(let count):
                let content = UNMutableNotificationContent()
                content.title = "Overnight"
                content.body = count == 1 ? "1 overnight job is ready" : "\(count) overnight jobs are ready"
                content.sound = .default
                content.userInfo = [Self.overnightKey: true]
                await add(UNNotificationRequest(identifier: "overnight", content: content, trigger: nil), to: center)
            case .work(let title, let kind, let id):
                let verb = switch kind {
                case .fix: "fixed"
                case .feature: "built"
                case .plan: "planned"
                }
                let content = UNMutableNotificationContent()
                content.title = "Work"
                content.body = "Valet \(verb) '\(title)': review and merge"
                content.sound = .default
                content.userInfo = [Self.workKey: NSNumber(value: id)]
                await add(UNNotificationRequest(identifier: "work-\(id)", content: content, trigger: nil), to: center)
            case .held(let summary, let link):
                let content = UNMutableNotificationContent()
                content.title = "While you were focused"
                content.body = summary
                content.sound = .default
                content.userInfo = [Self.linkKey: link.url().absoluteString]
                await add(UNNotificationRequest(identifier: "held", content: content, trigger: nil), to: center)
            case .plan(let idea):
                let content = UNMutableNotificationContent()
                content.title = "Plan ready"
                content.body = idea.title
                content.sound = .default
                content.userInfo = [Self.ideaKey: NSNumber(value: idea.id)]
                await add(UNNotificationRequest(identifier: "idea-\(idea.id)", content: content, trigger: nil), to: center)
            }
        }
    }

    @discardableResult
    private func add(_ request: UNNotificationRequest, to center: UNUserNotificationCenter) async -> Bool {
        do {
            try await center.add(request)
            Self.log.info("posted \(request.identifier, privacy: .public)")
            return true
        } catch {
            Self.log.error("post \(request.identifier, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        if let link = (info[Self.linkKey] as? String).flatMap(URL.init(string:)).flatMap(ValetLink.init(url:)) {
            await MainActor.run { self.openLink?(link) }
        } else if let id = (info[Self.ideaKey] as? NSNumber)?.int64Value {
            await MainActor.run { self.open?(id) }
        } else if let id = (info[Self.workKey] as? NSNumber)?.int64Value {
            await MainActor.run { self.openWork?(id) }
        } else if info[Self.overnightKey] != nil {
            await MainActor.run { self.openOvernight?() }
        } else if info[Self.reviewKey] != nil {
            await MainActor.run { self.openEvening?() }
        } else if info[Self.briefKey] != nil || info[Self.meetingKey] != nil {
            await MainActor.run { self.openBrief?() }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
