import Foundation
import ValetCore

/// Read-only: "Change code" jobs saved from the Overnight form, so Tonight can list them.
extension AppModel {
    func queuedOvernightWork() -> [WorkAction] {
        let queued = (try? workActions?.queued()) ?? []
        return queued.filter { $0.source == .overnight }
    }
}
