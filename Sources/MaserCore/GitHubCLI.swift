// The app's connection to GitHub: a thin wrapper around the `gh` command-line tool.
//
// `GitHubCLI` finds `gh`, runs it as a subprocess and decodes its output into MaserCore models. This file has the
// read calls for the PR list, overview and diff, plus conversation comments. Review threads and writing reviews live in
// `GitHubCLI+Reviews.swift`.

import Foundation
import Synchronization

/// An error from running `gh` or from the input given to it.
public enum GitHubCLIError: Error, LocalizedError, Equatable {
    /// `gh` isn't in any of `GitHubCLI.searchPaths`, and the login shell couldn't find it either.
    case notInstalled
    /// The `gh` path set in `config.toml` isn't an executable file.
    case configuredPathNotExecutable(String)
    /// `gh` exited with a non-zero status; `stderr` holds its error output.
    case failed(status: Int32, stderr: String)
    /// The URL isn't a pull request URL of the form `https://host/owner/repo/pull/123`.
    case invalidPullRequestURL(String)
    /// GitHub accepted a request but didn't do it, with an explanation for the user.
    case rejected(String)
    /// A file was too big to show in full.
    case fileTooLarge(path: String, bytes: Int)
    /// The PR's head moved after the diff was loaded, so posting would apply to commits the user hasn't seen.
    case headMoved(seen: String, current: String)
    /// `gh` is signed in to a different account than the one shown, or none was shown yet.
    case accountChanged(shown: String?, current: String?)
    /// `gh` didn't finish within the timeout and was stopped. `mayHaveWritten` is true for a call that changes
    /// something on GitHub, which may have happened before it was stopped.
    case timedOut(seconds: Int, mayHaveWritten: Bool)
    /// GitHub won't serve the PR's diff because it's too long, and it couldn't be read from a local clone either.
    case diffTooLarge(repository: String)

    /// A user-facing message; for `failed`, it includes the error output from `gh`.
    public var errorDescription: String? {
        switch self {
        case let .invalidPullRequestURL(url):
            "Not a pull request URL: \(url)"
        case .notInstalled:
            """
            The GitHub CLI (gh) was not found. Install it with `brew install gh` and run `gh auth login`, or set its \
            location in config.toml: gh = "/path/to/gh" under [github].
            """
        case let .configuredPathNotExecutable(path):
            "The gh set in config.toml ([github] gh = \"\(path)\") isn't an executable file."
        case let .failed(status, stderr):
            "gh exited with status \(status): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        case let .rejected(message):
            message
        case let .fileTooLarge(path, bytes):
            "\(path) is too large to show in full (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)))."
        case let .headMoved(seen, current):
            """
            New commits were pushed since this diff loaded (\(seen.prefix(7)) → \(current.prefix(7))), so nothing was \
            posted. Refresh to review them; your text is kept.
            """
        case let .accountChanged(shown, current?):
            """
            gh is signed in as @\(current)\(shown.map { ", not @\($0) as shown" } ?? ""), so nothing was posted. Post \
            again to post as @\(current), or switch accounts with gh auth switch; your text is kept.
            """
        case .accountChanged(_, nil):
            "GitHub didn't say which account gh is signed in to, so nothing was posted. Your text is kept."
        case let .diffTooLarge(repository):
            """
            GitHub won't serve the diff of a PR this large (over 20,000 lines). maser can read it from your own clone of \
            \(repository) instead: add the folder holding the clone to `repositories` under `[agent]` in config.toml, \
            then refresh.
            """
        case let .timedOut(seconds, false):
            "gh didn't answer within \(seconds) seconds, so Maser stopped waiting. Check your network, then try again."
        case let .timedOut(seconds, true):
            """
            gh didn't answer within \(seconds) seconds, so Maser stopped waiting. GitHub may still have received it: \
            refresh and check before posting again. Your text is kept.
            """
        }
    }
}

