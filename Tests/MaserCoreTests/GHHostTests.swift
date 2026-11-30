// Tests that every `gh` call maser makes names its GitHub host, with a stand-in `gh` that logs what it's given.
//
// Run without a host, `gh` picks one by its own rule, which changes when the user logs in to a second host (#80). So
// each call for a PR names the PR's host (`--hostname`, `--repo host/owner/name`, or the PR's URL), and each queue
// search sets `GH_HOST`, because `gh search prs` has no host flag.

import Foundation
import Testing

@testable import MaserCore

/// Checks the host in the arguments of each `gh` call.
///
/// They extend `GitHubTimeoutTests` so they run serialized with it: both point `GitHubCLI`'s shared executable at a script.
extension GitHubTimeoutTests {
    /// One call the stand-in `gh` received.
    struct LoggedCall {
        /// `GH_HOST` as `gh` saw it, empty if unset.
        let ghHost: String
        let arguments: [String]

        /// Whether the arguments name the host.
        ///
        /// It counts after `--hostname`, at the start of `--repo`'s value, or as a URL's host.
        func names(_ host: String) -> Bool {
            for (index, argument) in arguments.enumerated() {
                let previous = index > 0 ? arguments[index - 1] : ""
                if previous == "--hostname", argument == host { return true }
                if previous == "--repo", argument.hasPrefix("\(host)/") { return true }
                if argument.hasPrefix("https://"), URL(string: argument)?.host() == host { return true }
            }
            return false
        }
    }

    /// Runs `body` with `GitHubCLI` pointed at a script that logs each call, then returns what it logged.
    ///
    /// The script answers the review context query and `pr diff`, so `diffAtHead` makes all its calls, and fails
    /// everything else, so each other method makes its first call and stops.
    ///
    /// - Parameter body: The calls to make.
    /// - Returns: The calls, in order.
    /// - Throws: Whatever `body` throws, or a file error.
    private func loggingGHCalls(_ body: () async throws -> Void) async throws -> [LoggedCall] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "maser-gh-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = #"""
            {"data":{"viewer":{"login":"octocat"},"repository":{"pullRequest":{"id":"PR_1","headRefOid":"headhead",
            "reviews":{"nodes":[]}}}}}
            """#
        try context.write(to: folder.appending(path: "context.json"), atomically: true, encoding: .utf8)
        // Fields end with \037 and calls with \036, since GraphQL queries span lines.
        let script = """
            #!/bin/sh
            cd '\(folder.path(percentEncoded: false))'
            { printf '%s\\037' "${GH_HOST:-}"; for a in "$@"; do printf '%s\\037' "$a"; done; printf '\\036'; } >> calls.log
            case "$*" in
            *headRefOid*) cat context.json ;;
            "pr diff"*) printf 'diff --git a/A b/A\\n--- a/A\\n+++ b/A\\n@@ -1 +1 @@\\n-a\\n+b\\n' ;;
            *) echo "stand-in: no answer" >&2; exit 1 ;;
            esac
            """
        let path = folder.appending(path: "gh")
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path(percentEncoded: false))
        GitHubCLI.setConfiguredExecutable(path.path(percentEncoded: false))
        defer { GitHubCLI.setConfiguredExecutable(nil) }
        try await body()
        let log = (try? String(contentsOf: folder.appending(path: "calls.log"), encoding: .utf8)) ?? ""
        return log.split(separator: "\u{1E}").map { call in
            let fields = call.split(separator: "\u{1F}", omittingEmptySubsequences: false).dropLast().map(String.init)
            return LoggedCall(ghHost: fields.first ?? "", arguments: Array(fields.dropFirst()))
        }
    }

    @Test("REQ-GH-006: Every gh call for a PR names the PR's host") func everyPRCallNamesItsHost() async throws {
        let host = "github.example.com"
        let pr = try AgentTests.pr("https://\(host)/octocat/hello/pull/1")
        let context = ReviewContext(
            pullRequestID: "PR_1", pendingReviewID: "PRR_1", headCommitID: "headhead", viewerLogin: "octocat")
        let target = CommentTarget(path: "A", side: .right, line: 1, startSide: nil, startLine: nil)
        let cli = GitHubCLI()
        let calls = try await loggingGHCalls {
            _ = try? await cli.pullRequest(url: pr.url)
            _ = try? await cli.overview(for: pr)
            _ = try? await cli.addComment(to: pr, body: "Hi")
            _ = try? await cli.fileDiffs(for: pr)
            _ = try? await cli.fileContents(of: pr, path: "A", commitID: "headhead")
            _ = try? await cli.reviewThreads(for: pr)
            _ = try? await cli.reviewContext(for: pr)
            _ = try? await cli.diffAtHead(for: pr)
            _ = try? await cli.baseCommitID(for: pr)
            _ = try? await cli.startReview(on: pr, pullRequestID: "PR_1", commitID: "headhead")
            _ = try? await cli.addReviewThread(on: pr, reviewID: "PRR_1", target: target, body: "Hi")
            _ = try? await cli.reply(on: pr, toThread: "PRRT_1", body: "Hi")
            _ = try? await cli.submitReview(on: pr, context: context, event: .comment, body: "", commitID: "headhead")
            _ = try? await cli.discardReview(on: pr, reviewID: "PRR_1")
            _ = try? await cli.deleteReviewComment(on: pr, commentID: "PRRC_1")
            _ = try? await cli.commits(for: pr)
        }
        // diffAtHead makes three calls: the context, the diff, and the context again.
        #expect(calls.count == 18)
        let unnamed = calls.filter { !$0.names(host) }.map { $0.arguments.prefix(3).joined(separator: " ") }
        #expect(unnamed.isEmpty, "calls that don't name \(host)")
    }

    @Test("REQ-QUE-010: A queue search runs on the host it's given") func searchSetsHost() async throws {
        let calls = try await loggingGHCalls {
            _ = try? await GitHubCLI().searchPullRequests(.reviewRequested, host: "github.example.com")
            _ = try? await GitHubCLI().searchPullRequests(.reviewRequested, host: "github.com")
        }
        #expect(calls.map(\.ghHost) == ["github.example.com", "github.com"])
        #expect(calls.map { Array($0.arguments.prefix(2)) } == [["search", "prs"], ["search", "prs"]])
    }
}
