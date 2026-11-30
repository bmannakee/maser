// The GitHub hosts the review queue reads, and the account it reads each one as.
//
// `gh` can be logged in to several hosts (github.com and a GitHub Enterprise server, say), with several accounts on
// each and one of them active. Run without a host, it picks one by its own rule, and that rule's answer changes when a
// login is added, so the queue names the host of every search (HAZ-32). This file reads `gh auth status --json hosts`,
// decides which hosts the queue searches, and pairs each host with the searches that run there.

import Foundation

/// One account `gh` holds for a host, as `gh auth status --json hosts` reports it.
public struct GitHubLogin: Sendable, Equatable {
    /// The host, lowercased, such as `github.com`.
    public let host: String
    /// The account's login, or `nil` when `gh` didn't name one.
    public let login: String?
    /// Whether it's the account `gh` uses for the host, the one `gh auth switch` picks.
    public let isActive: Bool
    /// Whether `gh` could use the account just now: `success`, or `error` or `timeout` with `error` saying why.
    public let state: String
    /// What went wrong when `state` isn't `success`.
    public let error: String?

    /// Creates a login.
    ///
    /// - Parameters:
    ///   - host: The host; it's lowercased.
    ///   - login: The account's login; blank counts as none.
    ///   - isActive: Whether `gh` uses this account for the host.
    ///   - state: `success`, `error` or `timeout`.
    ///   - error: What went wrong, if anything.
    public init(host: String, login: String?, isActive: Bool, state: String = "success", error: String? = nil) {
        self.host = host.lowercased()
        self.login = login.flatMap { $0.isEmpty ? nil : $0 }
        self.isActive = isActive
        self.state = state
        self.error = error.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Decodes the output of `gh auth status --json hosts`.
    ///
    /// - Parameter data: The JSON, `{"hosts": {"github.com": [{"host": …, "login": …, "active": …, "state": …}]}}`.
    /// - Returns: Every account on every host, hosts in name order.
    /// - Throws: A decoding error if the output isn't that shape.
    public static func decodeList(from data: Data) throws -> [GitHubLogin] {
        /// The command's output.
        struct Status: Decodable {
            let hosts: [String: [Account]]
        }
        /// One account, with only the fields maser uses; anything else `gh` adds is ignored.
        struct Account: Decodable {
            let host: String?
            let login: String?
            let active: Bool?
            let state: String?
            let error: String?
        }
        let status = try JSONDecoder().decode(Status.self, from: data)
        return status.hosts.sorted { $0.key < $1.key }.flatMap { host, accounts in
            accounts.map { account in
                GitHubLogin(
                    host: account.host ?? host, login: account.login, isActive: account.active ?? false,
                    state: account.state ?? "success", error: account.error)
            }
        }
    }
}

/// A host the review queue searches, with the account it searches as.
public struct QueueHost: Hashable, Sendable, Identifiable {
    /// The host, lowercased, such as `github.com` or `github.example.com`.
    public let name: String
    /// The account `gh` uses there, or `nil` when it isn't known.
    public let account: String?
    /// Why the host can't be searched, such as no login; its sections show this instead of searching.
    public let problem: String?

    /// Hosts are identified by name.
    public var id: String { name }

    /// Creates a host.
    ///
    /// - Parameters:
    ///   - name: The host; it's lowercased.
    ///   - account: The account searches run as, if known.
    ///   - problem: Why it can't be searched, if it can't.
    public init(name: String, account: String?, problem: String? = nil) {
        self.name = name.lowercased()
        self.account = account
        self.problem = problem
    }

    /// The host and account, as the queue labels them: `github.com · @octocat`.
    public var label: String {
        account.map { "\(name) · @\($0)" } ?? name
    }

    /// Decides which hosts the queue searches, and as which account.
    ///
    /// The hosts are the configured ones, or else every host `gh` holds a login for, in name order. Hosts that a
    /// search names for itself are added after them. Each gets the account `gh` has active there. A host with no
    /// active account, or one `gh` couldn't use, gets a problem instead of being searched.
    ///
    /// - Parameters:
    ///   - configured: `[github] hosts` from the config, or `nil` when it isn't set.
    ///   - pinned: Hosts named by searches' own `host`, in queue order.
    ///   - logins: What `gh auth status` reported, or `nil` if it failed; then the configured and pinned hosts are
    ///     searched with the account unknown.
    /// - Returns: The hosts, each once, in queue order.
    public static func resolve(configured: [String]?, pinned: [String], logins: [GitHubLogin]?) -> [QueueHost] {
        let loggedIn = (logins ?? []).map(\.host)
        var names: [String] = []
        for name in (configured ?? loggedIn) + pinned {
            let name = name.lowercased()
            if !names.contains(name) { names.append(name) }
        }
        return names.map { name in
            guard let logins else { return QueueHost(name: name, account: nil) }
            guard let active = logins.first(where: { $0.host == name && $0.isActive }) else {
                return QueueHost(
                    name: name, account: nil,
                    problem: "gh isn't logged in to \(name). Run gh auth login --hostname \(name), then refresh.")
            }
            guard active.state == "success" else {
                let account = active.login.map { " as @\($0)" } ?? ""
                let reason = active.error ?? active.state
                return QueueHost(
                    name: name, account: active.login,
                    problem: """
                        gh couldn't use its login to \(name)\(account): \(reason). Check your network, or run \
                        gh auth login --hostname \(name), then refresh.
                        """)
            }
            return QueueHost(name: name, account: active.login)
        }
    }
}

extension PullRequestSearch {
    /// Pairs each host with the searches that run there, host by host.
    ///
    /// A search without its own host runs on every host; one with a host runs only there.
    ///
    /// - Parameters:
    ///   - searches: The searches, in queue order.
    ///   - hosts: The hosts, in queue order.
    /// - Returns: Each host's searches in queue order, hosts in their order.
    public static func plan(_ searches: [PullRequestSearch], on hosts: [QueueHost]) -> [(
        host: QueueHost, search: PullRequestSearch
    )] {
        hosts.flatMap { host in
            searches.filter { $0.host == nil || $0.host == host.name }.map { (host, $0) }
        }
    }
}
