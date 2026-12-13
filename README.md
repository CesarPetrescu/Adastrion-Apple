# Adastrion Code for iPhone and Mac

[![Apple clients](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml/badge.svg)](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml)

A native SwiftUI client for Adastrion chats, projects and remote Code sessions on iPhone and Mac. Version 0.3 is a personal test build. Sign in to a compatible server or register if the server allows it.

## Try it

1. Check the HTTPS address on the sign-in screen before entering credentials. Your password goes to the selected server. The app saves the session in Keychain when available. Sign out from the account menu to clear local access and unsent drafts.
2. Open a project or choose **New chat**. Pick Chat or Agent, a model and a reasoning level. Use **+** for photos or documents. The iPhone also supports **Take photo**. Review the attachment before sending. A project conversation and its files may be visible to project members.
3. Use **Computers** to see registered computers and folders. Starting Pi or taking control requires an updated server and companion, an online computer and App control for the folder. Older versions provide viewing only. Use **Files and changes** for remote review. Code prompts support images only.

The Mac client works with a connected Windows or Linux computer. It cannot yet register a Mac folder or run a local Pi agent. Remote commands run with the computer user's access. Use a disposable repository for initial tests.

For an offline walkthrough, choose **Explore offline demo**. Open **Fix route distance**, collapse the sample patch and tap **Suggest a test**. The fictional Trail Notes workspace is isolated from live accounts and resets on leaving the demo.

## Where to find the new features

| From | What you can do |
| --- | --- |
| Account menu | Change account and new chat settings, opt in to text draft recovery and connected chat alerts, or open a link from this server. Password recovery starts on the sign-in screen. |
| Manage projects | Accept invitations, edit instructions, manage membership and ownership, select skills, open group chats or visit the project board. |
| Group chats | Post and reply, attach a file, edit or delete your own messages, manage pins, mark messages read and change notification preferences. Project members can see shared posts. |
| Team and Inbox | View teammates, assign tasks, follow their progress and set up routines. New routines start disabled. Delegation to a computer requires separate local permission for the folder. |
| My files | Search personal and project libraries, create folders, upload, export, rename, move to trash and restore. |
| Chat actions | Search loaded messages, share a link, inspect workers and their checks, set or pause a goal, regenerate an eligible reply or request a file transfer. |
| Tools | Open the server’s own editors, research, permissions, approvals, schedule management, connectors and administrative settings where available. |

**Native and web features.** Group messages refresh while the conversation is open. The server handles advanced group threads, agent approvals, rich interactive visuals, browser and editor views, continuous project work and some settings in a signed-in web panel. The panel displays the server host and uses a temporary website data store. External sign-in flows may require a separate browser. Features depend on account permissions and server configuration.

**Notifications and links.** Chat banners work while connected. This build has no background push service. To receive alerts while the app is closed, configure email notifications on a server that supports them. Paste a same-server HTTPS conversation link under **Open link**. The custom scheme also accepts links such as `adastrion-code://example.invalid/new?q=Review%20notes` for the signed-in host. A draft requires review before creation and sending. Keep sensitive content out of links.

## Build and test

Open [AdastrionCode.xcodeproj](AdastrionCode.xcodeproj) in Xcode and choose the shared **AdastrionCode** scheme. Select an iPhone simulator or My Mac. Deployment targets are iOS 17 and macOS 14. The app uses Apple's frameworks and a local Swift package. The demo requires no service credentials.

The shared logic can be tested independently with Swift 5.9 or later.

```sh
swift test --package-path Packages/AdastrionClient
```

With Xcode, the iOS simulator runtime, Python 3 and an Apple silicon Mac, run the same checks as CI.

```sh
bash scripts/build.sh iphone
bash scripts/test.sh iphone
bash scripts/build.sh mac
bash scripts/test.sh mac
```

## Test builds

Open a successful [main workflow run](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml) while signed into GitHub. Download the platform artifact within one day, unpack it and compare the file with the included SHA256SUMS. A maintainer can run the workflow again on main to generate fresh builds. These packages are for local testing.

- **iPhone** — The unsigned IPA contains a physical-device build. Installing it requires local signing. A simulator build cannot be installed on a phone. See [personal testing](docs/TESTING.md).
- **Mac** — The ZIP contains an ad hoc signed universal app for Intel and Apple silicon Macs without notarization. For local development, build from source in Xcode. macOS may block the downloaded package.
- **UI evidence** — The UI tests capture synthetic sign-in, project, Team, file, chat and Code screens. No live account is used in CI.

## License and contributions

The client, build scripts and sample assets are [GPL-3.0-only](LICENSE). See the [brand policy](TRADEMARKS.md) and [contribution guide](CONTRIBUTING.md). Contributors retain copyright and are asked for [additional permission](CLA.md) for official Apple distribution. Third-party dependencies and contributions must be reviewed before any store release.
