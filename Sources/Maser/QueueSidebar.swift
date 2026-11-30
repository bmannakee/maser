// The review queue: the main window's sidebar.
//
// Lists open PRs in sections, one per search on each host: review requested, yours, involving you, and any searches
// from `config.toml`, with a filter box on top. Under it, the hosts searched and the account on each, because `gh`
// can be logged in to more than one (HAZ-32). The sections live in `ReviewQueue`, shared by every main window, so a
// new window (such as the one a Dock click opens) shows the last results at once. `MainView` owns the selection, filter
// and focus, and handles the queue's keys.

import MaserCore
import Observation
import SwiftUI

/// The queue's searches and their results, shared by every main window and kept between them.
@MainActor @Observable
final class ReviewQueue {
    /// The app's single queue.
    static let shared = ReviewQueue()

    /// One section per search on each host, in queue order, before de-duplication and filtering; `nil` before the
    /// first load.
    private(set) var sections: [QueueSection]?
    /// The hosts the last load searched, with the account on each, in queue order.
    private(set) var hosts: [QueueHost] = []
    /// What went wrong asking `gh` which hosts and accounts it has, if anything.
    private(set) var hostsError: String?
    /// Whether a load is in progress.
    private(set) var isLoading = false
    /// When the sections last loaded.
    ///
    /// A section with an error kept older results; one without is from this load.
    private(set) var loadedAt: Date?
    /// Counts finished loads, so windows can act on each one even when the results haven't changed.
    private(set) var loads = 0
    /// The settings the load in progress is running with, if any.
    private var loadingConfig: Config?
    /// The settings the last load ran with.
    private var loadedConfig: Config?
    /// Set when the settings change during a load, so it runs again with the new ones.
    private var needsReload = false

    /// The settings a load depends on, so a change to them reloads the queue.
    struct Config: Equatable {
        /// The searches, in queue order.
        let searches: [PullRequestSearch]
        /// `[github] hosts`, or `nil` for every host `gh` is logged in to.
        let hosts: [String]?

        /// The settings in `config.toml` now.
        @MainActor static var current: Config {
            let settings = ConfigStore.shared.settings
            return Config(searches: settings.queueSearches, hosts: settings.githubHosts)
        }
    }

    /// Only `shared` exists.
    private init() {}

    /// Runs the configured searches on each host in parallel, keeping the current results on screen meanwhile.
    ///
    /// A search that fails keeps its last results and shows the error; the others still update.
    ///
    /// - Parameter maxAge: Skip the fetch if the queue loaded less than this many seconds ago with the same settings;
    ///   `0` always fetches.
    func refresh(maxAge: TimeInterval = 0) async {
        guard !isLoading else {
            needsReload = needsReload || Config.current != loadingConfig
            return
        }
        if let loadedAt, Date.now.timeIntervalSince(loadedAt) < maxAge, Config.current == loadedConfig { return }
        isLoading = true
        defer {
            isLoading = false
            loadingConfig = nil
        }
        repeat {
            needsReload = false
            let config = Config.current
            loadingConfig = config
            await load(config)
            loadedConfig = config
        } while needsReload
    }