/// Talks to GitHub through the `gh` CLI, reusing whatever account it is logged in to.
///
/// Credentials stay with `gh`; the app never sees a token. Every call runs `gh` as a subprocess off the main actor.
public struct GitHubCLI: Sendable {
    /// The directories searched for `gh`, in order, before asking the login shell.
    ///
    /// GUI apps don't inherit the shell's `PATH`, so these are the usual install locations: Homebrew, the system,
    /// MacPorts, Nix, user-local installs, and mise and asdf shims. `~` is expanded.
    static let searchPaths = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/opt/local/bin",
        "~/.nix-profile/bin", "/run/current-system/sw/bin", "/nix/var/nix/profiles/default/bin",
        "~/.local/bin", "~/bin", "~/.local/share/mise/shims", "~/.asdf/shims",
    ]

    /// Where `gh` is: the path set in `config.toml` (if any) and the executable found, cached once found.
    private static let location = Mutex<(configured: String?, found: URL?)>((nil, nil))

    /// How long a `gh` call may run before it's stopped, from `config.toml`; slow calls get twice as long.
    private static let timeout = Mutex(Settings.defaults.ghTimeoutSeconds)

    /// Creates a client.
    ///
    /// Finding `gh` is left to the first call, which happens off the main actor.
    public init() {}

    /// Sets the `gh` executable to use instead of searching for one, from `config.toml`.
    ///
    /// - Parameter path: The path to `gh`, with `~` allowed, or `nil` to search the usual places.
    public static func setConfiguredExecutable(_ path: String?) {
        location.withLock { location in
            guard location.configured != path else { return }
            location = (path, nil)
        }
    }

    /// Sets how long a `gh` call may run before it's stopped, from `config.toml`.
    ///
    /// - Parameter seconds: The timeout; a diff or a file's contents get twice as long.
    public static func setTimeout(seconds: Int) {
        timeout.withLock { $0 = seconds }
    }

    /// Whether a `gh` command changes something on GitHub, so a timeout may have stopped it after the change was made.
    ///
    /// - Parameter arguments: The arguments to `gh`.
    /// - Returns: True for a REST call with a method other than GET, or a GraphQL mutation, written `mutation {`,
    ///   `mutation($id: ID!) {` or `mutation Name {`.
    static func isWrite(_ arguments: [String]) -> Bool {
        if let index = arguments.firstIndex(of: "--method"), arguments.indices.contains(index + 1),
            arguments[index + 1].uppercased() != "GET"
        {
            return true
        }
        return arguments.contains { argument in
            guard argument.hasPrefix("query=") else { return false }
            let document = argument.dropFirst("query=".count).drop { $0.isWhitespace }
            guard document.hasPrefix("mutation") else { return false }
            // The keyword, not the start of a longer name.
            let next = document.dropFirst("mutation".count).first
            return next.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true
        }
    }

    /// Returns the `gh` executable, finding it the first time.
    ///
    /// Uses the configured path if there is one. Otherwise it checks `searchPaths`, and then asks the user's login
    /// shell, which knows the `PATH` set up in their shell profile.
    ///
    /// - Returns: The executable's URL.
    /// - Throws: `GitHubCLIError.configuredPathNotExecutable` or `GitHubCLIError.notInstalled`.
    @concurrent
    static func executable() async throws -> URL {
        let (configured, found) = location.withLock { $0 }
        if let found { return found }
        let url: URL
        if let configured {
            let path = NSString(string: configured).expandingTildeInPath
            guard FileManager.default.isExecutableFile(atPath: path) else {
                throw GitHubCLIError.configuredPathNotExecutable(configured)
            }
            url = URL(filePath: path)
        } else if let path = searchPaths.lazy
            .map({ NSString(string: $0).appendingPathComponent("gh") })
            .map({ NSString(string: $0).expandingTildeInPath })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        {
            url = URL(filePath: path)
        } else if let path = await pathFromLoginShell(command: "gh") {
            url = URL(filePath: path)
        } else {
            throw GitHubCLIError.notInstalled
        }
        location.withLock { location in
            // Keep it only if the config didn't change meanwhile.
            if location.configured == configured { location.found = url }
        }
        return url
    }

    /// The path of the `gh` executable, for git's credential helper.
    ///
    /// - Returns: The absolute path.
    /// - Throws: The errors from `executable()`.
    public static func executablePath() async throws -> String {
        try await executable().path(percentEncoded: false)
    }

    /// Asks the user's login shell where a command is, giving up after five seconds.
    ///
    /// - Parameter command: The command's name, such as `gh`.
    /// - Returns: The absolute path of the executable, or `nil` if the shell doesn't find one.
    static func pathFromLoginShell(command: String) async -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        guard
            let result = try? await Subprocess.run(
                URL(filePath: shell), ["-l", "-c", "command -v \(command)"], timeout: .seconds(5)),
            result.status == 0
        else { return nil }
        // Shell profiles can print other things; the answer is the last line that's an executable path.
        return String(decoding: result.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a pull request search on one host, such as one section of the review queue.
    ///
    /// `gh search prs` has no host flag, so the host goes in `GH_HOST`. Without it `gh` would pick a host by its own
    /// rule, which changes when the user logs in to another host (HAZ-32).
    ///
    /// - Parameters:
    ///   - search: The search; open PRs only unless its query picks a state.
    ///   - host: The host to search, such as `github.com`.
    ///   - limit: The most PRs to return.
    /// - Returns: The PRs in the order `gh search prs` returns them.
    /// - Throws: `GitHubCLIError.failed` if `gh` fails, for example on a query GitHub can't parse, or a decoding error
    ///   if its output isn't the expected JSON.
    @concurrent
    public func searchPullRequests(_ search: PullRequestSearch, host: String, limit: Int = 100) async throws
        -> [PullRequest]
    {
        try PullRequest.decodeList(
            from: await run(Self.searchArguments(for: search, limit: limit), environment: ["GH_HOST": host]))
    }

    /// Lists the accounts `gh` is logged in with, on every host.
    ///
    /// `gh` checks each account's token as it answers, so a host it can't reach comes back with an error state rather
    /// than failing the call.
    ///
    /// - Returns: Every account on every host, from `gh auth status --json hosts`.
    /// - Throws: `GitHubCLIError.failed` if `gh` fails, for example a `gh` too old to have `--json` here, or a decoding
    ///   error if its output isn't the expected JSON.
    @concurrent
    public func logins() async throws -> [GitHubLogin] {
        try GitHubLogin.decodeList(from: await run(["auth", "status", "--json", "hosts"]))
    }

    /// The `gh` arguments for a pull request search.
    ///
    /// The search's words go after `--`, so a word such as `-label:wip` isn't taken for a flag.
    ///
    /// - Parameters:
    ///   - search: The search.
    ///   - limit: The most PRs to return.
    /// - Returns: The arguments, starting with `search prs`.
    static func searchArguments(for search: PullRequestSearch, limit: Int) -> [String] {
        ["search", "prs", "--limit", String(limit), "--json", PullRequest.jsonFields, "--"] + search.searchWords
    }

    /// Looks up a single PR from its web URL, e.g. `https://github.com/owner/repo/pull/123`.
    ///
    /// The repository comes from the URL's path, since `gh pr view` doesn't report it.
    ///
    /// - Parameter url: The PR's web URL; trailing path components like `/files` are allowed.
    /// - Returns: The pull request.
    /// - Throws: `GitHubCLIError.invalidPullRequestURL` if `url` isn't a PR URL, `GitHubCLIError.failed` if `gh` fails
    ///   (for example, when the PR doesn't exist), or a decoding error if its output isn't the expected JSON.
    @concurrent
    public func pullRequest(url: URL) async throws -> PullRequest {
        guard let nameWithOwner = PullRequest.nameWithOwner(fromURL: url) else {
            throw GitHubCLIError.invalidPullRequestURL(url.absoluteString)
        }
        /// The fields requested from `gh pr view --json`.
        struct View: Decodable {
            let number: Int
            let title: String
            let url: URL
            let author: PullRequest.Author
            let updatedAt: Date
            let isDraft: Bool
        }
        let data = try await run([
            "pr", "view", url.absoluteString,
            "--json", "number,title,url,author,updatedAt,isDraft",
        ])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let view = try decoder.decode(View.self, from: data)
        return PullRequest(
            number: view.number,
            title: view.title,
            url: view.url,
            repository: .init(name: String(nameWithOwner.split(separator: "/")[1]), nameWithOwner: nameWithOwner),
            author: view.author,
            updatedAt: view.updatedAt,
            isDraft: view.isDraft
        )
    }

    /// Fetches a PR's description, discussion, reviews, mergeability and CI status.
    ///
    /// One GraphQL call usually gets everything. When a PR has more comments, reviews or checks than fit in one page,
    /// that list is then fetched in full.
    ///
    /// - Parameter pr: The pull request to load.
    /// - Returns: The PR's overview.
    /// - Throws: `GitHubCLIError.failed` if `gh` fails, `PullRequestOverview.NotFound` if GitHub returns no such PR, or
    ///   a decoding error if the response isn't the expected JSON.
    @concurrent
    public func overview(for pr: PullRequest) async throws -> PullRequestOverview {
        let variables = try repoVariables(pr)
        let data = try await graphQL(PullRequestOverview.query, host: pr.host, strings: variables, ints: ["number": pr.number])
        var overview = try PullRequestOverview.decode(from: data)
        for list in PullRequestOverview.PagedList.allCases where overview.incompleteLists.contains(list) {
            let (query, jq) = PullRequestOverview.pagedQuery(for: list)
            let lines = try await graphQL(
                query, host: pr.host, paginate: true, jq: jq, strings: variables, ints: ["number": pr.number])
            try overview.replace(list, withLines: lines)
        }
        return overview
    }

    /// Posts a comment to the PR's conversation.
    ///
    /// - Parameters:
    ///   - pr: The pull request to comment on.
    ///   - body: The comment's Markdown source.
    /// - Throws: `GitHubCLIError.failed` if `gh` fails, for example when the PR is locked.
    @concurrent
    public func addComment(to pr: PullRequest, body: String) async throws {
        _ = try await run([
            "api", "--hostname", pr.host, "--method", "POST",
            "repos/\(pr.repository.nameWithOwner)/issues/\(pr.number)/comments",
            // -f sends the text as-is (-F would treat a leading "@" as a file to read).
            "-f", "body=\(body)",
        ])
    }

    /// Fetches the PR's full diff, split into files.
    ///
    /// - Parameter pr: The pull request whose diff to load.
    /// - Returns: One `FileDiff` per changed file, in diff order.
    /// - Throws: `GitHubCLIError.failed` if `gh` fails, for example when the diff is too large for GitHub to serve.
    @concurrent
    public func fileDiffs(for pr: PullRequest) async throws -> [FileDiff] {
        do {
            let data = try await run(
                [
                    "pr", "diff", String(pr.number),
                    "--repo", "\(pr.host)/\(pr.repository.nameWithOwner)",
                    "--color", "never",
                ], slow: true)
            return DiffParser.parse(String(decoding: data, as: UTF8.self))
        } catch GitHubCLIError.failed(_, let stderr) where Self.isDiffTooLarge(stderr) {
            throw GitHubCLIError.diffTooLarge(repository: pr.repository.nameWithOwner)
        }
    }

    /// Whether the error output of `gh pr diff` says GitHub refused the diff for its length.
    ///
    /// GitHub answers `HTTP 406: Sorry, the diff exceeded the maximum number of lines (20000)` with
    /// `PullRequest.diff too_large`.
    ///
    /// - Parameter stderr: What `gh` wrote to standard error.
    /// - Returns: True if the diff was refused as too large.
    static func isDiffTooLarge(_ stderr: String) -> Bool {
        stderr.contains("too_large") || stderr.contains("exceeded the maximum number of lines")
    }

    /// Fetches a file's contents as of a commit.
    ///
    /// - Parameters:
    ///   - pr: The pull request whose repository holds the file.
    ///   - path: The file's path, relative to the repository root.
    ///   - commitID: The commit to read the file at, such as `ReviewContext.headCommitID`.
    ///   - maxBytes: The largest file to accept.
    /// - Returns: The file's text, decoded as UTF-8.
    /// - Throws: `GitHubCLIError.fileTooLarge` above `maxBytes`, or `GitHubCLIError.failed` if `gh` fails, for example
    ///   when the path isn't a file at that commit.
    @concurrent
    public func fileContents(
        of pr: PullRequest, path: String, commitID: String, maxBytes: Int = 4_000_000
    ) async throws -> String {
        // Encode each path component, so names with spaces, `#` or `?` stay part of the path.
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#;")
        let encodedPath = path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        let data = try await run(
            [
                "api", "--hostname", pr.host,
                "-H", "Accept: application/vnd.github.raw+json",
                "repos/\(pr.repository.nameWithOwner)/contents/\(encodedPath)?ref=\(commitID)",
            ], slow: true)
        guard data.count <= maxBytes else { throw GitHubCLIError.fileTooLarge(path: path, bytes: data.count) }
        return String(decoding: data, as: UTF8.self)
    }

    /// Runs `gh` with `arguments` and waits for it to exit.
    ///
    /// The wait doesn't tie up a thread, so many `gh` processes can run at once without starving other async work.
    /// A call that runs past the timeout is stopped (HAZ-12).
    ///
    /// - Parameters:
    ///   - arguments: The arguments to pass to `gh`, not including the executable.
    ///   - slow: Whether the call fetches something large, such as a diff, and gets twice the timeout.
    ///   - environment: Variables to set for `gh`, such as `GH_HOST`, on top of maser's own.
    /// - Returns: Everything `gh` wrote to standard output.
    /// - Throws: `GitHubCLIError.timedOut` if it ran past the timeout, `GitHubCLIError.failed` with `gh`'s standard error
    ///   if it exits with a non-zero status, the errors from `executable()` if `gh` can't be found, or the error from
    ///   `Process.run()` if it can't be launched.
    @concurrent
    func run(_ arguments: [String], slow: Bool = false, environment: [String: String] = [:]) async throws -> Data {
        let seconds = Self.timeout.withLock { $0 } * (slow ? 2 : 1)
        let result = try await Subprocess.run(
            try await Self.executable(), arguments, timeout: .seconds(seconds), environment: environment)
        if result.timedOut {
            throw GitHubCLIError.timedOut(seconds: seconds, mayHaveWritten: Self.isWrite(arguments))
        }
        guard result.status == 0 else {
            throw GitHubCLIError.failed(status: result.status, stderr: String(decoding: result.stderr, as: UTF8.self))
        }
        return result.stdout
    }
}

