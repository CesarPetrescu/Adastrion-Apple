# Adastrion Code for iPhone and Mac

[![Apple clients](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml/badge.svg)](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml)

A native SwiftUI client for Adastrion chats, projects and remote Code sessions on iPhone and Mac. Version 0.2 is a personal test build. An existing account on a compatible Adastrion server is required for live work.

## Try it

1. Check the HTTPS address on the sign-in screen before entering credentials. Your password goes to the selected server. The app saves the session in Keychain when available. Sign out from the account menu to clear local access and unsent drafts.
2. Open a project or choose **New chat**. Pick Chat or Agent, a model and a reasoning level. Use **+** for photos or documents. The iPhone also supports **Take photo**. Review the attachment before sending. A project conversation and its files may be visible to project members.
3. Use **Computers** to see registered computers and folders. Starting Pi or taking control requires an updated server and companion, an online computer and App control for the folder. Older versions provide viewing only. Use **Files and changes** for remote review. Code prompts support images only.

The Mac client works with a connected Windows or Linux computer. It cannot yet register a Mac folder or run a local Pi agent. Remote commands run with the computer user's access. Use a disposable repository for initial tests.

For an offline walkthrough, choose **Explore offline demo**. Open **Fix route distance**, collapse the sample patch and tap **Suggest a test**. The fictional Trail Notes workspace is isolated from live accounts and resets on leaving the demo.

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
- **UI evidence** — The UI tests capture the sign-in screen, a synthetic workspace, a Code conversation and the offline review. No live account is used in CI.

## License and contributions

The client, build scripts and sample assets are [GPL-3.0-only](LICENSE). See the [brand policy](TRADEMARKS.md) and [contribution guide](CONTRIBUTING.md). Contributors retain copyright and are asked for [additional permission](CLA.md) for official Apple distribution. Third-party dependencies and contributions must be reviewed before any store release.
