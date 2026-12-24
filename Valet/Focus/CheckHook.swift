#if DEBUG
import AppIntents
import AppKit
import Foundation
import SwiftUI
import os
import ValetCore

/// Test links for screen checks. They work only in a debug build started with VALET_TEST_LINKS=1:
/// `<scheme>://check-focus?hold=1&pause=1` runs the Focus filter's action, `check-notices` posts one notice of each kind,
/// `check-history?text=` searches on Activity, and `check-intents?text=` runs every Shortcuts action and logs its answer.
extension AppModel {
    func runCheck(_ url: URL) -> Bool {
        guard Self.testLinksEnabled, let host = url.host(), host.hasPrefix("check-") else { return false }
        let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "check")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
        switch host {
        case "check-focus":
            let filter = ValetFocusFilter()
            filter.holdNotices = value("hold") == "1"
            filter.pauseWork = value("pause") == "1"
            Task { _ = try? await filter.perform() }
        case "check-intro":
            IntroController.shared.play()
        case "check-notices":
            notifier.postBrief(title: "Brief", opener: "Test", answer: "anything")
            notifier.postPlans((try? ideaStore?.unseenReady()) ?? [], answer: "anything")
            notifier.postOvernight(count: 1, answer: "anything")
        case "check-history":
            activitySearch = value("text")
            show(.activity)
        case "check-shot":
            // Saves each visible window as a PNG next to the test data; needs no screen recording permission.
            guard let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"] else { return true }
            for window in NSApp.windows where window.isVisible && window.frame.width > 200 {
                guard let view = window.contentView?.superview ?? window.contentView,
                      let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: image)
                let file = URL(filePath: dir).appending(path: "\(value("name"))-\(window.windowNumber).png")
                try? image.representation(using: .png, properties: [:])?.write(to: file)
            }
        case "check-capture":
            capture(value("text"), asToDo: value("todo") == "1")
        case "check-documents":
            // `?title=&expires=yyyy-MM-dd` adds one first.
            if let expires = DayDate(string: value("expires")) {
                _ = try? documentStore?.add(title: value("title"), expires: expires, leadDays: 30, path: nil)
                remindOfDocuments()
            }
            tasksSide = .documents
            show(.tasks)
        case "check-space":
            // `?do=look|extra|trash|empty`. `empty` skips the question, so it works on a test copy only.
            switch value("do") {
            case "look": space.look()
            case "extra": space.chooseExtraCopies()
            case "trash": Task { await space.trashChosen() }
            case "ask":
                // Draws the warning, then closes it without an answer.
                let timer = Timer(timeInterval: 1, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        if let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"], let view = NSApp.modalWindow?.contentView,
                           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: dir).appending(path: "alert.png"))
                        }
                        NSApp.abortModal()
                    }
                }
                RunLoop.main.add(timer, forMode: .modalPanel)
                space.confirmEmptyTrash()
            case "empty":
                guard ProcessInfo.processInfo.environment["VALET_DATA_DIR"]?.isEmpty == false else { return true }
                let ids = Set(space.trashed.map(\.id))
                Task { await space.emptyTrash(ids) }
            default: break
            }
            show(.tidy)
        case "check-card":
            // The menu bar card, drawn on its own: a script cannot open the menu bar window.
            guard let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"] else { return true }
            space.refreshTrash()
            let renderer = ImageRenderer(content: TrashCard(space: space).frame(width: 360).padding(20).background(Theme.background))
            renderer.scale = 2
            if let tiff = renderer.nsImage?.tiffRepresentation {
                try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?
                    .write(to: URL(filePath: dir).appending(path: "card.png"))
            }
            log.notice("asks about trash: \(self.space.asksAboutTrash, privacy: .public)")
        case "check-scroll":
            func scrolls(in view: NSView) -> [NSScrollView] {
                ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls)
            }
            for window in NSApp.windows where window.isVisible && window.title == "Valet" {
                for scroll in window.contentView.map(scrolls) ?? [] {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: Double(value("y")) ?? 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        case "check-click":
            // A click inside the main window, at a point measured from its top left as in the saved picture.
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Valet" }),
                  let x = Double(value("x")), let y = Double(value("y")) else { return true }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        case "check-intents":
            let text = value("text")
            Task { @MainActor in
                @MainActor func said(_ name: String, _ work: @MainActor () async throws -> String?) async {
                    do {
                        let answer = try await work() ?? "nil"
                        log.notice("\(name, privacy: .public): \(answer, privacy: .public)")
                    } catch { log.notice("\(name, privacy: .public) failed: \(String(describing: error), privacy: .public)") }
                }
                await said("brief") { try await ReadBriefIntent().perform().value }
                await said("due") { try await DueTodayIntent().perform().value?.map(\.title).joined(separator: "|") }
                await said("add") {
                    let add = AddToDoIntent()
                    add.name = text
                    add.day = Date()
                    return try await add.perform().value
                }
                await said("search") {
                    let search = SearchHistoryIntent()
                    search.words = text
                    return try await search.perform().value
                }
                await said("tick") {
                    let tick = CompleteToDoIntent()
                    guard let todo = try await ToDoEntityQuery().entities(matching: text).first else { return "no match" }
                    tick.todo = todo
                    _ = try await tick.perform()
                    return "ticked \(todo.title)"
                }
                await said("blank") {
                    let add = AddToDoIntent()
                    add.name = "  "
                    add.day = nil
                    return try await add.perform().value
                }
            }
        default: return false
        }
        return true
    }
}
#endif
