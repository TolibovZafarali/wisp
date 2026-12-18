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
2. Review the identifiers and team you are authorized to use before opening a signing workflow. In `Configuration`, copy `Personal.xcconfig.example` to `Personal.xcconfig`, which Git ignores. Replace the example team and bundle ID. The shared [project settings](../Configuration/Project.xcconfig) derive the extension ID by appending `.Share`, the test IDs with `Tests` and `UITests`, the group with `group.` and the container with `iCloud.`. Without overrides the app ID is `app.wisp.Wisp`. In Xcode check the **resolved** settings of both targets in Debug and Release. Target edits or command-line overrides may take precedence. Automatic signing can create or update account resources. Do that only with authorization.
3. For a signed Mac, use `WISP_MAC_IDENTITY = Apple Development` with the intended team. The local defaults retain the app sandbox, user-selected file access and camera entitlement on Mac. The extension gets its own sandbox. Leave `WISP_SERVICES = 0` for local use. The app relies on its own signing identity for the Keychain. Do not share a Keychain access group with the extension. Mac Release enables the [hardened runtime](https://developer.apple.com/documentation/security/hardened-runtime) and disables automatic base entitlement injection. Inspect both final signatures for the intended team, application identity, authorized key access and the absence of `com.apple.security.get-task-allow`. See [Apple’s profile reference](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles). Resolve missing identity or profile permissions before enrollment.
4. For iPhone, connect and trust the phone, enable Developer Mode if prompted, select it as the run destination and press **⌘R**. Review any registration or profile change first. The device needs a passcode. Authorize Face ID only when requested. Use a real biometric and passcode test after setup.
5. For Mac, select **My Mac** and press **⌘R**. For ongoing private testing, build a signed Release product, locate Wisp under **Products → Show in Finder** and copy the whole signed app to Applications. Preserve the previous build and backups. Verify signing, re-open, lock, unlock and restore before relying on an installation.
6. Personal development installations may expire. Refresh signing by rebuilding under the same identifiers. Never delete the application as a troubleshooting step without an independent verified backup. Keep the [offline reader and instructions](Recovery.md) with the backup plan.

Apple documents [running on a device](https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device), [capability availability](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) and [membership options](https://developer.apple.com/support/compare-memberships/). Only enable capabilities permitted for your team. No registration, membership purchase, cloud account change or schema deployment was performed during development.

## Optional private sync and incoming shares

These integrations require developer configuration. The shipping capabilities are deliberately separated from the default local builds. Use a development container and fictional documents for the first validation. The following steps describe enabling both integrations together.

1. Register the two explicit app IDs. Register one unique App Group, such as `group.com.example.Wisp`, and associate it with both targets on both platforms. Register one iCloud container, such as `iCloud.com.example.Wisp`. Enable **iCloud → CloudKit** on Wisp only and ensure that the same single container is the default on both devices. Review Apple's [App Groups guide](https://developer.apple.com/documentation/xcode/configuring-app-groups) and [iCloud guide](https://developer.apple.com/documentation/xcode/configuring-icloud-services).
2. Check the two derived service identifiers against the authorized resources. Override `WISP_APP_GROUP` and `WISP_CONTAINER` in the private configuration only if their registered values differ. Use one shared group on both targets and only the main app's default CloudKit container. Confirm the team is eligible for both services and both provisioning profiles include the correct entitlements.
3. Set `WISP_SERVICES = 1` in that private configuration to select these templates for device and Mac builds.

| Target | iOS device | macOS |
| --- | --- | --- |
| Wisp | `Configuration/SignedPhone.entitlements` | `Configuration/SignedMac.entitlements` |
| WispShare | `Configuration/SignedPhoneShare.entitlements` | `Configuration/SignedMacShare.entitlements` |

4. The switch sets `WISP_CLOUD WISP_SHARE` for the app, `WISP_SHARE` for the extension, and the extension activation rule. The default configuration uses `FALSEPREDICATE` to hide the disabled extension. Verify the resolved values and inspect the actual signed app and embedded extension with `codesign -d --entitlements :- <product-path>`. Check application identifiers, the team, App Group, sandbox on Mac, container and CloudKit environment. The extension should have no cloud or shared vault-key entitlement.
5. The switch is for both services together. To provision only one, keep it off and create separate target overrides with only the authorized compile conditions and matching entitlement files. Incoming sharing needs the group on both targets plus `SHARE_ENABLED = 1` on the extension. CloudKit needs only the main target with the cloud entitlement and flag. Xcode may add push notifications when adding CloudKit. Wisp uses foreground polling and has no remote-notification subscription code.
6. In **CloudKit Console → your container → Development → Schema**, use record type `WispLibrary` with a Bytes field `payload`, and `WispPart` with an Asset field `payload`. These may be created by the development build's first writes where permitted. The app accesses records by ID in the default zone of the [private database](https://developer.apple.com/documentation/cloudkit/ckcontainer/privateclouddatabase). The head ID is `library-v1`. Wisp uses no public records, query indexes, shared database or server keys. Keep both development builds in the same environment. Do not deploy a production schema as part of personal testing.
7. Enable iCloud on the first installation in **Settings → Storage & iCloud**. Wait for the first successful sync, verify a separate backup, then choose **Join existing iCloud vault** on an empty second installation using the same Apple account and recovery key. Authenticate locally. Never create two unrelated vaults expecting them to merge. Sync starts after unlock, after local updates settle, periodically while open and on manual refresh. Keep the app open for a large initial sync. If an account changes, reconnect the original account before retrying.
8. For incoming shares, open and unlock the main app once to publish a recipient public key. Enable Wisp under the system share extensions if needed. Explicitly share a fictional file, then unlock Wisp to finish import. The inbox supports up to 25 attachments and 24 MiB per file. Use the app’s direct import for larger sources. On a partial failure, **Retry failed files** in the same request retries only missing items. Check Recent before starting a new request. The extension never receives the vault's decryption key.

## Estimated recurring cost in the United States

| Configuration | Additional cost |
| --- | --- |
| Local processing and storage on existing hardware | $0 per month |
| Private sync using available iCloud capacity and an existing eligible membership | $0 additional storage cost |
| Optional iCloud+ 50 GB or 200 GB | $0.99 or $2.99 per month |
| Apple Developer Program if needed for the selected capabilities | $99 per year, equivalent to $8.25 per month |

Apple publishes [regional storage prices](https://support.apple.com/en-us/108047) and the [annual developer fee](https://developer.apple.com/programs/enroll/). Before applicable taxes, 50 GB plus a new annual membership averages $9.24 per month. With 200 GB it averages $11.24. Storage is shared with other iCloud uses. Budget space for retained versions, Recently Deleted, temporary transfers and independent backups. There is no per-page or per-query fee. No purchase is required to run the local fixtures and tests.
