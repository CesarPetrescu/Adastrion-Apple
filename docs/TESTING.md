# Personal testing

## iPhone

Apple's supported free route uses [a Personal Team in Xcode](https://developer.apple.com/help/account/basics/about-your-developer-account/). Connect your phone to a Mac, select a team and unique bundle identifier in Signing & Capabilities, and run the shared scheme on your device. Free provisioning expires after seven days.

If you use Linux or Windows, an optional community route is [iloader](https://github.com/nab138/iloader). This third-party tool handles Apple credentials and may need updates when iOS changes. Only proceed if you trust it. Keep signing on your own computer. Never paste an Apple password, code or device pairing file into a GitHub issue, build log or workflow.

1. Unpack the **AdastrionCode-iphone** artifact from a successful main run. On Linux, run `sha256sum -c SHA256SUMS` inside the extracted folder.
2. Connect your iPhone by USB to the computer that will sign the build. Follow the tool's device setup instructions and import `AdastrionCode-unsigned.ipa` using your own test account. Follow Apple's prompts for local development.
3. Launch the demo. Try switching sessions with a draft, toggling a patch and sending a message. Reopen after quitting and verify that the sample sessions reset. Check renewal before relying on this setup.

No Apple certificates, signing keys, account secrets or private server are part of the CI build.

## Mac

Build the app in Xcode on Apple silicon. Check that the sidebar can collapse, the changes are readable at narrow widths, and Shift–Command–N and Command–Return work with a hardware keyboard. Verify light and dark appearances and VoiceOver labels.
