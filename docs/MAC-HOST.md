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
| Sign-in | Device code grant with a fresh Ed25519 installation key and signed polls. Approved by the account in a browser, then accepted at this Mac (account shown, disclosure, "yes", device name). Unaccepted credentials do no remote work, and the Mac app revokes them at its next launch. Refresh, revoke and rename are supported. |
| Channel | Authenticated WebSocket with a signed upgrade. Covers hello, capabilities, `auth.renew` before expiry, ping, the replication flow window, close codes (revoked, replaced, update required, disabled) and backoff with jitter. |
| Capabilities | `replication`, `control`, `controller.apple`, `files`, `sessions.start`, `sessions.start.config`, `atlas.delegation`. |
| Folders | Register, forget, and two default-off grants (App control, Atlas delegation). A grant is turned on only after a local confirmation and is turned off locally first. |
| Sessions | Start (a repeat for the same chat and target gets the same session; a worktree keeps the folder's place in the repository), resume after reconnects (cursor and replica), prompts with both receipts, Pi's events, questions and answers, stop, controller and reconfigure. Frames for another generation or an older controller are refused or ignored. |
| Files | Folder listing, file view (2 MiB), changes and per-file diff against the tree at session start. Paths stay inside the folder: absolute paths, `..` and symlinks out are refused, and files are opened without following a link. |

## Security model

- The host trusts Core for identity and nothing else. Work starts only in a folder registered here with App control on. Atlas work also needs Atlas delegation.
- Grants are this computer's and Core's together. The host reads Core's registrations at every connect and before every start and file call: a grant off at Core goes off here, a folder Core forgot is dropped, and a grant off here is turned off at Core. A grant goes on only here, after a local confirmation; Core's answer never turns one on.
- The grants are checked again before every file view, when a prompt reaches Pi and when Pi starts. A session whose folder lost App control stops; a signed-out device stops every session.
- A folder is used only while its path is canonical and still names the same directory (device and inode at registration). A session also keeps its own folder's identity.
- The host's own folder (sign-in, sessions, worktrees, runtime) is never listed, read or snapshotted, even when a registered folder contains it.
- Pi talks only to a loopback gateway on 127.0.0.1. Every session gets its own random keys, one for model calls and one for host calls. The gateway forwards model calls to Core with the device token. Pi never sees the device token, and the host never holds a provider key.
- On macOS the installation key and tokens are one Keychain item ("Adastrion Host"); `host.json` (0600, in `~/Library/Application Support/Adastrion Host`) holds the rest. On Linux all of it is in `host.json` (0600), as the companion keeps `credentials.json`. Access tokens last 15 minutes and rotate with the refresh token.
- Device calls use an ephemeral session without cookies, credential store or cache, and never follow a redirect.
- Core's prompts are saved (and flushed) before their receipt and again before Pi gets one. After a restart, a prompt Pi may have had is reported as given and is never given again; Core asks you to review it.
- A stop is **confirmed** only when Pi acknowledged the abort and no process of the session is left. Every process Pi starts carries `ADASTRION_HOST_SESSION=<chat id>`, and a stop kills what still carries it. A process can drop that variable, so the cleanup is always reported `unconfirmed`, as the companion reports it without containment. Pi not answering within 30 seconds gives an unconfirmed stop.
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
  - App control turned off in the app refuses the next file view (on the host) and prompt (on Core).

## Not done yet

- File transfers and project-data grants
- Ultra helpers (`session.helpers`), `parallel`, `session.settings`, folder holds, and `atlas.takeover`, `atlas.answers` and `atlas.reach`
- Update status and holds (the host reports nothing to update)
- Question re-announce frames: open questions are not listed again after a reconnect
- Diff paging, old and new file sizes, and change attribution (every change reports `uncertain`)
- A moved folder keeps its old path. To fix it, forget the folder and add it again.
- Search tools (rg, fd) are not bundled, so Pi uses what is on `PATH`.
- Notarization and a signed release. Start at login uses `SMAppService.mainApp`.
