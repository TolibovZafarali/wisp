# Installation and optional capabilities

The project has one multiplatform Wisp target and an embedded WispShare extension. The Wisp scheme is shared. Build locally with Xcode and a recent SDK supporting Swift 6. The tested version is Xcode 27.3 on Apple silicon. Deployment targets are iOS 26 and macOS 26. Keep one stable signing team, bundle identity and container per installation.

## Local build and review

Open `Wisp.xcodeproj` and choose Wisp. Run on an iPhone simulator or My Mac. A normal launch starts with an empty vault setup screen. For a temporary, isolated demonstration use the Debug launch argument `-WispFixtures`. Optional additional arguments `-WispReview` and `-WispEmpty` exercise the review queue and empty library. The normal application never populates a user's vault with examples.

Local Mac builds are sandboxed and use **Sign to Run Locally**. This configuration can exercise the interface and isolated tests. The data-protection Keychain requires a valid application identity. Treat local ad hoc signing and simulators as development environments. An authentication or Keychain failure stops enrollment. Wisp has no fallback that stores a plaintext master key.

Use these Terminal commands from the project root to build without touching developer account settings.

```sh
xcodebuild -project Wisp.xcodeproj -scheme Wisp -destination 'platform=macOS,arch=arm64' build
xcodebuild -project Wisp.xcodeproj -scheme Wisp -destination 'generic/platform=iOS' -configuration Release CODE_SIGNING_ALLOWED=NO build
```

The second command checks device compilation. Its output cannot be installed on iPhone until signed.

## Signed personal installations

1. Back up any existing library and verify the recovery key before changing bundle identifiers, team or container. Each identifier has separate storage and key access.
2. In Xcode **Settings → Accounts**, select the intended Apple account. Under **Signing & Capabilities**, select the same team for Wisp and WispShare. Set a unique reverse-DNS identifier for Wisp and append `.Share` for WispShare. The project defaults are `app.wisp.Wisp` and `app.wisp.Wisp.Share`. Update the test bundle identifiers too if the team requires it. Keep the same app identifier across platforms.
3. For a signed Mac app, replace the explicit macOS **Code Signing Identity** value `-` on both targets with **Apple Development** for the build configuration you are running. Keep the app sandbox. Local Mac entitlements grant the main app user-selected read/write access and camera access. The extension gets its own sandbox. With cloud features off, retain the local entitlements and keep the optional flags unset.
4. For iPhone, connect and trust the phone, enable Developer Mode if prompted, select it as the run destination and press **⌘R**. Review any registration or profile change first. The device needs a passcode. Authorize Face ID only when requested. Use a real biometric and passcode test after setup.
5. For Mac, select **My Mac** and press **⌘R**. For ongoing private testing, build a signed Release product, locate Wisp under **Products → Show in Finder** and copy the whole signed app to Applications. Preserve the previous build and backups. Verify signing, re-open, lock, unlock and restore before relying on an installation.
6. Personal development installations may expire. Refresh signing by rebuilding under the same identifiers. Never delete the application as a troubleshooting step without an independent verified backup. Keep the [offline reader and instructions](Recovery.md) with the backup plan.

