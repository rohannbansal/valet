import Foundation
import Testing
@testable import ValetCore

@Suite struct FullDiskAccessTests {
    private let home = URL(filePath: "/tmp/valet-test-home", directoryHint: .isDirectory)
    private var tccPath: String { home.path + "/Library/Application Support/com.apple.TCC" }

    @Test func grantedWhenTheTCCFolderIsReadable() async {
        let probe = FakeFolderProbe()
        #expect(await FullDiskAccess.isGranted(home: home, offLimits: [], probe: probe))
        #expect(probe.askedPaths == [tccPath])
    }

    @Test func notGrantedOtherwise() async {
        let probe = FakeFolderProbe(refusing: [tccPath])
        #expect(await !FullDiskAccess.isGranted(home: home, offLimits: [], probe: probe))
    }

    @Test func notProbedWhenTCCIsOffLimits() async {
        for folder in [tccPath, home.path + "/Library", home.path] {
            let probe = FakeFolderProbe()
            let offLimits = [URL(filePath: folder, directoryHint: .isDirectory)]
            #expect(await !FullDiskAccess.isGranted(home: home, offLimits: offLimits, probe: probe))
            #expect(probe.askedPaths.isEmpty)
        }
    }

    @Test func notProbedWhenOffLimitsUnreadable() async {
        let probe = FakeFolderProbe()
        #expect(await !FullDiskAccess.isGranted(home: home, offLimits: nil, probe: probe))
        #expect(probe.askedPaths.isEmpty)
    }

    @Test func settingsURLPointsAtFullDiskAccess() {
        #expect(FullDiskAccess.settingsURL.absoluteString.hasSuffix("Privacy_AllFiles"))
    }
}
