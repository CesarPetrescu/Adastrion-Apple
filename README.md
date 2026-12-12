# Adastrion Code for iPhone and Mac

[![Apple clients](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml/badge.svg)](https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml)

A native SwiftUI client for reviewing coding sessions. This early build runs a self-contained demo with a fictional repository, **Trail Notes**. There is no sign-in, model connection, filesystem access or command execution. Closing the window discards the session.

## Try it

Open **Fix route distance** to see a one-line patch. Collapse it, tap **Suggest a test**, then switch to the journal session. Drafts stay with their session. Start a new session from the compose button. On Mac, use Shift–Command–N for a session and Command–Return to send.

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
- **UI evidence** — The UI test records a screenshot of the sample review on each platform.

## License and contributions

The client, build scripts and sample assets are [GPL-3.0-only](LICENSE). See the [brand policy](TRADEMARKS.md) and [contribution guide](CONTRIBUTING.md). Contributors retain copyright and are asked for [additional permission](CLA.md) for official Apple distribution. Third-party dependencies and contributions must be reviewed before any store release.
