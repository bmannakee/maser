# Verification record: the review queue's hosts, 2026-11-30

What was checked on the queue searching each GitHub host `gh` is logged in to, naming each host and account, and every
PR call naming its host (REQ-QUE-010, REQ-QUE-011, REQ-GH-006, HAZ-32, RC-41, #80).

- **Software:** branch `queue-hosts`, from main at `bf2fb82`.
- **Environment:** a Mac with macOS 27.0.1 and Xcode 27.1; `gh` 2.102.1, logged in to github.com only. Not macOS 26.
- **How:** `scripts/check` (unit tests, some with a stand-in `gh`), and the real `gh auth status` by hand.
- **Performed by:** Claude Code (agent), at the user's request.

## Summary

| # | Check | Result | Led to |
| --- | --- | --- | --- |
| V1 | What `gh auth status --json hosts` prints | One entry per account, with `host`, `login`, `active` and `state`; it exits 0 even for a host it can't reach, which comes back with `state` `error` and an empty `login`. | REQ-QUE-010 |
| V2 | Every `gh` call for a PR, to a stand-in `gh` | All 18 requests named `github.example.com`; taking `--hostname` out of the comment post made the test fail. | REQ-GH-006 |
| V3 | Choosing hosts and pairing searches with them | Default, configured, pinned and failed-login cases came out as REQ-QUE-010 says; unit tests pass. | REQ-QUE-010 |
| V4 | No reviews requested, and the next review, across hosts | The congratulation needs every host's search to succeed empty; the next review moves on to the next host. | REQ-QUE-008, REQ-QUE-009, REQ-QUE-011 |

## Not checked

- **The UI scenario `queue-two-hosts`, and the other 29.** The screen was locked, so `scripts/check-ui` didn't run. This
  record gets a check for it when it does.
- **A real second host.** No GitHub Enterprise login was available here. The first real check is the work Mac, logged in
  to both github.com and the work server, which is the case #80 reports.
- **An older `gh`.** When `--json` was added to `gh auth status` wasn't looked up. On a `gh` without it, and with no
  `[github] hosts`, the queue says it couldn't ask `gh` and to set `hosts`; this path is unit tested only as far as
  `QueueHost.resolve(…, logins: nil)`.
- **How the host line and headings look**, long host names, and macOS 26.
- **The time added.** Each queue load now runs `gh auth status` before the searches; here it took about 0.7 s.

## Details

### V1: `gh auth status --json hosts`

Run by hand. With only github.com logged in, it printed one host with `"state":"success","active":true` and the login.
With `--hostname github.example.invalid`, it printed that host with `"state":"error"`, an `error` naming the failed DNS
lookup, `"login":""` and exit status 0, in about 0.2 s. With `GH_HOST` set to a host it has no login for, that host was
listed too, the same way. `QueueHostTests.decodesLogins` decodes this shape, with two accounts on one host and an
unreachable host.

### V2: the host in every PR call

`GHHostTests.everyPRCallNamesItsHost` points `GitHubCLI` at a script that logs each call's arguments and `GH_HOST`. It
answers the review context query and `pr diff`, so `diffAtHead` makes all three of its requests; every other call fails,
so each other method makes only its first request. 16 methods made 18 requests, and each named the PR's host after
`--hostname`, at the start of `--repo`, or as the URL's host. With `--hostname` removed from `addComment`, the test
failed, so it does check. A method's requests after its first (overview pages, say) aren't covered.

`GHHostTests.searchSetsHost` checks that a queue search sets `GH_HOST`: `gh search prs` has no host flag.

### V3: hosts and searches

`QueueHostTests`: with no `[github] hosts`, every host in `gh auth status` is searched, in name order, as its active
account; an unreachable host is listed with its error and the `gh auth login --hostname` advice, not dropped. Configured
hosts replace the default, in their order, and a search's own host is added after them. A host with no login gets "gh
isn't logged in to …". Without `gh auth status`, configured hosts are searched with the account unknown, and with none
configured nothing is. A search without a host runs on each host; one with a host runs only there. Settings reads
`hosts` and a search's `host`, lowercased, and reports a URL, a path or an empty list.

### V4: across hosts

`QueueHostTests.reviewRequestStatusOnEveryHost`: one host clear and another failed gives `failed`, in either order;
one host still loading gives `unknown`; both clear gives `clear`. `.nextReviewOnEveryHost`: after the first host's PR is
reviewed, the next is the second host's; a failed search on one host keeps that host's reviewed PRs and lets the other's
go.
