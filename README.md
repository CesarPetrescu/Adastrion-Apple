# Adastrion Code for iPhone, Mac and Apple Watch

[![Apple clients](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml/badge.svg)](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml)

A native SwiftUI client for Adastrion chats, projects and remote Code sessions on iPhone and Mac. Version 0.5 is a personal test build. A standalone watchOS client supports short interactions on a paired account. Sign in to a compatible server or register if the server allows it.

## Try it

1. Check the HTTPS address on the sign-in screen before entering credentials. Your password goes to the selected server. The app saves the session in Keychain when available. Sign out from the account menu to clear local access and unsent drafts.
2. Open a project or choose **New conversation**. Agent starts with workspace access. Choose **Use Chat instead** for a conversation without workspace tools. Use **+** for photos or documents. The iPhone also supports **Take photo**. Review the attachment before sending. A project conversation and its files may be visible to project members.
3. Use **Computers** to see registered computers and folders. Starting Pi or taking control requires an updated server and companion, an online computer and App control for the folder. Older versions provide viewing only. Use **Files and changes** for remote review. Code prompts support images only.

The Mac app can also host Pi. Open **This Mac**, approve the local computer, add a folder, and enable App control for that folder. Atlas delegation is a separate choice. Remote commands run with the computer user's access. Use a disposable repository for initial tests. See [running a Mac host](docs/MAC-HOST.md).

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

**Workspaces.** The app renders Markdown blocks, including tables, lists and code, and supports charts from compatible workspace files. In an eligible Agent chat, open a sandbox browser, request control, then tap, type, scroll or change tabs. Release control when finished. Browser input stays in the server browser. The editor and preview run in embedded web views. Tool availability depends on the account and server.

**Apple Watch.** Open the standalone watch app, then use **Tools → Smartwatch** on the phone or Mac to check its code. Verify the watch and account before approving. The watch uses a limited session. It can read and send messages, stop work, answer questions, review small project requests and show computer and Atlas updates. Review device transfers and complex decisions on the phone. Remove unused watches in the same settings screen.

**Notifications and links.** The personal build supports in-app alerts and optional background checks. iOS controls when checks run. For push alerts through Safari, add the site to your Home Screen, open the saved site and enable notifications there. These alerts open the web app. Paste same-server HTTPS conversation links in **Open link** or use the custom scheme, for example `adastrion-code://example.invalid/new?q=Review%20notes`. Review the draft before sending. Keep sensitive content out of links. Native push and HTTPS app links require a provisioned build and server configuration. See [signing and updates](docs/SIGNING.md).

## Build and test

Open [AdastrionCode.xcodeproj](AdastrionCode.xcodeproj) in Xcode and choose the shared **AdastrionCode** scheme. Select an iPhone simulator or My Mac. Deployment targets are iOS 17, macOS 14 and watchOS 10. The watch uses its own project under `Watch/`. The app uses Apple's frameworks and a local Swift package. The demo requires no service credentials.

The shared logic can be tested independently with Swift 5.9 or later.

```sh
swift test --package-path Packages/AdastrionClient
swift test --package-path Watch
```

With Xcode, the iOS simulator runtime, Python 3 and an Apple silicon Mac, run the same checks as CI.

```sh
bash scripts/build.sh iphone
bash scripts/test.sh iphone
bash scripts/build.sh mac
bash scripts/test.sh mac
bash scripts/watch.sh
```

## Test builds

Open a successful [main workflow run](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml) while signed into GitHub. Download the platform artifact within one day, unpack it and compare the file with the included SHA256SUMS. A maintainer can run the workflow again on main to generate fresh builds. These packages are for local testing.

- **iPhone** — The unsigned IPA contains a physical-device build. Installing it requires local signing. A simulator build cannot be installed on a phone. See [personal testing](docs/TESTING.md).
- **Mac** — The ZIP contains an ad hoc signed universal app for Intel and Apple silicon Macs without notarization. For local development, build from source in Xcode. macOS may block the downloaded package.
- **Watch** — The watchOS ZIP contains an unsigned standalone app for development. It needs its own signing and installation.
- **UI evidence** — The UI tests capture synthetic sign-in, project, Team, file, chat and Code screens. No live account is used in CI.

## License and contributions

The client, build scripts and sample assets are [GPL-3.0-only](LICENSE). See the [brand policy](TRADEMARKS.md) and [contribution guide](CONTRIBUTING.md). Contributors retain copyright and are asked for [additional permission](CLA.md) for official Apple distribution. Third-party dependencies and contributions must be reviewed before any store release.

### Message recovery, prepared Agents and Live voice

Inbox separates failed and interrupted messages from decisions and unread results, including older reviews. Check the conversation before using Retry. Watch directs interrupted work to the phone for review. A fresh edit in an eligible Agent sends an empty preparation request after a short delay. The message and its attachments stay local until Send.

On iPhone, choose Live voice in chat actions when Core offers calls. Native WebRTC handles audio and Core sends captions and action confirmations over the signed-in connection. Leaving the call or backgrounding the app ends audio. Mac continues to open the web chat. Where Core offers it, chat actions also list **Live 1.2 with camera and screen**. The camera stays off until you tap **Show camera**. **Share this app** uses the iOS recording prompt and shows only Adastrion Code, only while it is open. One view is shared at a time. The bottom bar shows what is on, with **Stop sharing** beside it. Leaving the app stops sharing, and nothing resumes by itself. Shared video goes to OpenAI and is not saved by Adastrion. The transcript is. The iPhone client needs Xcode and a physical audio and camera check before release. Distribution still follows the provisioning and signing requirements in [Signing](docs/SIGNING.md).