Apple documents [running on a device](https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device), [capability availability](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) and [membership options](https://developer.apple.com/support/compare-memberships/). Only enable capabilities permitted for your team. No registration, membership purchase, cloud account change or schema deployment was performed during development.

## Optional private sync and incoming shares

These integrations require developer configuration. The shipping capabilities are deliberately separated from the default local builds. Use a development container and fictional documents for the first validation. The following steps describe enabling both integrations together.

1. Register the two explicit app IDs. Register one unique App Group, such as `group.com.example.Wisp`, and associate it with both targets on both platforms. Register one iCloud container, such as `iCloud.com.example.Wisp`. Enable **iCloud → CloudKit** on Wisp only and ensure that the same single container is the default on both devices. Review Apple's [App Groups guide](https://developer.apple.com/documentation/xcode/configuring-app-groups) and [iCloud guide](https://developer.apple.com/documentation/xcode/configuring-icloud-services).
2. In the project Build Settings set `WISP_APP_GROUP` and `WISP_CONTAINER` to the actual identifiers. The first is expanded into both Info files. The signed entitlement templates expand both build settings. Choose the signing team and profiles that include the registered capabilities. Keep the main app and extension in the same App Group.
3. Set **Code Signing Entitlements** per platform on the appropriate targets using the following files. Replace the existing macOS-specific local overrides. Select these templates only on provisioned configurations.

| Target | iOS device | macOS |
| --- | --- | --- |
| Wisp | `Configuration/SignedPhone.entitlements` | `Configuration/SignedMac.entitlements` |
| WispShare | `Configuration/SignedPhoneShare.entitlements` | `Configuration/SignedMacShare.entitlements` |

4. Set **Active Compilation Conditions** on Wisp to `$(inherited) WISP_CLOUD WISP_SHARE` and on WispShare to `$(inherited) WISP_SHARE`. Set the WispShare user-defined build setting `SHARE_ENABLED` to `1`. Keep `DEBUG` inherited for Debug tests. The plist preprocessor activates the system extension only in this configuration. Clean the build folder, regenerate authorized profiles and rebuild. Inspect the entitlements on the built app and its embedded extension with `codesign -d --entitlements :- <product-path>`.
5. For sync only, remove the application-groups entry from a copy of the app template, use that file, retain the extension's local signing settings and enable only `WISP_CLOUD`. For incoming shares only, remove both iCloud entries from copies of the main templates, omit `WISP_CLOUD` and enable the App Group and both share flags. Keep the default configuration free of capabilities you have not provisioned.
6. In **CloudKit Console → your container → Development → Schema**, use record type `WispLibrary` with a Bytes field `payload`, and `WispPart` with an Asset field `payload`. These may be created by the development build's first writes where permitted. The app accesses records by ID in the default zone of the [private database](https://developer.apple.com/documentation/cloudkit/ckcontainer/privateclouddatabase). The head ID is `library-v1`. No public records, query indexes, shared database, push capability or server keys are needed. Keep both development builds in the same environment. Do not deploy a production schema as part of personal testing.
7. Enable iCloud on the first installation in **Settings → Storage & iCloud**. Wait for the first successful sync, verify a separate backup, then choose **Join existing iCloud vault** on an empty second installation using the same Apple account and recovery key. Authenticate locally. Never create two unrelated vaults expecting them to merge. Sync starts after unlock, after local updates settle, periodically while open and on manual refresh. Keep the app open for a large initial sync. If an account changes, reconnect the original account before retrying.
8. For incoming shares, open and unlock the main app once to publish a recipient public key. Enable Wisp under the system share extensions if needed. Explicitly share a fictional file, then unlock Wisp to finish import. The inbox supports up to 25 attachments and 24 MiB per file. Use the app’s direct import for larger sources. On a partial failure check Recent before retrying. The extension never receives the vault's decryption key.

## Estimated recurring cost in the United States

| Configuration | Additional cost |
| --- | --- |
| Local processing and storage on existing hardware | $0 per month |
| Private sync using available iCloud capacity and an existing eligible membership | $0 additional storage cost |
| Optional iCloud+ 50 GB or 200 GB | $0.99 or $2.99 per month |
| Apple Developer Program if needed for the selected capabilities | $99 per year, equivalent to $8.25 per month |

Apple publishes [regional storage prices](https://support.apple.com/en-us/108047) and the [annual developer fee](https://developer.apple.com/programs/enroll/). Before applicable taxes, 50 GB plus a new annual membership averages $9.24 per month. With 200 GB it averages $11.24. Storage is shared with other iCloud uses. Budget space for retained versions, Recently Deleted, temporary transfers and independent backups. There is no per-page or per-query fee. No purchase is required to run the local fixtures and tests.
