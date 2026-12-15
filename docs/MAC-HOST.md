# The Mac as a Code host

The Mac app can host Adastrion Code work itself. Pi runs on this Mac, in folders you add under **This Mac**, and your other apps (web, Android, iPhone, another Mac) start, watch, answer and stop it. It is a Swift implementation of the device side of Core's Code protocol, not a port of the Windows and Linux companion.

| Part | Where | Builds on |
| --- | --- | --- |
| Host library | `Packages/AdastrionClient/Sources/AdastrionHost` | macOS, Linux (the iPhone app compiles only the sign-in and wire parts) |
| `adastrion-host` command | `Packages/AdastrionClient/Sources/adastrion-host` | macOS, Linux |
| This Mac window and menu bar extra | `App/ThisMac.swift` | macOS |
| Tests | `Packages/AdastrionClient/Tests/AdastrionHostTests` | macOS, Linux |

On Linux the command is the whole host: `adastrion-host login <server>`, `folder add <path>`, `folder grant <id> app on`, `run`.

## Protocol subset (version 1)

| Area | Done |
| --- | --- |
| Sign-in | Device code grant with a fresh Ed25519 installation key and signed polls. Approved by the account in a browser, then accepted at this Mac (account shown, disclosure, "yes", device name). A sign-in not accepted yet is kept apart from the accepted one and replaces it only when accepted. Unaccepted credentials do no remote work, and the next launch or login revokes them. Refresh, revoke and rename are supported. |
| Channel | Authenticated WebSocket with a signed upgrade. Covers hello, capabilities, `auth.renew` before expiry, ping, the replication flow window, close codes (revoked, replaced, update required, disabled) and backoff with jitter. |
| Capabilities | `replication`, `control`, `controller.apple`, `files`, `sessions.start`, `sessions.start.config`, `file-transfers`, `parallel`, `session.helpers`, `folders.hold`, `session.settings`, `atlas.delegation`, `atlas.takeover`, `atlas.answers`, `atlas.reach`, `update.hold`, `update.status`. |
| Folders | Register, forget, and two default-off grants (App control, Atlas delegation). A grant is turned on only after a local confirmation and is turned off locally first. |
| Sessions | Start (a repeat for the same chat and target gets the same session; a worktree keeps the folder's place in the repository), resume after reconnects (cursor and replica), prompts with both receipts, Pi's events, questions and answers, stop, controller and reconfigure. Frames for another generation or an older controller are refused or ignored. |
| Files | Folder listing, file view (2 MiB), changes and per-file diff against the tree at session start. Paths stay inside the folder: absolute paths, `..` and symlinks out are refused, and files are opened without following a link. |

## Security model

- The host trusts Core for identity and nothing else. Work starts only in a folder registered here with App control on. Atlas work also needs Atlas delegation.
- Grants are this computer's and Core's together. The host reads Core's registrations at every connect and before every start and file call: a grant off at Core goes off here, a folder Core forgot is dropped, and a grant off here is turned off at Core. A grant goes on only here, after a local confirmation; Core's answer never turns one on.
- Off and Forget count here at once and are saved at once (`denied` in `host.json`), apart from any folder change still waiting on Core, and stay off when Core fails: the folder then shows **Sync failed** with the reason, and the next sync tells Core again. Every folder change gets a revision: only an enable made after an Off clears it, so an older enable's late answer never undoes a newer Off or Forget. A forgotten folder stays listed, off and marked "Not forgotten yet" (after a relaunch too), until Core has removed it; every sync asks Core again. `adastrion-host status` and `folder list` show the folders the same way. Quit waits for these saves, and asks before quitting when one failed.
- A grant turned on counts only once Core has it and it is saved here. If the save fails it stays off, and the next sync turns it off at Core.
- The grants are checked again when a prompt is admitted, when it reaches Pi, when Pi starts (read from Core again after the wait for Node, Pi or the extension), and before every file answer (a slow read checks Core again first). A session whose folder lost App control stops, and nothing still queued for its Pi reaches it (a Pi stuck in the middle of a line is ended); a signed-out device stops every session.
- Only one host process uses a host folder at a time (`host.lock`, flock, like the companion's `lock.ts`). The app holds it from launch; `adastrion-host` takes it before login, logout or any folder change. The other process refuses and says so: `logout` asks you to sign out in the running app. A sign-in in progress is cleaned up, and a new one begins, only by the process holding it, and a device Core just made is revoked again if this computer cannot keep it. `logout` says "Signed out" only when this computer forgot its sign-in, and says so when Adastrion could not be reached to revoke it.
- A folder is used only while its path is canonical and still names the same directory (device and inode at registration). A session also keeps its own folder's identity.
- The host's own folder (sign-in, sessions, worktrees, runtime) is never listed, read or snapshotted, even when a registered folder contains it, and a folder inside it cannot be registered. A worktree session reads only its own worktree there. A worktree's folder keeps its exact name (spaces too) and must be a real folder inside the checkout before the first snapshot.
- Pi talks only to a loopback gateway on 127.0.0.1. Every session gets its own random keys, one for model calls and one for host calls. The gateway forwards model calls to Core with the device token. Pi never sees the device token, and the host never holds a provider key.
- On macOS the installation key and tokens are one Keychain item ("Adastrion Host"), which also names its server and device; `host.json` (0600, in `~/Library/Application Support/Adastrion Host`) holds the rest. An item that names another sign-in than `host.json` is never used. A sign-in in progress has its own item and `host-pending.json`. On Linux all of it is in `host.json` (0600), as the companion keeps `credentials.json`. Access tokens last 15 minutes and rotate with the refresh token. Files are flushed, renamed into place, and the folder flushed too.
- Device calls use an ephemeral session without cookies, credential store or cache, and never follow a redirect.
- Core's prompts are saved (and flushed) before their receipt and again before Pi gets one. After a restart, a prompt Pi may have had is reported as given and is never given again; Core asks you to review it. A prompt that ended without Pi (refused at delivery, stopped) keeps its reason, and the same prompt sent again ends the same way with a code Core does not retry.
- A stop is **confirmed** only when Pi acknowledged the abort (or there was no run: a Pi still starting is kept for the next prompt, as the companion keeps it) and a complete look finds no process of that Pi left. Every Pi start gets its own marker, `ADASTRION_HOST_SESSION=<random id>`, inherited by everything it starts; a stop kills what still carries it, and on macOS only an exact environment entry counts. A look that cannot read every process of yours still kills what it found, but is unknown, never "none left"; that result is kept, and a later Stop with no run and the host's shutdown look again and report it instead of success. A process can drop that variable, so the cleanup is always reported `unconfirmed`, as the companion reports it without containment. Pi not answering within 30 seconds gives an unconfirmed stop.
- A stop cancels a Pi start still waiting for Node or the extension. A prompt that arrives during a stop waits for it, and a new Pi starts only after the last one's processes were swept, so one run's cleanup never reaches the next.
- Sign-out, Quit and the command's exit end every Pi and sweep its processes first (10 seconds at most, on a clock of its own) before the host lets go. Pi's input is written off the host's queue, so a Pi that stopped reading never holds up Stop or shutdown.
- After a restart, the host numbers its events above Core's saved cursor, so nothing it reports before Pi starts is dropped as old. A prompt that fails after admission never carries a code Core sends prompts again for.
- Session files carry a format number. One this version cannot read (newer, damaged, or from before sessions named their sign-in) is moved to `quarantine/` in the host folder and reported, never dropped and never given to the current sign-in.
- Pi runs with your account's permissions. The Mac app is therefore **not sandboxed**. Pi and every tool it starts would inherit the sandbox, so git, compilers and your toolchains could not work in your folders. Folders still come from NSOpenPanel, and their security-scoped bookmarks are kept.

## Pi, Node and the extension

- **Node 24.21.0** comes from nodejs.org on first use, checked against a pinned SHA-256 per platform. **Pi 1.0.0** (`@earendil-works/pi-coding-agent`) is installed with `npm ci` from a lockfile in this repo. Both go under Application Support.
- **The Adastrion Pi extension is private and is not in this repo.** The host fetches it from Core's authenticated `GET /api/code/device/pi-extension`. Each file has a SHA-256 and the bundle has a SHA-256 over the sorted `<path> <sha256>` lines. The host checks every hash and that file names are plain `*.ts` names before writing anything. The bundle hash must be 64 hex characters before it names a folder. The bundle is kept under its hash with a `SHA256SUMS` manifest, and every launch checks the cached copy again: a folder (not a link) right in the cache, a manifest whose hash is the bundle's, and every listed file regular with its hash. A copy that fails is fetched and written again. Pi loads it with `--no-extensions -e`, so no other extension is picked up.
- There is no separate signing key for the extension. Core already decides what Pi does: it sends the prompts, and Pi runs shell commands in the folders you granted. A Core that could send a harmful extension could send a harmful prompt. So the hashes protect the transfer and the cache, not against Core. The protection against Core is the grant: Pi runs only in folders with App control on.
- Node and Pi install into a private staging folder and move into place in one rename, so an interrupted install never looks complete. Concurrent starts share one install.
- `ADASTRION_NODE`, `ADASTRION_PI_ROOT` and `ADASTRION_PI_EXTENSION` override these, for development only.

## Tests

- `swift test --package-path Packages/AdastrionClient` covers wire fixtures (frames as Core encodes them, signatures matching Node's Ed25519), extension verification, path containment, diffs against the start tree and event slimming. `HardeningTests` has one check per finding of the 2026-12-13 hardening review, with Core as a URLProtocol stub. It runs on Linux and in the `mac` CI job.
- End to end: Core's private repo has `server/test/swift-host.integration.mjs`. It starts an isolated Core and a stub OpenAI-compatible model, signs this host in, and checks that a remote client can start Pi, stream, answer a question, get a file written, stop a slow run (confirmed) and read the diff. It also checks that:
  - a stop while Pi is frozen is reported unconfirmed;
  - a host killed and restarted does not give Pi a prompt again;
  - App control turned off in the app refuses the next file view (on the host) and prompt (on Core);
  - a stop followed at once by a new prompt, while Pi starts and while it runs: the stopped prompt never reaches the model or reaches it once, the next one runs once in a Pi the stop left alone;
  - a Pi that ended, followed at once by a new prompt: the next Pi is not hit by the old one's cleanup;
  - the host's exit (SIGTERM) leaves no Pi process behind.

## Working across sessions

In **This Mac → Folders**, open **Project data permissions** to choose Ask, Allow or Block for each project. A change includes the revision shown when you opened the screen. Reload if someone else changed it first. Allow applies only to the same folder and sign-in. Blocking future work leaves earlier copies on disk.

File handoffs use 128 KiB chunks, a 1 GiB limit and SHA-256 verification. A retry can resume at the confirmed offset. Publishing a file leaves a different existing file untouched. Hidden paths and links are refused. Staging data stays in the host's private folder. Old content is reclaimed when new space is reserved after eight days.

Computer slots count each active session. Direct Ultra helpers join their lead's folder slot but use their own computer slots. A look-only helper has read, grep, find and ls. A work helper can edit files. A temporary folder hold prevents another group from taking a slot between turns. A busy response lets the server retry a prompt without admitting it twice.

Atlas needs both folder grants. You must personally answer questions and confirm recovery in sessions you started. A reconnect re-announces outstanding questions. File review pages large diffs, reports file sizes and distinguishes observed edits from mixed or uncertain changes. Changes made through arbitrary shell tools can remain uncertain.

Signed distributions can use Sparkle. The server may pause installation and the app postpones relaunch during active work. See [signing and updates](SIGNING.md).

## Packaging and setup limits

- A moved folder keeps its old path. To fix it, forget the folder and add it again.
- Search tools (rg, fd) are not bundled, so Pi uses what is on `PATH`.
- The CI archive has an ad hoc signature. Start at login uses `SMAppService.mainApp`.

## Known limits

- **Very large inventories.** The hello lists sessions in pages (at most 256 each), and Core takes at most 64 continuation pages. A host with more sessions than fit can loop on reconnects. There is no capacity warning or archive yet.
- A grant turned off while the disk and Core both fail is off only for that process: after a restart, the saved state counts again until a sync gets through.
- Processes that outlived a host crash are not swept at the next start, because their markers are not saved.
- **Upgrade from the first test build.** The round-1 build kept its Keychain item without the server and device; this version ignores such an item, so that sign-in shows as signed out. That build was never installed on a Mac, so nothing migrates it.
- **Folder listings by path.** A listing names a folder's children by path after its last check, so a directory swapped out and back during the listing can defeat both path checks. File reads compare the open file's inode.
- **Process identity at signal time.** A PID reused between a sweep's look and its SIGKILL can hit another of your processes; the marker is not checked again just before the signal.
- **Fallback sweep and late aborts.** The 5-second fallback sweep of a stop can outlast the stop's final sweep and reach a tool of the next run in the same Pi. After a preflight over 30 seconds, the late abort is not awaited before the next prompt is delivered.
- **Answered questions.** The cache of answered questions is in memory only, and an answer is looked up by question id before its generation is checked.
- **Retried starts.** A retry of a start that already finished does not compare the base, read Core again or check that the saved worktree is still there.
- **Older runtime installs.** An install from before staging that kept its Node binary or Pi entry and package version is not repaired.
- **Interrupted acceptance.** A host stopped between saving an accepted sign-in and clearing the one in progress can revoke the accepted device at the next start; the two identities are not compared first.
