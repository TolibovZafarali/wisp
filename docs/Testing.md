# Validation and release gates

**Latest results** are in the [security and reliability review](Review.md). The earlier development runs below are retained for comparison and overlap with the new suites. Use the physical-device checklist at the end of this page for the remaining release gates.

Local verification took place December 17, 2026 using Xcode 27.3, Apple silicon macOS 26.7.3 and iOS 26.5 simulators. All documents, identities and accounts used by tests were fictional. The tests that require an unlocked vault use an isolated temporary directory and in-memory test credential. They use the actual storage, recognition, export and recovery services. There is no test bypass for a normal user vault.

## Earlier build and test record

| Environment | Outcome |
| --- | --- |
| iPhone 17 Pro Max, iOS 26.5 simulator | 68 Swift Testing cases passed. 15 distinct interface cases passed across three runs. These covered ten library and Home flows, two access flows, the two-page scan editor, multiple selection and moving, and version history with recognized text and export. Landscape was repeated after fixing a portrait crop in the test attachment. |
| iPhone SE, third generation, iOS 26.5 simulator | 68 Swift Testing cases passed in the final run. All ten initial interface cases passed across the first runs and targeted reruns. Smaller-screen checks included keyboard search, landscape, the last visible row, settings, review, recovery from trash, details, page editing and redaction. A separate Home capture checked the accessibility-extra-large text setting with dark system appearance. Wisp remained light. |
| Native Mac | 68 Swift Testing cases passed. Four interface tests passed. Verified the reader at 1,140 × 760 and 890 × 760 points. |
| Release builds | Local Mac build succeeded and passed a deep, strict code signature check with ad hoc signing. Generic iPhone build succeeded with signing off. Both optional integrations compiled in unsigned Release builds for both platforms. Verified the incoming extension’s activation rule changes with configuration. |
| Standalone recovery | Command-line reader built independently. A tested encrypted backup yielded a readable ZIP without starting Wisp. Invalid keys and output collisions were rejected. |

Counts describe the individual suites at their latest tested revisions. They exclude repeated runs. The expanded suite was built and run in groups. Simulator performance is not representative of phone hardware. Non-fatal tool diagnostics included skipped App Intents metadata, an already-signed extension binary and system shortcut service messages. No App Intents or Spotlight indexing are enabled.

### Recorded Xcode test batches

The following results are from the Xcode result bundles. A batch includes both service and interface tests when selected. Rows overlap, particularly the landscape and service checks, and should not be added together.

| Run | Passed | Failed | Skipped |
| --- | ---: | ---: | ---: |
| iPhone 17 Pro Max · original workflows | 77 | 0 | 0 |
| iPhone 17 Pro Max · processing, setup, scans | 71 | 0 | 0 |
| iPhone 17 Pro Max · selection, history, landscape | 3 | 0 | 0 |
| iPhone SE · final service and navigation checks | 70 | 0 | 0 |
| Mac · final complete suite | 72 | 0 | 0 |

### What the tests establish

- The workflow tests exercise file imports, partial batches, encrypted storage, deletion, duplicate handoff, manual corrections, interrupted processing, offline search, version retention, migration, streaming exports, a lock cycle and fresh-directory recovery. Keys, ciphertext and backups are verified against wrong-key and tampering cases.
- The organization tests exercise digital PDF extraction, Vision text recognition, searchable output, rich text, Office samples, untrusted instructions, ambiguous families and dates, duplicate scoring and all eight requested filing and query examples. A separate native model check returned structured fields and query subjects on this Mac. Model unavailability was injected in a test. English and Russian synthetic text were recognized. This runtime did not advertise Uzbek recognition.
- A redaction test draws a real mark and opens the derived copy. Pixel tests cover rotated pages and several resolutions. Additional tests check removal of text, annotations and source metadata, as well as invalid selections, password protection, compression limits, page ordering and cancellation. See [scanning and export](Scanning.md).
- An isolated transport exercises offline writes, conflicts, competing publication, retries, changed accounts, join, lock during sync and interrupted cleanup. It does not contact an Apple account. The extension test encrypts a synthetic payload in a temporary inbox, verifies it, then rejects substitution and tampering.
- The screenshot review led to changes to narrow-window reader controls and page scaling. The two scan-editor input pages were generated locally, then edited, reordered, saved, opened and paged through in the simulator. See [native screenshots](../Screenshots/README.md).

### Scale checks

