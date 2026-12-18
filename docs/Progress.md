# Wisp implementation checklist

See the [December security and reliability review](Review.md) for the latest observed results, outstanding findings and limits of each verification.

Updated December 17, 2026. The original workspace contained an iPhone Home screen, five fictional documents, reusable SwiftUI components and tests. No approved reference PNG was present. The original SwiftUI layout, monochrome style, original Home captures and test cases were retained as the baseline. This is now one native application target for iPhone and Mac with a share extension and isolated test targets.

## Implemented and exercised locally

Checked items describe the implemented scope. Separate device checks and limits below still apply.

- [x] Extend the existing project and preserve light appearance, SF Pro, monochrome controls, Home navigation, independent scrolling, search and Dynamic Type support.
- [x] Replace normal sample usage with an empty, authenticated encrypted vault. Keep examples in Debug-only, isolated sessions.
- [x] Add initial recovery enrollment, verification, locked and empty states, restoration and optional local-model preferences.
- [x] Add atomic encrypted catalog updates, versioned encrypted blobs, encrypted thumbnails and text, disk-capacity checks, space reclamation, migration, integrity checks and recovery from interrupted writes.
- [x] Complete Home, recently opened documents, review queue, selection, list and grid, filters, contextual actions and favorites for folders and documents with manual ordering.
- [x] Implement the 15 initial categories, nested creation, icons, rename, move, path refresh, safe folder deletion and multi-document moves.
- [x] Add file, photo, share, drop and camera entry points. Stream file imports and calculate a SHA-256 digest over the exact bytes encrypted. Preserve original files and document failed batch items.
- [x] Implement document, receipt, card and multipage capture modes, original and edited PDFs, crop, rotate, order, retake, add/remove, grayscale, threshold, brightness, contrast, shadow adjustment and quality warnings.
- [x] Read PDF digital text first. Recognize image pages, checkpoint work, allow forced recognition and generate searchable copies. Extract supported Office and text formats.
- [x] Add structured local inference, conservative filing rules, owner and date checks, safe generated titles, review, family profiles, manual corrections and remembered locations.
- [x] Search actual unlocked records by filename, title, text, dates, person, type, folder, tags and related entities. Rank results, support natural phrases and suggest spellings.
- [x] Add zoom, thumbnails, page navigation, selection, text search, page operations, version history, duplicate, replace, merge, split and conversion.
- [x] Add export size review, selectable compression, explicit sharing, printing and image-based redaction. Keep the original in the vault. Large original files and selections can stream directly to a chosen folder.
- [x] Detect exact and potential near-duplicates. Offer text and metadata comparison, retaining one or both, and version-preserving replacement.
- [x] Add six expiration offsets, per-document overrides, date confirmation and private local notification scheduling.
- [x] Add Recently Deleted with a 30-calendar-day retention check on unlock, bulk and individual recovery, permanent removal with confirmation and conflict preservation.
- [x] Implement opt-in private CloudKit transport, authenticated encrypted parts, retry journal, version reconciliation, account safeguards and device enrollment. Validate with isolated transports.
- [x] Implement independent backup verification, fresh-device restore, standard ZIP export and a standalone Swift recovery reader.
- [x] Implement a native Mac sidebar, resizable panes, contextual menus, command-click selection, keyboard controls, Finder import, export and a Continuity Camera requestor.
- [x] Build, test and visually inspect native windows and simulator screens. Record actual results and open gates in [Testing](Testing.md).

## Implemented and awaiting device testing

- [ ] Signed Keychain identity, enrollment, Face ID, Touch ID, device credential fallback, secure lock after leaving the app, session changes and real-device restore.
- [ ] Camera permission handling, VisionKit detection, automatic/manual capture, flash, physical ID cards, scan fidelity, glare and blur detection, and Continuity Camera.
- [ ] Real provider integration for Photos, Files, Finder drops and external shares. Printer and AirDrop delivery. Schedule and receive local notifications on each device.
- [ ] Extended library usage on the target phones, thermal and memory pressure, accessibility and multilingual text recognition. The Mac model and Vision were exercised on generated test material.

## Blocked by configuration

- [ ] A valid signing team and device provisioning for trusted installations. No account, certificate, profile or purchase changes have been made.
- [ ] A common App Group and extension provisioning for incoming shares. The default build suppresses the unavailable share destination.
- [ ] A private development container for the main app on both platforms, user opt-in, and a live two-device sync and recovery drill. Only the App Group is shared with the extension. [Configuration and installation](Installation.md) provides the specific settings and schema.

## Limits and unfinished verification

- No independent security audit, physical loss-and-recovery drill, live private database test, years-long use, or broad accessibility certification has occurred. Do not use this as the only copy of sensitive records.
- Recognition runs off the main thread while unlocked. The iPhone cancels work on background lock, gives an active catalog commit limited completion time and resumes saved processing after unlock. There is no guaranteed unattended, locked-device OCR or cloud worker. Sync is periodic while open and retries after local activity and unlock.
- The document model keeps all searchable text and small thumbnails in an authenticated catalog. Large collections still require memory for the index and a catalog rewrite on commit. Processing is bounded. The app previews sources up to 256 MiB. Unencrypted ZIP and encrypted backup streaming provide retrieval for larger files. Unsaved camera sessions and sources interrupted before commit require another capture or import.
- Classification and recognition can be incomplete. Some complex Office formats yield partial text. Office previews are text-based, and form edits and signature preservation require the source application. Uzbek OCR was unavailable on the tested Vision runtime. See [Organization](Organization.md) and [Scanning](Scanning.md).
- Original scans start with the images delivered by VisionKit, after any system processing. Pages intentionally removed or retaken before saving are excluded. Redaction applies only to exported derivatives. Inspect every exported page.
- Standard OS panels and menus retain system chrome. The original visual design had no reference image in this workspace. Native screenshots are cataloged [here](../Screenshots/README.md).

## Changes prompted by validation

The tests and screenshot reviews exposed duplicate automatic paths after offline creation, hidden sheet controls in automation, tight desktop preview controls, preview scaling across rendering resolutions, repeated file reads and memory growth from temporary chunk buffers. These were addressed with stable folder IDs, visible-control queries, compact reader menus, explicit PDF scaling and bounded streaming. Regression coverage includes the eight requested searches, eight filing paths, recovery with bad credentials, retained conflicts and redaction checks against actual exported pixels.
