# Signing and update channels

## Personal builds

The normal workflow uses public runners without any signing credentials. The iPhone and watch artifacts need local signing. The universal Mac archive uses an ad hoc signature and receives manual updates. Open **This Mac → Updates** for the test builds. Check the SHA256SUMS in the artifact before installing.

Use the same signing account and application identifier for in-place upgrades. If your signer changes the identifier, the system can create another app with a different Keychain and storage. Signing a watch app is a separate step. The iPhone IPA does not contain a watch bundle.

## Provisioned iPhone development builds

Register the app and its share extension in Xcode. Enable the app group `group.<bundle-id>` on both targets and enable Associated Domains and Push Notifications on the app. Install matching development profiles. Supply your own team ID, application identifier and HTTPS host.

```sh
bash scripts/signed-iphone.sh TEAM123456 com.example.code chat.example.org
```

The script verifies the development entitlement after building. It uses no production keys. The server must serve `/.well-known/apple-app-site-association` for the same team and bundle identifier, and support the Apple push registration API with credentials for the matching APNs environment. Keep the provider key on the server. An ordinary install still supports pasted HTTPS links, custom links and opt-in background checks.

For release testing, verify the HTTPS association on a freshly installed device. Open a chat link from another app. Opt into notifications, close the app, send a test alert and tap it. Repeat after logout and a different sign-in to verify isolation. Never test with private chat content.

## Mac distribution

The optional script below submits a signed build to Apple's notary service. It runs only when invoked explicitly. Use a Mac with a Developer ID Application certificate, a Keychain profile for notarytool and the matching [Sparkle](https://sparkle-project.org/documentation/) release tools on PATH. Create and back up the Sparkle signing key locally. Supply its public key and a dedicated HTTPS appcast URL. The matching private key must be available to generate_appcast through Keychain.

```sh
bash scripts/signed-mac.sh --notarize "Developer ID Application: Example (TEAM123456)" https://downloads.example.org/releases/appcast.xml "$PUBLIC_ED_KEY" "$NOTARY_PROFILE"
```

Use a new increasing build number for each release. The script signs the nested Sparkle components and the app, checks the signatures, submits the ZIP to Apple, staples the accepted result and prepares a local feed in `build/distribution`. Review the feed, test its signatures and check an upgrade between two consecutive signed builds before publishing. The script does not publish artifacts. Test updates while idle, during a Pi run and with a server installation hold.

See Apple's [provisioning capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-ios), [associated domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains), [APNs registration](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns) and [notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
