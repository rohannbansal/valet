import Foundation

/// A link that opens one page of Valet. A link never acts, it only opens.
public enum ValetLink: Equatable, Sendable {
    case today, tasks, wrap, ideas
    case usage, settings, memory, activity, tidy
    case idea(Int64)
    case overnight
    /// One overnight result.
    case overnightJob(Int64)
    /// The Work page.
    case work
    /// One work action's result on the Work page.
    case workAction(Int64)
    /// `work/<id>?merge=1`: like `workAction`. A debug build started with VALET_TEST_LINKS=1 also runs Merge on it; every other build only opens it.
    case workMerge(Int64)
    /// Opens the ask box, with text to submit when the link carries `?text=`. The app decides whether it acts on the text.
    case ask(String?)

    /// Reads any scheme whose name starts with `valet` (so `valet-check` works too). Anything unknown is nil.
    public init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme.hasPrefix("valet"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased()
        else { return nil }
        let path = components.path
        switch host {
        case "today" where path.isEmpty || path == "/": self = .today
        case "tasks" where path.isEmpty || path == "/": self = .tasks
        case "wrap" where path.isEmpty || path == "/": self = .wrap
        case "usage" where path.isEmpty || path == "/": self = .usage
        case "settings" where path.isEmpty || path == "/": self = .settings
        case "memory" where path.isEmpty || path == "/": self = .memory
        case "activity" where path.isEmpty || path == "/": self = .activity
        case "tidy" where path.isEmpty || path == "/": self = .tidy
        case "ideas":
            if path.isEmpty || path == "/" {
                self = .ideas
            } else if path.hasPrefix("/") {
                let rest = path.dropFirst()
                guard !rest.isEmpty, rest.utf8.allSatisfy({ (48...57).contains($0) }),
                      let id = Int64(rest), id > 0
                else { return nil }
                self = .idea(id)
            } else {
                return nil
            }
        case "overnight":
            if path.isEmpty || path == "/" {
                self = .overnight
            } else if path.hasPrefix("/") {
                let rest = path.dropFirst()
                guard !rest.isEmpty, rest.utf8.allSatisfy({ (48...57).contains($0) }),
                      let id = Int64(rest), id > 0
                else { return nil }
                self = .overnightJob(id)
            } else {
                return nil
            }
        case "work":
            if path.isEmpty || path == "/" {
                self = .work
            } else if path.hasPrefix("/") {
                let rest = path.dropFirst()
                guard !rest.isEmpty, rest.utf8.allSatisfy({ (48...57).contains($0) }),
                      let id = Int64(rest), id > 0
                else { return nil }
                let merge = components.queryItems?.contains { $0.name == "merge" && $0.value == "1" } ?? false
                self = merge ? .workMerge(id) : .workAction(id)
            } else {
                return nil
            }
        case "ask" where path.isEmpty || path == "/":
            let text = components.queryItems?.first { $0.name == "text" }?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self = .ask(text?.isEmpty == false ? text : nil)
        default: return nil
        }
    }

    public func url(scheme: String = ValetIdentity.urlScheme()) -> URL {
        let rest: String
        switch self {
        case .today: rest = "today"
        case .tasks: rest = "tasks"
        case .wrap: rest = "wrap"
        case .ideas: rest = "ideas"
        case .usage: rest = "usage"
        case .settings: rest = "settings"
        case .memory: rest = "memory"
        case .activity: rest = "activity"
        case .tidy: rest = "tidy"
        case .idea(let id): rest = "ideas/\(id)"
        case .overnight: rest = "overnight"
        case .overnightJob(let id): rest = "overnight/\(id)"
        case .work: rest = "work"
        case .workAction(let id): rest = "work/\(id)"
        case .workMerge(let id): rest = "work/\(id)?merge=1"
        case .ask(let text):
            var components = URLComponents()
            components.scheme = scheme
            components.host = "ask"
            if let text { components.queryItems = [URLQueryItem(name: "text", value: text)] }
            return components.url!
        }
        return URL(string: "\(scheme)://\(rest)")!
    }
}
