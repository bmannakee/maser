// Tests for reading a PR's diff from the user's clone, in throwaway git repositories.
//
// GitHub refuses diffs over 20,000 lines, so maser computes them with `git diff` instead. These tests use the same
// origin-and-clone fixture as the checkout tests, with a 25,000-line PR added, and check the diff's text, that it follows
// the commits it is given rather than local refs, that the user's git settings can't change it, and that the clone is
// left alone.

import Foundation
import Testing

@testable import MaserCore

/// Tests for `AgentCheckout.diff` and `AgentCheckout.diffFromRemote`.
///
/// Serialized because one test sets `GIT_CONFIG_GLOBAL` for the whole process.
@Suite(.serialized) struct LocalDiffTests {
    /// Adds a PR to the origin whose head is a 25,000-line file on top of the origin's main commit.
    ///
    /// - Parameter fixture: The fixture to add it to.
    /// - Returns: The new head commit; the PR's ref is `refs/pull/8/head`.
    /// - Throws: A failure if a git command fails.
    private static func addLargePull(to fixture: AgentCheckoutTests.Fixture) async throws -> String {
        let o = fixture.origin.path(percentEncoded: false)
        try await AgentCheckoutTests.Fixture.git(["-C", o, "checkout", "--quiet", "-b", "large", fixture.mainCommit])
        let lines = (1...25_000).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try lines.write(to: fixture.origin.appending(path: "Big.txt"), atomically: true, encoding: .utf8)
        try await AgentCheckoutTests.Fixture.git(["-C", o, "add", "-A"])
        try await AgentCheckoutTests.Fixture.commit(o, "Big")
        let head = try await AgentCheckoutTests.Fixture.git(["-C", o, "rev-parse", "HEAD"])
        try await AgentCheckoutTests.Fixture.git(["-C", o, "update-ref", "refs/pull/8/head", head])
        try await AgentCheckoutTests.Fixture.git(["-C", o, "checkout", "--quiet", "main"])
        try await AgentCheckoutTests.Fixture.git(["-C", o, "branch", "--quiet", "-D", "large"])
        return head
    }

    /// A PR over GitHub's 20,000-line limit is read from the user's clone, fetching its head from the remote.
    @Test("REQ-DIF-012: Computes a diff over 20,000 lines from the clone") func diffsALargePull() async throws {
        let fixture = try await AgentCheckoutTests.Fixture()
        defer { fixture.remove() }
        let head = try await Self.addLargePull(to: fixture)
        let before = fixture.cloneSnapshot
        let text = try await fixture.checkout.diff(
            AgentCheckoutTests.repository, base: fixture.mainCommit, head: head, pullNumber: 8, localClone: fixture.clone,
            remote: fixture.origin.path(percentEncoded: false), credentialHelper: nil)

        let files = DiffParser.parse(text)
        #expect(files.map(\.path) == ["Big.txt"])
        #expect(files.first?.status == .added)
        #expect(files.first?.additions == 25_000)
        // The user's own clone is only read (RC-23).
        #expect(fixture.cloneSnapshot == before)
    }

    /// The commits come from the API, not from refs, because the clone's refs may be stale or moved.
    @Test("REQ-DIF-012: Diffs the commits it is given, whatever the clone's refs say") func ignoresStaleRefs() async throws {
        let fixture = try await AgentCheckoutTests.Fixture()
        defer { fixture.remove() }
        // The clone's main now holds a different change to the same file, as a stale or locally edited branch would.
        let c = fixture.clone.path(percentEncoded: false)
        try "struct Door { var local = true }\n".write(
            to: fixture.clone.appending(path: "Door.swift"), atomically: true, encoding: .utf8)
        try await AgentCheckoutTests.Fixture.commit(c, "Local edit")
        let text = try await fixture.checkout.diff(
            AgentCheckoutTests.repository, base: fixture.mainCommit, head: fixture.pullCommit, pullNumber: 7,
            localClone: fixture.clone,
            remote: fixture.origin.path(percentEncoded: false), credentialHelper: nil)

        let hunks = try #require(DiffParser.parse(text).first?.hunks)
        let lines = hunks.flatMap(\.lines)
        let changed = lines.filter { $0.kind != .context }.map(\.text)
        #expect(changed == ["struct Door {}", "struct Door { var open = false }"])
    }

