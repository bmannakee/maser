// Tests for the review queue's hosts: reading `gh auth status`, choosing hosts, and sections on more than one host.
//
// `gh` can be logged in to several hosts; the queue searches each one by name and labels its sections, so a second
// login can't quietly change what the queue reads (HAZ-32).

import Foundation
import Testing

@testable import MaserCore

/// Tests for `GitHubLogin`, `QueueHost`, and queue sections across hosts.
struct QueueHostTests {
    /// `gh auth status --json hosts` with two hosts, two accounts on one, and a third host whose check failed.
    static let status = #"""
        {"hosts":{"github.com":[{"state":"success","active":true,"host":"github.com","login":"octocat",
        "tokenSource":"keyring","scopes":"gist, read:org, repo","gitProtocol":"ssh"}],
        "github.example.com":[{"state":"success","active":false,"host":"github.example.com","login":"octo-old",
        "tokenSource":"keyring","gitProtocol":"https"},{"state":"success","active":true,"host":"github.example.com",
        "login":"octo-work","tokenSource":"keyring","gitProtocol":"https"}],
        "ghe.down.example":[{"state":"error","error":"Get \"https://ghe.down.example/api/v3/\": dial tcp: lookup ghe.down.example: no such host",
        "active":true,"host":"ghe.down.example","login":"","tokenSource":"default","gitProtocol":"https"}]}}
        """#

    /// A PR on a host, for the sections.
    static func pr(_ host: String, _ number: Int) throws -> PullRequest {
        try AgentTests.pr("https://\(host)/octocat/hello/pull/\(number)")
    }

    @Test("REQ-QUE-010: Reads gh's logins on every host") func decodesLogins() throws {
        let logins = try GitHubLogin.decodeList(from: Data(Self.status.utf8))
        #expect(logins.map(\.host) == ["ghe.down.example", "github.com", "github.example.com", "github.example.com"])
        let down = try #require(logins.first)
        #expect(down.login == nil && down.isActive && down.state == "error")
        #expect(down.error?.contains("no such host") == true)
        #expect(logins.filter(\.isActive).map(\.login) == [nil, "octocat", "octo-work"])
    }

    @Test("REQ-QUE-010: By default the queue searches every host gh is logged in to, as its active account")
    func defaultHostsAreEveryLogin() throws {
        let logins = try GitHubLogin.decodeList(from: Data(Self.status.utf8))
        let hosts = QueueHost.resolve(configured: nil, pinned: [], logins: logins)
        #expect(hosts.map(\.name) == ["ghe.down.example", "github.com", "github.example.com"])
        #expect(hosts.map(\.account) == [nil, "octocat", "octo-work"])
        #expect(hosts[1].problem == nil && hosts[2].problem == nil)
        #expect(hosts[2].label == "github.example.com · @octo-work")
        // A host gh can't use is listed with why, not dropped.
        #expect(hosts[0].problem?.contains("no such host") == true)
        #expect(hosts[0].problem?.contains("gh auth login --hostname ghe.down.example") == true)
    }

    @Test("REQ-QUE-010: Configured hosts replace the default, and a search's own host is added")
    func configuredAndPinnedHosts() throws {
        let logins = try GitHubLogin.decodeList(from: Data(Self.status.utf8))
        let hosts = QueueHost.resolve(
            configured: ["GitHub.example.com", "ghe.other.example"], pinned: ["github.com", "github.example.com"],
            logins: logins)
        #expect(hosts.map(\.name) == ["github.example.com", "ghe.other.example", "github.com"])
        #expect(hosts[0].account == "octo-work" && hosts[0].problem == nil)
        #expect(hosts[1].problem?.hasPrefix("gh isn't logged in to ghe.other.example.") == true)
        #expect(hosts[2].account == "octocat")

        // Without gh's answer, the configured hosts are still searched, with the account unknown.
        let unknown = QueueHost.resolve(configured: ["github.example.com"], pinned: [], logins: nil)
        #expect(unknown == [QueueHost(name: "github.example.com", account: nil)])
        #expect(QueueHost.resolve(configured: nil, pinned: [], logins: nil).isEmpty)
        #expect(QueueHost.resolve(configured: nil, pinned: [], logins: []).isEmpty)
    }

    @Test("REQ-QUE-010: Each host runs the searches without a host, and a search with one runs only there")
    func plansSearchesPerHost() {
        let hosts = [QueueHost(name: "github.com", account: "a"), QueueHost(name: "github.example.com", account: "b")]
        let mine = PullRequestSearch(name: "maser", query: "repo:bmannakee/maser", host: "GitHub.com")
        let plan = PullRequestSearch.plan([.reviewRequested, mine, .yours], on: hosts)
        #expect(plan.map(\.host.name) == ["github.com", "github.com", "github.com", "github.example.com", "github.example.com"])
        #expect(plan.map(\.search.name) == ["Review requested", "maser", "Yours", "Review requested", "Yours"])
    }

    @Test("REQ-QUE-011: Sections on different hosts are told apart, and keep their own PRs")
    func sectionsPerHost() throws {
        let dotCom = QueueSection(search: .reviewRequested, host: "github.com", prs: [try Self.pr("github.com", 1)])
        let work = QueueSection(
            search: .reviewRequested, host: "GitHub.example.com", prs: [try Self.pr("github.example.com", 1)])
        #expect(dotCom.id != work.id)
        #expect(work.host == "github.example.com")
        // The same number on two hosts is two PRs.
        let shown = QueueSection.displayed([dotCom, work])
        #expect(shown.map { $0.prs?.count } == [1, 1])
    }

    @Test("REQ-QUE-008, REQ-QUE-011: No reviews requested only when every host's search found none")
    func reviewRequestStatusOnEveryHost() throws {
        let clear = QueueSection(search: .reviewRequested, host: "github.com", prs: [])
        let failed = QueueSection(search: .reviewRequested, host: "github.example.com", prs: [], error: "HTTP 502")
        let waiting = QueueSection(
            search: .reviewRequested, host: "github.example.com", prs: [try Self.pr("github.example.com", 3)])
        let notLoaded = QueueSection(search: .reviewRequested, host: "github.example.com", prs: nil)
        #expect(QueueSection.reviewRequestStatus(in: [clear, failed]) == .failed("HTTP 502"))
        #expect(QueueSection.reviewRequestStatus(in: [failed, clear]) == .failed("HTTP 502"))
        #expect(QueueSection.reviewRequestStatus(in: [clear, waiting]) == .waiting(1))
        #expect(QueueSection.reviewRequestStatus(in: [clear, notLoaded]) == .unknown)
        let otherClear = QueueSection(search: .reviewRequested, host: "github.example.com", prs: [])
        #expect(QueueSection.reviewRequestStatus(in: [clear, otherClear]) == .clear)
    }

    @Test("REQ-QUE-009, REQ-QUE-011: The next review comes from any host's Review requested")
    func nextReviewOnEveryHost() throws {
        let dotComPR = try Self.pr("github.com", 1)
        let workPR = try Self.pr("github.example.com", 2)
        let dotCom = QueueSection(search: .reviewRequested, host: "github.com", prs: [dotComPR])
        let work = QueueSection(search: .reviewRequested, host: "github.example.com", prs: [workPR])
        var next = NextReview()
        #expect(next.target(in: [dotCom, work]) == dotComPR.id)
        next.submitted(dotComPR.id)
        #expect(next.target(in: [dotCom, work]) == workPR.id)
        next.submitted(workPR.id)
        #expect(next.target(in: [dotCom, work]) == nil)

        // A failed search on one host keeps that host's reviewed PRs, and doesn't keep the other host's.
        let workFailed = QueueSection(search: .reviewRequested, host: "github.example.com", prs: nil, error: "HTTP 502")
        let dotComEmpty = QueueSection(search: .reviewRequested, host: "github.com", prs: [])
        next.loaded([dotComEmpty, workFailed])
        #expect(next.reviewed == [workPR.id])
    }

    @Test("REQ-QUE-010, REQ-CFG-005: Reads the queue's hosts and a search's own host")
    func readsHosts() throws {
        let result = try Settings.load(
            toml: """
                [github]
                hosts = ["GitHub.example.com", "github.com", "github.com"]

