# Installation and optional capabilities

The project has one multiplatform Wisp target and an embedded WispShare extension. The Wisp scheme is shared. Build locally with Xcode and a recent SDK supporting Swift 6. The tested version is Xcode 27.3 on Apple silicon. Deployment targets are iOS 26 and macOS 26. Keep one stable signing team, bundle identity and container per installation.

## Local build and review

Open `Wisp.xcodeproj` and choose Wisp. Run on an iPhone simulator or My Mac. A normal launch starts with an empty vault setup screen. For a temporary, isolated demonstration use the Debug launch argument `-WispFixtures`. Optional additional arguments `-WispReview` and `-WispEmpty` exercise the review queue and empty library. The normal application never populates a user's vault with examples.

With the default project settings, local Mac builds are sandboxed and use **Sign to Run Locally**. This configuration can exercise the interface and isolated tests. The data-protection Keychain requires a valid application identity. Treat local ad hoc signing and simulators as development environments. An authentication or Keychain failure stops enrollment. Wisp has no fallback that stores a plaintext master key.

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
4. For iPhone, use the internal TestFlight procedure below. Keep a device passcode enabled. Test Face ID and passcode fallback with fictional files after setup.
5. For Mac, select **My Mac** and press **⌘R**. For ongoing private testing, build a signed Release product, locate Wisp under **Products → Show in Finder** and copy the whole signed app to Applications. Preserve the previous build and backups. Verify signing, re-open, lock, unlock and restore before relying on an installation.
6. Personal development installations may expire. Refresh signing by rebuilding under the same identifiers. Never delete the application as a troubleshooting step without an independent verified backup. Keep the [offline reader and instructions](Recovery.md) with the backup plan.

## Private iPhone installation

For this installation the registered host is `com.cfstudios.Wisp`, the extension is `com.cfstudios.Wisp.Share` and the shared group is `group.com.cfstudios.Wisp`. Apple declined the original local identifiers. Keep the earlier development build and sandbox separate. Wisp never moves a library across identities automatically. Use a verified encrypted backup and recovery key on an empty destination for a deliberate transfer.

1. Configure the paid team in **Xcode → Settings → Apple Accounts**. App Store Connect in a browser and Xcode authenticate separately. Leave secrets out of project files, shell arguments and build logs.
2. For local vaults with incoming shares, set `WISP_SERVICES = 2`. Use a Release archive for **Any iOS Device**, and check the host and extension identifiers, permissions and build numbers. Manual profile selection uses `WISP_HOST_PROFILE` and `WISP_EXTENSION_PROFILE` separately. The archive can carry development signatures before distribution. Never install this archive directly.
3. Check that no additional testers or automatic distribution groups are enabled. Validate the archive. Choose **TestFlight Internal Only** in Organizer or use [InternalUpload.plist](../Configuration/InternalUpload.plist) with `xcodebuild -exportArchive`, the archive path and the intended team. This preset fixes the build number and leaves symbol upload off. Xcode must [sign for distribution](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/) and [upload the build](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/). A successful archive alone cannot be installed from TestFlight.
4. Check processing and any compliance questions in App Store Connect. Obtain the account holder's confirmation before making an encryption declaration. Assign a processed internal build only to **Wisp Personal** after confirming that the account holder is the only tester. Check invitation status before sending or resending. See [Apple's internal testing guide](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/).
5. Install Apple's **TestFlight** app on iPhone. Open the invitation on that iPhone, accept it if prompted and choose **Install** next to **Wisp**. Start with fictional material. Verify locking, reopening and restoring a separate backup before relying on the installation. Save a verified backup before a build expires.

### Encryption review before distribution

The vault and encrypted inbox use Apple CryptoKit for AES-GCM, Curve25519, key derivation, hashing and authentication. Keychain protection uses Security and LocalAuthentication. Wisp defines file formats and record layouts. It includes no separate cryptographic library. Consult [Apple’s encryption documentation table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/) for the actual build and present any declaration to the account holder. The project leaves the export compliance key unset.

## Optional private sync and incoming shares

Choose the service mode in the untracked personal configuration. The shared project defaults to mode 0. Use fictional records for validation.

| Mode | Host and extension |
| --- | --- |
| `0` | Local vault only. The extension stays hidden. |
| `2` | Local vault and encrypted share inbox. The host and extension each have the App Group. Neither receives CloudKit access. |
| `1` | Encrypted share inbox plus opt-in private sync. Only the host receives CloudKit access. |

To prepare both services for testing, follow these steps.

1. Register the two explicit app IDs. Register one unique App Group, such as `group.com.example.Wisp`, and associate it with both targets on both platforms. Register one iCloud container, such as `iCloud.com.example.Wisp`. Enable **iCloud → CloudKit** on Wisp only and ensure that the same single container is the default on both devices. Review Apple's [App Groups guide](https://developer.apple.com/documentation/xcode/configuring-app-groups) and [iCloud guide](https://developer.apple.com/documentation/xcode/configuring-icloud-services).
2. Check the two derived service identifiers against the authorized resources. Override `WISP_APP_GROUP` and `WISP_CONTAINER` in the private configuration only if their registered values differ. Use one shared group on both targets and only the main app's default CloudKit container. Confirm the team is eligible for both services and both provisioning profiles include the correct entitlements.
3. Set `WISP_SERVICES = 1` in that private configuration to select these templates for device and Mac builds.

| Target | iOS device | macOS |
| --- | --- | --- |
| Wisp | `Configuration/SignedPhone.entitlements` | `Configuration/SignedMac.entitlements` |
| WispShare | `Configuration/SignedPhoneShare.entitlements` | `Configuration/SignedMacShare.entitlements` |

4. Mode 1 sets `WISP_CLOUD WISP_SHARE` for the app, `WISP_SHARE` for the extension, and the extension activation rule. The default configuration uses `FALSEPREDICATE` to hide the disabled extension. Verify the resolved values and inspect the actual signed app and embedded extension with `codesign -d --entitlements :- <product-path>`. Check application identifiers, the team, App Group, sandbox on Mac, container and CloudKit environment. The extension should have no cloud or shared vault-key entitlement.
5. Use mode 2 while production sync is unavailable. The Mac host uses `InboxMac.entitlements`. On iOS both targets use the group-only template. Wisp uses foreground polling for sync and requires no remote-notification subscription.
6. In **CloudKit Console → your container → Development → Schema**, use record type `WispLibrary` with a Bytes field `payload`, and `WispPart` with an Asset field `payload`. These may be created by the development build's first writes where permitted. The app accesses records by ID in the default zone of the [private database](https://developer.apple.com/documentation/cloudkit/ckcontainer/privateclouddatabase). The head ID is `library-v1`. Wisp uses no public records, query indexes, shared database or server keys. Keep both development builds in the same environment. The templates default to `WISP_CLOUD_ENVIRONMENT = Development`. For an approved cloud-enabled release, set `WISP_CLOUD_ENVIRONMENT[config=Release] = Production` on the host in the private configuration. TestFlight uses the production environment. Before a cloud-enabled release, review the pending [schema changes](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema), obtain explicit approval for deployment and verify both record types. Inspect the distribution host for the registered container and the Production environment, then verify a two-device join, edits, conflict copies and offline recovery.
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