    /// Finds the hosts to search, runs the searches on each, and replaces the sections with their results.
    ///
    /// A host that can't be searched, such as one `gh` isn't logged in to, shows why in its sections and keeps their
    /// last results, as a failed search does.
    ///
    /// - Parameter config: The searches and hosts from the config.
    private func load(_ config: Config) async {
        let cli = GitHubCLI()
        var logins: [GitHubLogin]?
        var loginsError: String?
        do { logins = try await cli.logins() } catch { loginsError = error.localizedDescription }
        let hosts = QueueHost.resolve(
            configured: config.hosts, pinned: config.searches.compactMap(\.host), logins: logins)
        let previous = Dictionary((sections ?? []).map { ($0.id, $0.prs) }, uniquingKeysWith: { first, _ in first })

        guard !hosts.isEmpty else {
            let error =
                loginsError.map {
                    "Couldn't ask gh which hosts it's logged in to: \($0) Set hosts under [github] in config.toml."
                }
                ?? "gh isn't logged in to any GitHub host. Run gh auth login in Terminal, then refresh."
            hostsError = error
            self.hosts = []
            // Keep what was found before, marked as not current.
            sections = sections?.map { QueueSection(search: $0.search, host: $0.host, prs: $0.prs, error: error) }
            finishLoad()
            return
        }
        hostsError = loginsError.map { "Couldn't ask gh which account it uses on each host: \($0)" }
        self.hosts = hosts

        let plan = PullRequestSearch.plan(config.searches, on: hosts)
        let results = await withTaskGroup(of: (Int, Result<[PullRequest], any Error>).self) { group in
            for (index, entry) in plan.enumerated() where entry.host.problem == nil {
                group.addTask {
                    do {
                        return (index, .success(try await cli.searchPullRequests(entry.search, host: entry.host.name)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var results: [Int: Result<[PullRequest], any Error>] = [:]
            for await (index, result) in group { results[index] = result }
            return results
        }
        sections = plan.enumerated().map { index, entry in
            let (host, search) = entry
            let id = QueueSection(search: search, host: host.name, prs: nil).id
            switch results[index] {
            case let .success(prs): return QueueSection(search: search, host: host.name, prs: prs)
            case let .failure(error):
                return QueueSection(
                    search: search, host: host.name, prs: previous[id] ?? nil, error: error.localizedDescription)
            case nil:
                return QueueSection(search: search, host: host.name, prs: previous[id] ?? nil, error: host.problem)
            }
        }
        finishLoad()
    }

    /// Marks a load finished, so windows act on it.
    private func finishLoad() {
        loadedAt = .now
        loads += 1
    }
}

/// The parts of the queue sidebar that take keyboard focus.
enum QueueFocus: Hashable {
    /// The list of PRs.
    case list
    /// The filter box.
    case filter
}

/// The queue's sections as a sidebar list, with a filter box and the queue's toolbar buttons.
struct QueueSidebar: View {
    /// The sections as shown, already de-duplicated and filtered; `nil` before the first load.
    let sections: [QueueSection]?
    @Binding var selection: Set<PullRequest.ID>
    @Binding var filter: String
    var focus: FocusState<QueueFocus?>.Binding
    /// The PR showing in the detail column, marked in the list.
    let openID: PullRequest.ID?
    /// Opens PRs: in the detail column, or with `newWindow` each in a window of its own.
    let open: (_ prs: [PullRequest], _ newWindow: Bool) -> Void

    private let queue = ReviewQueue.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            hostsBar
            content
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Open Pull Request…", systemImage: "plus") {
                    openWindow(id: OpenPullRequestView.windowID)
                }
                .help("Open Pull Request…", .openPullRequest)
                Button("Refresh Pull Requests", systemImage: "arrow.clockwise") {
                    Task { await queue.refresh() }
                }
                .help("Refresh Pull Requests", .refresh)
                .disabled(queue.isLoading)
            }
        }
    }

    /// The filter box.
    ///
    /// Return goes back to the list; Esc clears the filter and goes back to the list.
    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
            TextField("Filter", text: $filter)
                .textFieldStyle(.plain)
                .focused(focus, equals: .filter)
                .onSubmit { focus.wrappedValue = .list }
                .onExitCommand {
                    filter = ""
                    focus.wrappedValue = .list
                }
            if queue.isLoading {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .help("Filter by title, repository, author or #number", .filter)
    }

    /// The hosts searched and the account on each, so a queue read from an unexpected host or account shows it.
    ///
    /// Shown whenever the queue knows its hosts, even with one, because which host `gh` picks changes with its logins.
    @ViewBuilder
    private var hostsBar: some View {
        if !queue.hosts.isEmpty || queue.hostsError != nil {
            let text = queue.hosts.map(\.label).joined(separator: ", ")
            VStack(alignment: .leading, spacing: 2) {
                ForEach(queue.hosts) { host in
                    Label(host.label, systemImage: "server.rack")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(
                            host.account == nil
                                ? "Searched on \(host.name); gh didn't say which account."
                                : "Searched on \(host.name) as @\(host.account ?? ""), the account gh has active there.")
                }
                if let error = queue.hostsError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").lineLimit(3)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .shownText("queue-hosts", text + (queue.hostsError.map { " | \($0)" } ?? ""))
            Divider()
        }
    }

    /// Whether the queue searched more than one host, so each section's heading names its host.
    private var namesHosts: Bool {
        Set((queue.sections ?? []).map(\.host)).count > 1
    }

    /// The sections, or a progress or empty state.
    @ViewBuilder
    private var content: some View {
        if let sections, !sections.isEmpty {
            list(sections)
        } else if sections != nil, !filter.isEmpty {
            ContentUnavailableView.search(text: filter).frame(maxHeight: .infinity)
        } else if sections != nil {
            emptyQueue
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// What the queue shows when every search found nothing: the searches it ran, each with a count of 0.
    ///
    /// The headings sit where the sections would, so the sidebar stays quiet and the detail column does the talking.
    /// A queue with no searches at all says how to add some.
    @ViewBuilder
    private var emptyQueue: some View {
        let searched = queue.sections ?? []
        if searched.isEmpty, queue.hostsError != nil {
            // The hosts bar above says what went wrong.
            Spacer()
        } else if searched.isEmpty {
            Text(Self.noSearchesHint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .shownText("queue-empty", Self.noSearchesHint)
        } else {
            let names = searched.map(\.search.name).joined(separator: ", ")
            List {
                ForEach(searched) { section in
                    Section {
                    } header: {
                        SectionHeader(section: section, namesHost: namesHosts, count: 0)
                    }
                }
            }
            .listStyle(.sidebar)
            .shownText("queue-empty", names)
        }
    }

    /// What an empty queue with no searches says.
    static let noSearchesHint = "The queue has no searches. Add some under [queue] in config.toml."

    /// The sections as a selectable list.
    ///
    /// Return or double-click opens the selected PRs; ⌥ with either opens each in a new window.
    ///
    /// - Parameter sections: The sections to show.
    /// - Returns: The list.
    private func list(_ sections: [QueueSection]) -> some View {
        let prs = sections.flatMap { $0.prs ?? [] }
        let chosen = { (ids: Set<PullRequest.ID>) in prs.filter { ids.contains($0.id) } }
        return ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(sections) { section in
                    Section {
                        if let error = section.error {
                            Label("Couldn't search: \(error)", systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .selectionDisabled()
                        }
                        ForEach(section.prs ?? []) { pr in
                            PullRequestRow(pr: pr, isOpen: pr.id == openID)
                        }
                    } header: {
                        SectionHeader(section: section, namesHost: namesHosts, count: section.prs?.count ?? 0)
                    }
                }
            }
            .listStyle(.sidebar)
            .focused(focus, equals: .list)
            .contextMenu(forSelectionType: PullRequest.ID.self) { ids in
                Button("Review") { open(chosen(ids), false) }
                Button("Open in New Window") { open(chosen(ids), true) }
                // A PR's ID is its github.com URL.
                Button("Open on GitHub") { ids.forEach { openURL($0) } }
            } primaryAction: { ids in
                // Double-click or Return.
                open(chosen(ids), NSEvent.modifierFlags.contains(.option))
            }
            .onChange(of: selection) { _, ids in
                if ids.count == 1, let id = ids.first { proxy.scrollTo(id) }
            }
        }
    }
}

/// A section's heading: its name, its host when the queue has more than one, how many PRs it shows, and its query and
/// host as a tooltip.
private struct SectionHeader: View {
    let section: QueueSection
    /// Whether to name the host, because the queue searched more than one.
    let namesHost: Bool
    let count: Int

    var body: some View {
        HStack {
            Text(section.search.name)
            if namesHost {
                Text(section.host).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text("\(count)").foregroundStyle(.tertiary)
        }
        .help("\(section.search.query) on \(section.host)")
        .shownText(
            "queue-section \(section.id)",
            namesHost ? "\(section.search.name) \(section.host)" : section.search.name)
    }
}

/// One PR in the queue: title, draft marker, and repository, number, author and last update.
private struct PullRequestRow: View {
    let pr: PullRequest
    /// Whether the PR is the one showing in the detail column.
    let isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(pr.title).font(.headline).lineLimit(2)
                if pr.isDraft {
                    Text("Draft").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("\(pr.repository.nameWithOwner) #\(pr.number) · \(pr.author.login)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("updated \(pr.updatedAt, style: .relative) ago")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .padding(.leading, 6)
        .overlay(alignment: .leading) {
            // Marks the PR the detail column shows, which may not be the selected one.
            if isOpen { Capsule().fill(Color.Brand.ruby).frame(width: 3) }
        }
    }
}
