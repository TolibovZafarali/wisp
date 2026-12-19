# Wisp

A private document library for iPhone and Mac. Wisp uses a SwiftUI interface, a shared encrypted vault, local recognition, optional on-device organization and optional private iCloud synchronization. Both targets require version 26 or later of their operating system. There are no package dependencies, analytics, remote inference services or application subscriptions.

**Use fictional records for now.** The physical iPhone authentication, camera, notification, recovery and cross-device checks in the [validation guide](docs/Testing.md) are still open. Preserve independent originals and a verified backup before changing an installation.

## Run locally

1. Open [Wisp.xcodeproj](Wisp.xcodeproj) with Xcode. The verified toolchain is Xcode 27.3 and Swift 6. Select the **Wisp** scheme.
2. Choose **My Mac** or an iPhone simulator with iOS 26 or later. Press **⌘R**. Wisp starts at vault setup. Use **⌘U** to run the tests.
3. For a review without enrollment, use a Debug build. In **Product → Scheme → Edit Scheme → Run → Arguments**, add the launch argument `-WispFixtures`. Run again. This opens a fresh temporary library with five synthetic PDFs and an in-memory credential. Remove the argument before setting up your own vault. Release builds omit this path.
4. For real authentication and a physical installation, follow the [signing and setup guide](docs/Installation.md). The default build leaves private iCloud and the incoming share extension off. Import from Files or Finder works independently.

## First use

- For a new vault, choose **Next** on the welcome screen. Select **Use biometrics when available** and **Organize with the on-device model**, then choose **Next**. Both start unchecked and can be changed later in Settings. iCloud sync is optional where available.
- Save the recovery key and choose **I’ve saved my key**. Wisp can’t show it again after setup. Enter a four-digit Wisp PIN, choose **Next**, confirm the PIN, then choose **Create vault** and authenticate with your device.
- For an existing vault, choose **Restore encrypted backup** or **Join existing iCloud vault** on the welcome screen. Both skip the new vault options and require the matching recovery key, a new local PIN and device authentication.
- To unlock Wisp, use your PIN and device authentication. Older installations without a PIN still open with device authentication. Review the [recovery instructions](docs/Recovery.md) before storing anything important.
- Choose **Import files**, **Choose photos** or **Scan**. On Mac you can also drop files into the browser. Wisp encrypts originals before processing. It files high-confidence matches and places uncertain results in **Needs Review**. Import from within a folder to keep that location.
- To [add filing instructions](docs/Organization.md), use **… → Import instructions** on iPhone or **Review imports** on Mac before choosing files, photos or drops. Scans already show the optional field. A separate instruction on an individual file replaces the batch request for that file. Leaving review off keeps file imports immediate.
- Open a document for its preview. The top menu includes version history, recognized text, reprocessing and original export. The reader’s lower toolbar contains page editing, printing and **Export or split**. Review any redacted copy before sharing it.
- Tap the ellipsis for filters, selection, grid view, sorting, recent activity, deleted items and Settings. Long-press or right-click rows for actions. In Favorites list view, use the reorder menu to move items up or down.
- Mac shortcuts include **⌘O** to import, **⇧⌘N** for a folder, **⇧⌘S** to scan, **⌘F** to search, **⌘1–3** to change views, **⌘,** for settings and **⌘L** to lock. Command-click adds documents to a selection.

## Project map

| Directory | Responsibility |
| --- | --- |
| `Wisp/App`, `Home`, `Views`, `DesignSystem` | Window, onboarding, workspace, viewer, sheets and reusable monochrome controls |
| `Wisp/Shared`, `Library` | Documents, versions, folders, conflict rules, background work, local reminders and transactional updates |
| `Wisp/Security` | Authentication, authenticated encryption, atomic files, backups, recovery command, ZIP streaming and optional synchronization |
| `Wisp/Intelligence` | PDF, image and Office text extraction, local recognition, language processing, classification, naming, search and duplicate analysis |
| `Wisp/Media`, `Platform` | Camera and scanner, native reader, page tools, export, printing, redaction, privacy and platform integration |
| `Transfer`, `WispShare`, `Configuration` | Encrypted share inbox, share extension, Info property lists and signing templates |
| `WispTests`, `WispUITests`, `Screenshots` | Tests, synthetic workflows and captured native windows and screens |

## Documentation

- [Security, reliability and readiness review](docs/Review.md)
- [Feature checklist and remaining limits](docs/Progress.md)
- [Installation, optional capabilities and operating costs](docs/Installation.md)
- [Build results and physical-device checklist](docs/Testing.md)
- [Screenshot index](Screenshots/README.md)
- [Security architecture and threat model](docs/Security.md)
- [Encrypted backup, restore and standalone retrieval](docs/Recovery.md)
- [Scanning, editing, compression and redaction](docs/Scanning.md)
- [Extraction, organization and offline search](docs/Organization.md)
