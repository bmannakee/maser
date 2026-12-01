# Verification record: a large PR's diff without a clone, 2026-12-01

What was checked on fetching a large PR's diff from GitHub when the user has no clone (REQ-DIF-012, HAZ-30, RC-39,
#74). Before, a PR over 20,000 lines with no clone in `[agent] repositories` showed only an explanation. Now maser
fetches the PR's base and head commits from GitHub without file contents (`--filter=blob:none`) into a partial clone of
its own, apart from the agent's cache, and `git diff base...head` fetches the contents of just the changed files.

The checks are numbered from V8 because the Blueprint record of the same day has V1 to V7.

- **Software:** branch `large-pr-without-clone`, from main at `57aa41f` (0.1.3).
- **Environment:** a Mac with macOS 27.0.1, Xcode 27.1 and git 2.54 (Apple Git-157); github.com, not
  Enterprise.
- **How:** unit tests against throwaway repositories, a live test against GitHub, timed fetches, and git commands run
  by hand against a private repository.
- **Performed by:** Claude Code (agent), at the user's request.

## Summary

| # | Check | Result | Led to |
| --- | --- | --- | --- |
| V8 | A first fetch of a large repository, full and without contents | pandas-dev/pandas: a full fetch took 74 s and 414 MB; without contents, 10 s and 54 MB, then 4 s to diff 475 files (86,473 changed lines), which added 9 MB. | The design: a partial clone for diffs, chosen by the user |
| V9 | Contents fetched during the diff of a private repository | With credential helpers cleared, git's fetch of a missing file failed asking for a username. With gh as the helper through `-c`, the same diff succeeded. | REQ-DIF-012 |

The repeatable checks are tests: `LocalDiffTests.diffsWithoutClone`, `.diffsPullRefWithoutClone` and
`.missingCommitWithoutClone` (fixtures), and `LiveLocalDiffTests.matchesGitHubWithoutClone`. The live test ran once
and passed in 5.5 s: on bmannakee/maser#82, the diff computed with no clone, from an empty cache, had the same files,
additions and deletions as the one GitHub serves.

## Not checked

- **A PR GitHub actually refuses**, over 20,000 lines, on real GitHub. The live test used a PR GitHub serves, and
  compared the two.
- **GitHub Enterprise**, and compbio-pipeline#2978 on the work Mac, where #74 started.
- **The note on the Files tab while fetching.** It shows only on a first load. In `large-pr-needs-clone` the fetch
  fails at once, so the scenario checks the failure message, not the note.
- **Two loads of the same repository at once** writing to one cache. This is the same for the agent's cache.

## Details

### V8: first-fetch time

In scratch folders, into empty bare repositories: `git fetch --no-tags <url> <main's commit>` for the full fetch, and
the same with `--filter=blob:none` into one set up as a partial clone. Then `git diff --stat <main~200>...<main>` in
the partial clone, which fetched the changed files' contents in batches. A small repository, swiftlang/swift-format,
took 1.3 s full and 1.0 s without contents, so the saving grows with the history. The time to the Files tab also
includes GitHub's own calls, about 2 s (see #74).

### V9: credentials

On bmannakee/space-station-tracker, a private repository, the last commit and its parent: the commits were fetched
with `-c credential.helper= -c 'credential.helper=!"<gh>" auth git-credential'`, as maser does. Then
`git diff --stat base...head` was run twice. With only `-c credential.helper=` and `GIT_TERMINAL_PROMPT=0`, it failed:
"could not read Username for 'https://github.com'" and "could not fetch … from promisor remote". With gh as the helper
it printed 4 files changed. So the contents fetched during a diff need the helper, and get it from the `-c` settings
maser passes to `git diff`. The scratch folder was deleted afterward.
