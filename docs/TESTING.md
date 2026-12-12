# Personal testing

## iPhone

Apple's supported free route uses [a Personal Team in Xcode](https://developer.apple.com/help/account/basics/about-your-developer-account/). Connect your phone to a Mac, select a team and unique bundle identifier in Signing & Capabilities, and run the shared scheme on your device. Free provisioning expires after seven days.

If you use Linux or Windows, an optional community route is [iloader](https://github.com/nab138/iloader). This third-party tool handles Apple credentials and may need updates when iOS changes. Only proceed if you trust it. Keep signing on your own computer. Never paste an Apple password, code or device pairing file into a GitHub issue, build log or workflow.

1. Unpack the **AdastrionCode-iphone** artifact from a successful main run. On Linux, run `sha256sum -c SHA256SUMS` inside the extracted folder.
2. Connect your iPhone by USB to the computer that will sign the build. Follow the tool's device setup instructions and import `AdastrionCode-unsigned.ipa` using your own test account. Follow Apple's prompts for local development.
3. If prompted on your phone, trust your computer, enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) and follow the device prompts. Open **Adastrion Code**. Check **Explore offline demo** first or sign in to a server you trust. Renew the local signature before it expires.

GitHub builds an unsigned device IPA. The package cannot be launched from Files on the phone. The signing tool runs locally on the computer connected to the phone. The workflow never needs an Apple Account, device pairing material or a live Adastrion session.

## First live test

1. On a private test project, create a Chat conversation with a model that supports photos. Use **+** and **Take photo**. Cancel once, then take a non-sensitive photo. Check the preview and removal before sending. If access is denied, try **Photos** or change the camera permission in Settings.
2. Ask a simple question about the photo and watch the answer stream. Open the same thread on the web. Lock the phone or switch networks during a second reply and reopen the conversation. Confirm that the prompt and answer each appear once. For an uncertain send, retry the unchanged draft so the same request ID is reused.
3. Switch chats with an unsent draft and check that the photo stays in its original chat. Drafts are in memory. Quitting the app or signing out discards them. Sending a document uploads it before the prompt is accepted. Removing an uploaded file from a draft does not delete it from the server.
4. Open **Computers**. Use an online computer with a test folder and App control enabled. Older server or companion versions show a read-only explanation. Start a Pi session and ask it to describe a file. Check the same conversation in the terminal. Take control, try a conflicting send in the terminal, then return control.
5. Review a small change with **Files and changes**. Try **Stop** on a running task. If the computer goes offline or a stop remains unconfirmed, check the task there before assuming work stopped.

## Mac

Open the universal app on a test Mac or build the shared scheme in Xcode. The downloadable package uses an ad hoc signature and lacks notarization. macOS may block it. Verify the same sign-in and remote workflows, resizing the sidebar, Shift–Command–N for a chat, Command–Return to send, light and dark appearances and VoiceOver labels.
