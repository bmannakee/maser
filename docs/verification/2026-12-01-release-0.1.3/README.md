# Verification record: release v0.1.3, 2026-12-01

What was checked on the fourth signed, notarized release, which adds the agent's Blueprint diagrams, drawn natively on
the canvas (REQ-CNV-001 to REQ-CNV-004, PR #82). This is the first release with a third-party library linked into the
app: Blueprint 1.3.1. It repeats the checks of [v0.1.2](../2026-11-30-release-0.1.2/README.md) for REQ-PLT-006 and
REQ-PLT-007.

- **Software:** release v0.1.3 at `135ea4b` (main after PR #82), built by `scripts/release 0.1.3`.
- **Environment:** a Mac with macOS 27.0.1 and Xcode 27.1. Not macOS 26.
- **How:** the script's own checks, then the draft's files installed with the real installer, then the public install
  command run over the network.
- **Performed by:** Claude Code (agent), at the user's request, with the user's Developer ID and notarization login.

## Summary

| # | Check | Result | Led to |
| --- | --- | --- | --- |
| V1 | `scripts/release 0.1.3` | It ran `scripts/check`, built the universal app, signed it with the hardened runtime, and submitted it. Apple accepted it (submission `c0361025-24d2-452a-b364-510bed630143`). It stapled the ticket, checked what a user's Mac checks, and created a draft release. | REQ-PLT-006 |
| V2 | The draft's files, installed with the real installer | `Maser.zip` downloaded with `gh` from the draft was byte-identical to the build. Its SHA-256 is `ecc01fb8…af0541`. `scripts/install.sh` accepted it from a local copy of the release folder and installed 0.1.3 into a scratch folder. | REQ-PLT-007 |
| V3 | The published release, installed over the network | After publishing as Latest, `curl -fsSL https://raw.githubusercontent.com/bmannakee/maser/v0.1.3/scripts/install.sh \| MASER_INSTALL_DIR=<scratch> sh` installed 0.1.3. `…/releases/latest/download/Maser.zip` answered 200. | REQ-PLT-007 |
| V4 | The installed copies | Both: `spctl` `accepted`, `source=Notarized Developer ID`, team 5TF9N64U4P; `codesign` flags `runtime`. Architectures `x86_64 arm64`. `LSMinimumSystemVersion` 26.0, and the binary's `minos` 26.0, with Blueprint linked in. | REQ-PLT-006, REQ-PLT-007 |

## Not checked

- **The Metal canvas in the signed, hardened build.** The canvas was seen working in the debug build: the UI
  scenarios, a screen capture, and the user's own run ([the Blueprint record](../2026-12-01-blueprint-canvas/README.md),
  V5 to V7). The release build wasn't opened. Blueprint compiles its Metal shaders from source at run time. Nothing
  suggests the hardened runtime blocks that, but no run shows it.
- **The hardened runtime against maser's behavior** in general, as for v0.1.1 and v0.1.2.
- **macOS 26 with this build.** It's the first release that links Blueprint, which declares macOS 15 but was built and
  run here only on macOS 27.
- **Known anomaly carried in:** a flagged edge is barely visible on the Blueprint canvas (A1 in the Blueprint record).
- An upgrade over a running 0.1.2, and the refusals against an altered real release, as in v0.1.1.

## Details

### V1: `scripts/release`

Run from `main` at `135ea4b`, clean and equal to `origin/main`, with no tag `v0.1.3` before. The script stops at the
first failed check, so the draft existing means each passed. Its `scripts/check` ran the unit tests, including
`BlueprintDiagramTests`, and traceability. As for v0.1.2, the build printed a warning that x86_64 is deprecated for a
macOS 27 deployment target. V4 shows the app's own minimum is 26.0.

### V2: the draft's files

`cmp` found the downloaded `Maser.zip` identical to `.build/release/Maser.zip`. The installer's own checks passed before
it installed: checksum, signature, team and notarized verdict. The first try pointed `MASER_RELEASE_BASE` at the wrong
folder and failed to download, as it should. The second, with the right folder, installed.

### V3: the published release

The release was published with `gh release edit v0.1.3 --draft=false --latest`. The tag `v0.1.3` on GitHub points at
`135ea4b`. The installer ran from the tagged script against the files GitHub serves, and its checks passed again.

### V4: the installed copies

`spctl -a -vv`, `codesign -dv`, `lipo -archs` and `vtool -show-build` on the main executable, and `Info.plist`, on the
copies from V2 and V3. The code directory has 524 page hashes, against 395 for 0.1.2: the linked Blueprint makes the
binary about a third larger.