/// Runs a subprocess and collects its output without blocking a thread while it runs.
enum Subprocess {
    /// What a finished subprocess produced.
    struct Result: Sendable {
        /// The exit status; for a process killed by a signal, the signal number.
        let status: Int32
        let stdout: Data
        let stderr: Data
        /// Whether it was stopped for running past its timeout.
        var timedOut = false
    }

    /// Runs an executable to completion.
    ///
    /// Both output pipes are drained as data arrives, so a process with lots of output can't stall on a full pipe.
    ///
    /// - Parameters:
    ///   - executable: The program to run.
    ///   - arguments: Its arguments.
    ///   - timeout: How long to let it run before terminating it, or `nil` for no limit.
    ///   - killGrace: How long a timed-out process gets to quit before it's killed, and how long its output pipes are
    ///     then waited for, in case a child process still holds them.
    ///   - environment: Variables to set on top of this process's environment.
    /// - Returns: The exit status, everything written to standard output and standard error, and whether it timed out.
    /// - Throws: The error from `Process.run()` if the program can't be launched.
    static func run(
        _ executable: URL, _ arguments: [String], timeout: Duration? = nil, killGrace: Duration = .seconds(2),
        environment: [String: String] = [:]
    ) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let output = Output()
        // Three things must finish before the result is ready: end of standard output, end of standard error, and exit.
        let completion = Completion(waitingFor: 3)
        for (pipe, isStdout) in [(stdout, true), (stderr, false)] {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    completion.done()
                } else {
                    output.append(data, toStdout: isStdout)
                }
            }
        }
        process.terminationHandler = { _ in completion.done() }

        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        let stopped = Mutex(false)
        let timer = timeout.map { timeout in
            Task {
                try await Task.sleep(for: timeout)
                stopped.withLock { $0 = true }
                process.terminate()
                // A process can catch or ignore SIGTERM; SIGKILL can't be.
                try await Task.sleep(for: killGrace)
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                // A child that inherited the pipes, such as a credential helper, can hold them open after the process
                // is gone, so stop waiting for them.
                try await Task.sleep(for: killGrace)
                completion.finish()
            }
        }
        await completion.wait()
        timer?.cancel()
        for pipe in [stdout, stderr] { pipe.fileHandleForReading.readabilityHandler = nil }
        let (out, err) = output.contents
        // Reading the status of a process still running raises an exception; SIGKILL makes that all but impossible.
        guard !process.isRunning else { return Result(status: SIGKILL, stdout: out, stderr: err, timedOut: true) }
        // Once the timer has fired, any end but a clean exit counts as the timeout's doing, including a process that
        // caught SIGTERM and exited with its own status. A clean exit just as the timer fired is a real answer.
        let exitedCleanly = process.terminationReason == .exit && process.terminationStatus == 0
        let timedOut = stopped.withLock { $0 } && !exitedCleanly
        return Result(status: process.terminationStatus, stdout: out, stderr: err, timedOut: timedOut)
    }

    /// Counts down what a run waits for, and resumes the waiting call once: when all of it has finished, or when the
    /// run gives up on it.
    ///
    /// `@unchecked Sendable` is safe because every access to the state holds `lock`.
    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        /// How many things haven't finished.
        private var remaining: Int
        /// Whether the wait is over.
        private var isFinished = false
        /// The call waiting, once it has started waiting.
        private var continuation: CheckedContinuation<Void, Never>?

        /// Creates a completion waiting for a number of things.
        ///
        /// - Parameter count: How many calls to `done()` end the wait.
        init(waitingFor count: Int) { remaining = count }

        /// Marks one thing finished, ending the wait when it's the last.
        func done() {
            let isLast = lock.withLock {
                remaining -= 1
                return remaining == 0
            }
            if isLast { finish() }
        }

        /// Ends the wait now, whatever hasn't finished; later calls do nothing.
        func finish() {
            let waiting: CheckedContinuation<Void, Never>?? = lock.withLock {
                guard !isFinished else { return nil }
                isFinished = true
                defer { continuation = nil }
                return .some(continuation)
            }
            waiting??.resume()
        }

        /// Waits until `finish()` runs, returning at once if it already has.
        func wait() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let finished = lock.withLock {
                    if isFinished { return true }
                    self.continuation = continuation
                    return false
                }
                if finished { continuation.resume() }
            }
        }
    }

    /// Output collected from the pipes' handlers, which run on arbitrary threads.
    ///
    /// `@unchecked Sendable` is safe because every access to the buffers holds `lock`.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var stdout = Data()
        private var stderr = Data()

        /// Appends a chunk read from one of the pipes.
        func append(_ data: Data, toStdout: Bool) {
            lock.withLock {
                if toStdout { stdout.append(data) } else { stderr.append(data) }
            }
        }

        /// Everything collected so far from standard output and standard error.
        var contents: (Data, Data) { lock.withLock { (stdout, stderr) } }
    }
}
