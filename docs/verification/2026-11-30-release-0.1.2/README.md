# Verification record: release v0.1.2, 2026-11-30

What was checked on the third signed, notarized release, which adds the Files tab's path filter (#79) and the review
queue's search of every GitHub host (REQ-QUE-010, REQ-QUE-011, REQ-GH-006, #80). It repeats the checks of
[v0.1.1](../2026-11-25-release-0.1.1/README.md) for REQ-PLT-006 and REQ-PLT-007.

This record was written on 2026-12-01, after the release, from the session's logs and the copies installed into
scratch folders at the time. V4 was run that day on those copies.

- **Software:** release v0.1.2 at `fd1cf8e` (main after PR #81), built by `scripts/release 0.1.2`.
- **Environment:** a Mac with macOS 27.0.1 and Xcode 27.1. Not macOS 26.
- **How:** the script's own checks, then the draft's files installed with the real installer, then the public install
  command run over the network.
- **Performed by:** Claude Code (agent), at the user's request, with the user's Developer ID and notarization login.

## Summary

| # | Check | Result | Led to |
| --- | --- | --- | --- |
| V1 | `scripts/release 0.1.2` | It ran `scripts/check`, built the universal app, signed it with the hardened runtime, and submitted it. Apple accepted it (submission `eed36d00-65c0-46b0-9a71-8dc40e9a25d2`). It stapled the ticket, checked what a user's Mac checks, and created a draft release. | REQ-PLT-006 |
| V2 | The draft's files, installed with the real installer | `Maser.zip` downloaded with `gh` from the draft was byte-identical to the build. Its SHA-256 is `10bb6ff5…ccdf2b`. `scripts/install.sh` accepted it from a local copy of the release folder and installed 0.1.2 into a scratch folder. | REQ-PLT-007 |
| V3 | The published release, installed over the network | After publishing as Latest, `curl -fsSL https://raw.githubusercontent.com/bmannakee/maser/v0.1.2/scripts/install.sh \| MASER_INSTALL_DIR=<scratch> sh` installed 0.1.2. | REQ-PLT-007 |
| V4 | The installed copies, checked on 2026-12-01 | Both: `spctl` `accepted`, `source=Notarized Developer ID`, team 5TF9N64U4P; `codesign` flags `runtime`. Architectures `x86_64 arm64`. `LSMinimumSystemVersion` 26.0, and the binary's `minos` 26.0. | REQ-PLT-006, REQ-PLT-007 |

## Not checked

- **The UI scenarios before release.** The screen was locked, so `scripts/check-ui` didn't run on 0.1.2's code before
  it shipped. They ran the next day on the Blueprint branch, which contains all of 0.1.2. All 32 passed, including
  `queue-two-hosts` and `file-filter` ([V-2026-12-01/V5](../2026-12-01-blueprint-canvas/README.md)). They didn't
  run on the release build itself.
- **The hardened runtime against maser's behavior.** v0.1.0's V3 ran every UI scenario with the `runtime` flag. That run
  wasn't repeated. The new queue code runs `gh` with an extra environment variable (`GH_HOST`), which needs no
  entitlement.
- **The new features in this build.** The installed copies weren't opened. No real GitHub Enterprise host was
  available ([the queue-hosts record](../2026-11-30-queue-hosts/README.md)).
- **macOS 26 with this build**, an upgrade over a running 0.1.1, and the refusals against an altered real release, as
  in v0.1.1.

## Details

### V1: `scripts/release`

Run from `main` at `fd1cf8e`, after merging #79 and #81, with no tag `v0.1.2` before. The script stops at the first
failed check, so the draft existing means each passed. The build printed a warning that x86_64 is deprecated for a
macOS 27 deployment target. V4 shows the app's own minimum is 26.0, so the warning doesn't describe what shipped.

### V2: the draft's files

`cmp` found the downloaded `Maser.zip` identical to `.build/release/Maser.zip`. The installer's own checks passed before
it installed: checksum, signature, team and notarized verdict.

### V3: the published release

The release was published with `gh release edit v0.1.2 --draft=false --latest`. The installer then ran from the tagged
script on raw.githubusercontent.com, against the files GitHub serves, and its checks passed again.

### V4: the installed copies

Run on 2026-12-01 on the copies from V2 and V3: `spctl -a -vv`, `codesign -dv`, `lipo -archs` and `vtool -show-build` on
the main executable, and `Info.plist`.
