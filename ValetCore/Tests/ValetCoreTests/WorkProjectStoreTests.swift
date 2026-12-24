import Foundation
import Testing
@testable import ValetCore

@Suite struct WorkProjectStoreTests {
    private let database: ValetDatabase
    private let store: WorkProjectStore
    private let git = GitWorktree(process: SystemProcessRunner())

    init() throws {
        database = try .inMemory()
        store = WorkProjectStore(database: database)
    }

    @Test func projectMustBeTheRepositoryRoot() async throws {
        let repo = try TestRepo.make()
        let added = try await store.add(folder: repo.url, git: git, offLimits: [])
        #expect(added.path == repo.url.path)
        #expect(added.githubRepo == nil)
        #expect(try store.all().map(\.path) == [repo.url.path])
        // A folder inside the repository, a plain folder and a missing one are refused.
        await #expect(throws: WorkProjectError.notARepositoryRoot) {
            _ = try await store.add(folder: repo.url.appending(path: "Sources"), git: git, offLimits: [])
        }
        let plain = try WorkFixtures.workRoot()
        await #expect(throws: WorkProjectError.notARepositoryRoot) { _ = try await store.add(folder: plain, git: git, offLimits: []) }
        #expect(try store.all().count == 1)
        // Adding it again keeps one row.
        _ = try await store.add(folder: repo.url, git: git, offLimits: [])
        #expect(try store.all().count == 1)
    }

    @Test func offLimitsProjectIsRefusedAndNilFailsClosed() async throws {
        let repo = try TestRepo.make()
        await #expect(throws: WorkProjectError.offLimits) {
            _ = try await store.add(folder: repo.url, git: git, offLimits: [repo.url])
        }
        // Inside an off-limits folder.
        await #expect(throws: WorkProjectError.offLimits) {
            _ = try await store.add(folder: repo.url, git: git, offLimits: [repo.url.deletingLastPathComponent()])
        }
        // An off-limits list that could not be read refuses everything.
        await #expect(throws: WorkProjectError.offLimits) { _ = try await store.add(folder: repo.url, git: git, offLimits: nil) }
        #expect(try store.all().isEmpty)
        #expect(await WorkProjectStore.check(repo.url, git: git, offLimits: nil) == .offLimits)
        #expect(await WorkProjectStore.check(repo.url, git: git, offLimits: []) == .ok)
        #expect(await WorkProjectStore.check(repo.url.appending(path: "Sources"), git: git, offLimits: []) == .notARepositoryRoot)
    }

    @Test func originIsReadOnceWhenAdded() async throws {
        let repo = try TestRepo.make()
        try repo.run("remote", "add", "origin", "https://github.com/acme/widgets.git")
        let added = try await store.add(folder: repo.url, git: git, offLimits: [])
        #expect(added.githubRepo == "acme/widgets")
        #expect(try store.project(path: repo.url.path)?.githubRepo == "acme/widgets")
        #expect(try store.githubProjects().map(\.path) == [repo.url.path])
    }

    @Test func removeKeepsTheFolder() async throws {
        let repo = try TestRepo.make()
        _ = try await store.add(folder: repo.url, git: git, offLimits: [])
        try store.remove(path: repo.url.path)
        #expect(try store.all().isEmpty)
        #expect(repo.exists("README.md"))
    }

    @Test func anIdeasRepositoryRootCountsWithoutBeingListed() async throws {
        let repo = try TestRepo.make()
        let plain = try WorkFixtures.workRoot()
        let listed = try await store.add(folder: repo.url, git: git, offLimits: [])
        let other = try TestRepo.make()
        let all = await store.effective(ideaFolders: [other.url, plain, repo.url], git: git, offLimits: [])
        #expect(Set(all.map(\.path)) == [listed.path, other.url.path])
        // Off-limits idea folders never count.
        let blocked = await store.effective(ideaFolders: [other.url], git: git, offLimits: [other.url])
        #expect(blocked.map(\.path) == [listed.path])
    }
}
