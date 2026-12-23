# Personal testing

## iPhone

Apple's supported free route uses [a Personal Team in Xcode](https://developer.apple.com/help/account/basics/about-your-developer-account/). Connect your phone to a Mac, select a team and unique bundle identifier in Signing & Capabilities, and run the shared scheme on your device. Free provisioning expires after seven days.

If you use Linux or Windows, an optional community route is [iloader](https://github.com/nab138/iloader). This third-party tool handles Apple credentials and may need updates when iOS changes. Only proceed if you trust it. Keep signing on your own computer. Never paste an Apple password, code or device pairing file into a GitHub issue, build log or workflow.

1. Unpack the **AdastrionCode-iphone** artifact from a successful main run. On Linux, run `sha256sum -c SHA256SUMS` inside the extracted folder.
2. Connect your iPhone by USB to the computer that will sign the build. Follow the tool's device setup instructions and import `AdastrionCode-unsigned.ipa` using your own test account. Follow Apple's prompts for local development.
3. If prompted on your phone, trust your computer, enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) and follow the device prompts. Open **Adastrion Code**. Check **Explore offline demo** first or sign in to a server you trust. Renew the local signature before it expires.

### Share extension and background alerts with a free account

The IPA carries a Share extension (`PlugIns/AdastrionShare.appex`, ID `<app ID>.share`). Use iloader 2.4.0 or later: it signs extensions with the app's own App ID and profile and registers one App Group, `group.<app ID>`, for every app it installs. The whole app, extension included, uses **one App ID** of the ten a free account may register per seven days, and none if this bundle ID was installed before. Import the IPA as usual; there is nothing to choose. Older iloader releases register an extra App ID for the extension. When signing in Xcode with a paid team instead, add the App Groups capability with `group.<app bundle ID>` to both targets; without it, sharing says so and Open in Adastrion Code still works.

1. Share a link, text, photo or file from another app and pick **Adastrion Code**. If it is missing, scroll the app row to **More** and turn it on. Pick a recent chat, a project for a new chat, or **New chat**, then **Add**. Nothing is sent; the next time Adastrion Code opens, the item is in that chat's composer. If the share sheet says the copy was signed without an App Group, use **Open in Adastrion Code** from Files instead, which needs no App Group.
2. Turn on **Account settings → Alerts in the background** and allow notifications. Background App Refresh must be on for the app in Settings. iOS decides when checks run, often hours apart and never in Low Power Mode or after the app is swiped away. Each finished reply, question or Inbox item alerts once; tapping opens the chat or the Inbox. Signing out removes alerts and pending shares.

GitHub builds an unsigned device IPA. The package cannot be launched from Files on the phone. The signing tool runs locally on the computer connected to the phone. The workflow never needs an Apple Account, device pairing material or a live Adastrion session.

## First live test

1. On a private test project, create a Chat conversation with a model that supports photos. Use **+** and **Take photo**. Cancel once, then take a non-sensitive photo. Check the preview and removal before sending. If access is denied, try **Photos** or change the camera permission in Settings.
2. Ask a simple question about the photo and watch the answer stream. Open the same thread on the web. Lock the phone or switch networks during a second reply and reopen the conversation. Confirm that the prompt and answer each appear once. For an uncertain send, retry the unchanged draft so the same request ID is reused.
3. Switch chats with an unsent draft and check that the photo stays in its original chat. By default, drafts stay in memory. With **Keep text drafts in Keychain** enabled, text-only conversation drafts can be restored in the same signed-in session. Attachment and group drafts stay in memory. Signing out clears saved drafts. Sending a document uploads it before the prompt is accepted. Removing an uploaded file from a draft does not delete it from the server.
4. Open **Computers**. Use an online computer with a test folder and App control enabled. Older server or companion versions show a read-only explanation. Start a Pi session and ask it to describe a file. Check the same conversation in the terminal. Take control, try a conflicting send in the terminal, then return control.
5. Review a small change with **Files and changes**. Try **Stop** on a running task. If the computer goes offline or a stop remains unconfirmed, check the task there before assuming work stopped.

## Mac

Open the universal app on a test Mac or build the shared scheme in Xcode. The downloadable package uses an ad hoc signature and lacks notarization. macOS may block it. Verify the same sign-in and remote workflows, resizing the sidebar, Shift–Command–N for a chat, Command–Return to send, light and dark appearances and VoiceOver labels.

## Testing 0.3 features individually

Use a disposable project and two test accounts for these checks. Keep the computer, account and group permissions narrow. The public workflow runs shared client tests and synthetic UI tests. It has no paired phone, account credentials or live server.

1. Enable text draft recovery under **Account settings**. Type a message in a regular chat, wait a second, terminate and reopen the app. Check that the draft reappears for the same signed-in account without sending. Send once, reopen and check that the composer stays empty. Disable recovery and sign out before switching accounts.
2. Use **Manage projects** to invite the second account. Verify visibility after accepting, then remove access and refresh from the second account.
3. In a shared test project, open **Group chats**. Send a small text file. Reply as the second account and check the downloaded bytes. Test editing, pinning and marking messages read. Archive and unarchive the group.
4. Create a folder in **My files**. Upload one document, rename it and find it by search. Move it to trash, restore it and compare an exported copy. Repeat under the project library.
5. Under **Team and Inbox**, review the selected teammate and destination before sending a small task. Check its status, then stop it. Save a future routine and verify that it starts disabled. Inspect approvals separately in the server panel.
6. In an Agent chat, set a small goal with turn and token limits. Check pause, resume and cancel. For a project with an independent verifier, open **Chat tools and workers**, select the verifier and expand a recorded check. Compare the output with the server.
7. From **Files and transfers**, choose an example document. Prepare a local export, then save it and compare its hash. Repeat with a second workspace. Check the recipient, path and hash before approving a transfer. Exports in the native file pickers are limited to 32 MB.
8. With chat alerts enabled, leave a running conversation for another one. Check the banner when the first conversation finishes. Test a valid chat link and reject one from a different host. Confirm that opening a draft link sends nothing.
9. Verify the signed-in panels with an ordinary account. Confirm that the visible host matches the configured server. Check the editor, browser, research, settings, approvals and group threads against that deployment. Sign out and confirm that another account cannot see the previous session.

### Live 1.2, camera and app sharing

Use a test account on a server that offers Live 1.2, and nothing private in view. A simulator has no camera and proves none of this.

1. Start **Live voice** from chat actions and end it. It should work as before. Then start **Live 1.2 with camera and screen**. The camera indicator of iOS must stay off until you tap **Show camera**.
2. Deny camera access once. The call should continue and say how to allow it. Allow it in Settings and call again. Check the picture upright in portrait and both landscapes, flip to the front camera and ask Live to read a printed word. Only your own front preview is mirrored.
3. Mute while the camera is on, then ask Live after **Stop sharing** what it sees now. The green iOS indicator should go out at once and the voice should continue.
4. Tap **Share this app**, accept the iOS prompt and scroll the chat behind the smaller call. Decline the prompt once. Check that the voice is not cut when the recording starts or stops, and that text is readable to Live in portrait and landscape.
5. While sharing, open the app switcher, lock the phone, take a phone call, and switch between Wi-Fi and cellular. Sharing must stop each time and never start again by itself.
6. Repeat with the earpiece, the speaker, wired and Bluetooth headphones. Sharing moves the sound from the earpiece to the speaker and back.
7. End the call while sharing. Microphone and camera indicators should go out at once. Start another call directly after it.

For actual phone testing, record the installed version and build number separately from simulator results. Real camera permissions, Keychain persistence across restarts, suspension, network changes and locally signed installation all need device checks.