    /// Git's own settings, such as `diff.noprefix` or a color setting, don't change the text the parser reads.
    @Test("REQ-DIF-012: The diff text doesn't depend on the user's git config") func independentOfGitConfig() async throws {
        let fixture = try await AgentCheckoutTests.Fixture()
        defer { fixture.remove() }
        let home = fixture.base.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "[diff]\n\tnoprefix = true\n\tmnemonicPrefix = true\n[color]\n\tui = always\n".write(
            to: home.appending(path: ".gitconfig"), atomically: true, encoding: .utf8)
        setenv("GIT_CONFIG_GLOBAL", home.appending(path: ".gitconfig").path(percentEncoded: false), 1)
        defer { unsetenv("GIT_CONFIG_GLOBAL") }
        let text = try await fixture.checkout.diff(
            AgentCheckoutTests.repository, base: fixture.mainCommit, head: fixture.pullCommit, pullNumber: 7,
            localClone: fixture.clone,
            remote: fixture.origin.path(percentEncoded: false), credentialHelper: nil)
        #expect(text.contains("diff --git a/Door.swift b/Door.swift"))
        #expect(!text.contains("\u{1B}["))
    }

    /// Lets the origin serve partial fetches and any commit by ID, as GitHub does.
    ///
    /// - Parameters:
    ///   - fixture: The fixture whose origin to configure.
    ///   - anyCommit: Whether a commit can be fetched by ID even if no branch reaches it.
    /// - Returns: The origin as a `file://` URL, so git fetches through upload-pack as it would from GitHub.
    /// - Throws: A failure if a git command fails.
    private static func remote(for fixture: AgentCheckoutTests.Fixture, anyCommit: Bool = true) async throws -> String {
        let o = fixture.origin.path(percentEncoded: false)
        try await AgentCheckoutTests.Fixture.git(["-C", o, "config", "uploadpack.allowFilter", "true"])
        try await AgentCheckoutTests.Fixture.git([
            "-C", o, "config", "uploadpack.allowAnySHA1InWant", anyCommit ? "true" : "false",
        ])
        return fixture.origin.absoluteString
    }

    /// With no clone, the commits come from the remote without file contents, and only the changed files are fetched.
    @Test("REQ-DIF-012: Without a clone, computes a large diff fetching only the changed files' contents")
    func diffsWithoutClone() async throws {
        let fixture = try await AgentCheckoutTests.Fixture()
        defer { fixture.remove() }
        let head = try await Self.addLargePull(to: fixture)
        let remote = try await Self.remote(for: fixture)
        let text = try await fixture.checkout.diffFromRemote(
            AgentCheckoutTests.repository, base: fixture.mainCommit, head: head, pullNumber: 8, remote: remote,
            credentialHelper: nil)

        let files = DiffParser.parse(text)
        #expect(files.map(\.path) == ["Big.txt"])
        #expect(files.first?.additions == 25_000)
        // Door.swift didn't change, so its contents were never fetched.
        let cache = fixture.checkout.cacheURL(for: AgentCheckoutTests.repository).path(percentEncoded: false)
        let missing = try await AgentCheckoutTests.Fixture.git([
            "-C", cache, "rev-list", "--objects", "--missing=print", head,
        ])
        let door = try await AgentCheckoutTests.Fixture.git([
            "-C", fixture.origin.path(percentEncoded: false), "rev-parse", "\(head):Door.swift",
        ])
        #expect(missing.contains("?\(door)"))

        // A second load reuses the cache.
        let again = try await fixture.checkout.diffFromRemote(
            AgentCheckoutTests.repository, base: fixture.mainCommit, head: head, pullNumber: 8, remote: "/nonexistent",
            credentialHelper: nil)
        #expect(again == text)
    }