                [queue]
                searches = [
                  { name = "maser", query = "repo:bmannakee/maser", host = "github.com" },
                  { name = "Work", query = "org:my-org" },
                ]
                """)
        #expect(result.problems.isEmpty)
        #expect(result.settings.githubHosts == ["github.example.com", "github.com"])
        #expect(result.settings.queueSearches.suffix(2).map(\.host) == ["github.com", nil])
        #expect(Settings.defaults.githubHosts == nil)
    }

    @Test("REQ-QUE-010, REQ-CFG-002: Reports hosts that aren't host names")
    func reportsBadHosts() throws {
        let result = try Settings.load(
            toml: """
                [github]
                hosts = ["https://github.com", "github.example.com"]

                [queue]
                searches = [{ name = "maser", query = "repo:bmannakee/maser", host = "github.com/bmannakee" }]
                """)
        #expect(result.settings.githubHosts == ["github.example.com"])
        #expect(result.settings.queueSearches.last?.host == nil)
        #expect(result.problems.count == 2)
        #expect(result.problems.first?.contains("\"https://github.com\" isn't a host name") == true)

        let empty = try Settings.load(toml: "[github]\nhosts = []\n")
        #expect(empty.settings.githubHosts == nil)
        #expect(empty.problems == ["[github] hosts: no hosts listed, so the queue searches every host gh is logged in to"])
        let wrongType = try Settings.load(toml: "[github]\nhosts = \"github.com\"\n")
        #expect(wrongType.problems.count == 1)
    }
}
