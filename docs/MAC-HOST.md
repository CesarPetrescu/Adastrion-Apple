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
| Sessions | Start, including an optional worktree, plus resume after reconnects (cursor and replica), prompts with both receipts, Pi's events, questions and answers, stop with a confirmed acknowledgement, controller and reconfigure. |
| Files | Folder listing, file view (2 MiB), changes and per-file diff against the tree at session start. Paths stay inside the folder: absolute paths, `..` and symlinks out are refused. |

## Security model

- The host trusts Core for identity and nothing else. Work starts only in a folder registered here with App control on. Atlas work also needs Atlas delegation, and both are checked again on every start and command.
- Pi talks only to a loopback gateway on 127.0.0.1. Every session gets its own random keys, one for model calls and one for host calls. The gateway forwards model calls to Core with the device token. Pi never sees the device token, and the host never holds a provider key.
- `host.json` (mode 0600, in `~/Library/Application Support/Adastrion Host`) holds the installation key and tokens. Access tokens last 15 minutes and rotate with the refresh token.
- Pi runs with your account's permissions. The Mac app is therefore **not sandboxed**. Pi and every tool it starts would inherit the sandbox, so git, compilers and your toolchains could not work in your folders. Folders still come from NSOpenPanel, and their security-scoped bookmarks are kept.

## Pi, Node and the extension

- **Node 24.21.0** comes from nodejs.org on first use, checked against a pinned SHA-256 per platform. **Pi 1.0.0** (`@earendil-works/pi-coding-agent`) is installed with `npm ci` from a lockfile in this repo. Both go under Application Support.
- **The Adastrion Pi extension is private and is not in this repo.** The host fetches it from Core's authenticated `GET /api/code/device/pi-extension`. Each file has a SHA-256 and the bundle has a SHA-256 over the sorted `<path> <sha256>` lines. The host checks every hash and that file names are plain `*.ts` names before writing anything. It keeps the verified bundle under its hash. Pi loads it with `--no-extensions -e`, so no other extension is picked up.
- `ADASTRION_NODE`, `ADASTRION_PI_ROOT` and `ADASTRION_PI_EXTENSION` override these, for development only.

## Tests

- `swift test --package-path Packages/AdastrionClient` covers wire fixtures (frames as Core encodes them, signatures matching Node's Ed25519), extension verification, path containment, diffs against the start tree and event slimming. It runs on Linux and in the `mac` CI job.
- End to end: Core's private repo has `server/test/swift-host.integration.mjs`. It starts an isolated Core and a stub OpenAI-compatible model, signs this host in, and checks that a remote client can start Pi, stream, answer a question, get a file written, stop a slow run and read the diff.

## Not done yet

- File transfers and project-data grants
- Ultra helpers (`session.helpers`), `parallel`, `session.settings`, folder holds, and `atlas.takeover`, `atlas.answers` and `atlas.reach`
- Update status and holds (the host reports nothing to update)
- Question re-announce frames: open questions are not listed again after a reconnect
- Diff paging, old and new file sizes, and change attribution (every change reports `uncertain`)
- Keychain storage for `host.json`
- A moved folder keeps its old path. To fix it, forget the folder and add it again.
- Search tools (rg, fd) are not bundled, so Pi uses what is on `PATH`.
- Notarization and a signed release. Start at login uses `SMAppService.mainApp`.