An optimized Mac storage harness committed 2,000 synthetic objects of about 4 KiB each in a batch, plus 13.5 MB of repetitive metadata. Reopen, integrity checks, encrypted backup creation and verification, and streamed ZIP export were included. The measured run took about 2.3 seconds with roughly 158 MB peak resident memory. A separate 257 MiB file was ingested, hashed, backed up, restored and independently extracted into ZIP with a matching digest. This check exercised the streaming storage path, outside the interactive preview size limit.

On 2,400 documents with about 10 MB of searchable text, six median engine times were 17–90 ms on the Mac. [Search measurements](Organization.md) explain the workload and exclusions. These checks do not establish UI performance on thousands of full-resolution scans. Test on the actual phone before bulk migration.

## Repeat the tests

In Xcode choose the **Wisp** scheme and run **Product → Test** on My Mac, then on a simulator. For the command line, substitute an installed simulator from `xcrun simctl list devices available`. Use a fresh result path if you add `-resultBundlePath`.

```sh
xcodebuild -project Wisp.xcodeproj -scheme Wisp -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO WISP_BUNDLE_ID=app.wisp.IsolatedReview WISP_SERVICES=0 test
xcodebuild -project Wisp.xcodeproj -scheme Wisp -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max,OS=26.5' -parallel-testing-enabled NO WISP_BUNDLE_ID=app.wisp.IsolatedReview WISP_SERVICES=0 test
```

In the Test report, expand the individual interface tests to view their attachments. Use temporary directories and generated data. Never use personal records in a test or capture an enrollment key.

## Required physical and signed checks

Use a throwaway library containing fictional data only. Do not erase the working library to simulate a lost device.

- [ ] Install the signed app on both devices. Verify the sandbox, Keychain, application identifiers, profiles and extension entitlements. Open without an account or network in local mode.
- [ ] Create and confirm a new recovery key. Try an incorrect confirmation, cancel device authentication, then complete enrollment. Confirm Face ID, Touch ID, disabled biometrics and device credential fallback. Verify storage cannot open without authentication after force-quit or reboot.
- [ ] Check timeout during reading, input activity, backgrounding, task switcher, device lock, Mac display sleep, user switching and returning after a timeout. Recheck with a document, modal sheet, password prompt and export in progress.
- [ ] Try camera denial and grant. Compare automatic and manual captures, flash, rotated pages, crop, glare and blur warnings, a two-sided ID, receipt, retake, page order and the unenhanced version. Test Continuity Camera and Finder drops.
- [ ] Import multiple fictional documents via Files, iCloud Drive, photo picker, Finder and the provisioned share extension. Include a damaged file, wrong PDF password, a large file, a near-duplicate, a mixed batch and a disconnected provider. Confirm every successful file by hash.
- [ ] Exercise offline recognition, confirm a folder and owner, force-quit during a multi-page job, reopen and verify resumed pages and search. Repeat with the on-device model unavailable. Check spelling variations, bilingual scans and several similar family names.
- [ ] Test Dynamic Type and VoiceOver, large titles, dark system appearance, mouse and keyboard operation, zoom, multiple selection, nested folders, empty views and long filenames.
- [ ] Receive a discreet test notification. Change reminder offsets, deny access, delete and restore the document, and check pending reminders and time-zone changes.
- [ ] Review redaction in another PDF application using search, selection, metadata and rendered pixels. Verify compression at 300 KB, 5 MB and a deliberately impossible target. Test printing, AirDrop, saving, cancelled sharing and temporary-file cleanup.
- [ ] Rehearse [backup and independent recovery](Recovery.md). Restore an encrypted backup into a fresh signed installation, check integrity and compare each version with its original checksum. Confirm the standalone reader still works without the installed application. Keep at least two verified backups.
- [ ] With a development container only, join the other device. Perform simultaneous offline edits, conflicting moves, delete versus edit, restore and purge. Test poor connectivity, interrupted transfers and a full quota without modifying an account or paid plan. Verify both libraries converge, any conflicting versions survive, and only ciphertext appears in the private database.
- [ ] Test a realistically sized fictional library, low space, repeated locks and long processing sessions. Obtain an independent security review of the vault, sync, file parsers and redaction before using high-risk identity or financial records.

**Readiness** — Suitable for local evaluation with fictional data. The physical and provisioning checks above remain open. Keep independent originals. Automated tests alone cannot certify safe custody of private records.