    /// A PR from a fork is reachable only through its pull ref, as on GitHub.
    @Test("REQ-DIF-012: Without a clone, fetches a head only the PR's ref reaches") func diffsPullRefWithoutClone() async throws {
        let fixture = try await AgentCheckoutTests.Fixture()
        defer { fixture.remove() }
        let remote = try await Self.remote(for: fixture, anyCommit: false)
        let text = try await fixture.checkout.diffFromRemote(
            AgentCheckoutTests.repository, base: fixture.mainCommit, head: fixture.pullCommit, pullNumber: 7, remote: remote,
            credentialHelper: nil)
        let lines = try #require(DiffParser.parse(text).first?.hunks).flatMap(\.lines)
        #expect(lines.filter { $0.kind != .context }.map(\.text) == ["struct Door {}", "struct Door { var open = false }"])
    }

    @Test("REQ-DIF-012: Without a clone, says so when a commit isn't on the remote") func missingCommitWithoutClone() async throws
    {
        let fixture = try await AgentCheckoutTests.Fixture()
        defer { fixture.remove() }
        let remote = try await Self.remote(for: fixture)
        let missing = String(repeating: "2", count: 40)
        await #expect(throws: AgentCheckout.Failure.commitNotFound(missing)) {
            try await fixture.checkout.diffFromRemote(
                AgentCheckoutTests.repository, base: fixture.mainCommit, head: missing, pullNumber: 7, remote: remote,
                credentialHelper: nil)
        }
    }

    @Test("REQ-DIF-012: Says so when a commit is nowhere") func diffWithMissingCommit() async throws {
        let fixture = try await AgentCheckoutTests.Fixture()
        defer { fixture.remove() }
        let missing = String(repeating: "2", count: 40)
        await #expect(throws: AgentCheckout.Failure.commitNotFound(missing)) {
            try await fixture.checkout.diff(
                AgentCheckoutTests.repository, base: fixture.mainCommit, head: missing, pullNumber: 7, localClone: fixture.clone,
                remote: "/nonexistent", credentialHelper: nil)
        }
    }
}

/// Read-only test of computing a PR's diff from GitHub with no clone, on the merged PR `bmannakee/maser#82`.
///
/// Run with `MASER_LIVE_TESTS=1 swift test`. It fetches the repository's commits, without file contents, into a temporary
/// folder, through the real `gh` as git's credential helper.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MASER_LIVE_TESTS"] != nil))
struct LiveLocalDiffTests {
    @Test("REQ-DIF-012: Without a clone, computes the same diff GitHub serves") func matchesGitHubWithoutClone() async throws {
        let cli = GitHubCLI()
        let pr = try await cli.pullRequest(url: URL(string: "https://github.com/bmannakee/maser/pull/82")!)
        let base = try #require(try await cli.baseCommitID(for: pr))
        let head = try await cli.reviewContext(for: pr).headCommitID
        let served = try await cli.fileDiffs(for: pr)

        let root = FileManager.default.temporaryDirectory.appending(path: "maser-live-diff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = AgentCheckout.Repository(pr)
        let gh = try await GitHubCLI.executablePath()
        let text = try await AgentCheckout(root: root).diffFromRemote(
            repository, base: base, head: head, pullNumber: pr.number, remote: repository.httpsURL,
            credentialHelper: "!\"\(gh)\" auth git-credential")
        let computed = DiffParser.parse(text)

        #expect(computed.map(\.path) == served.map(\.path))
        #expect(computed.map(\.additions) == served.map(\.additions))
        #expect(computed.map(\.deletions) == served.map(\.deletions))
    }
}
