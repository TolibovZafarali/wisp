# Backup and recovery

Use fictional documents until you have tested the signed applications, recovery and transfers on both devices. A valid recovery key unlocks a corresponding encrypted copy. It cannot reconstruct a missing file.

## Save your recovery key and set a PIN

1. For a new vault, choose **Next** on the welcome screen. Select **Use biometrics when available** and **Organize with the on-device model**, then choose **Next**.
2. Record the key offline or use **Copy recovery key** to paste it into a trusted password manager on this device within two minutes. Switching apps keeps the same key while setup is running. Check all eight blocks against your saved copy, then choose **I’ve saved my key**. Keep the key separate from your backup. Avoid screen captures, email, shared notes and shell history.
3. Enter a four-digit Wisp PIN, choose **Next** and enter the PIN again. Choose **Create vault** and authenticate with your device. Only the PIN needs to be entered twice.

## Create and verify a backup

1. Under **Settings → Backup & recovery**, choose **Create encrypted backup** and select a private destination outside the app container. Allow space for a second copy of the full library. Keep at least two dated copies on independent media, one disconnected from the computer.
2. Enter the key in the same settings page. **Check vault key** tests that the key unwraps this vault. **Check a backup file** checks the selected archive independently, including the encrypted catalog, all referenced versions and the archive authentication tag. Enter the key again between checks. Verify the copy on the destination medium.
3. Repeat after important changes and before deleting an app, changing signing identities, reinstalling, replacing a device or enabling sync. A new backup leaves the previous copies intact. No automatic backup schedule is enabled.

An encrypted `.wisp` file contains a snapshot of the committed library including folders, settings, metadata, extracted text, thumbnails, versions and Recently Deleted. It excludes unfinished imports, pending share-extension files, temporary exports, device credentials and local sync checkpoints. Import pending files first. Older backups still include items purged later. Protect or retire those copies deliberately.

## Unlock, replace a device or reinstall

Unlock requires the Wisp PIN and device authentication. Older installations without a PIN still open with device authentication. The PIN stays on this device and is excluded from backups and sync.

- **Forgotten PIN or lost device key with an intact vault.** On the lock screen choose **Use recovery key**, enter the saved key and choose **Recover**. Create and confirm a new PIN, choose **Reset PIN** and authenticate with your device. Wisp verifies the encrypted catalog before binding the key to this installation again. If the catalog is damaged, retain the original and use a separate verified backup.
- **Fresh installation with a backup.** Choose **Restore encrypted backup** on the welcome screen, select the file and enter its recovery key. Create and confirm a PIN for this device and authenticate. Wisp verifies every encrypted object and the archive before publishing the restored vault. A failed attempt leaves the existing backup untouched. Run **Settings → Storage & iCloud → Check vault integrity** and inspect original files and previous versions.
- **Second device using optional sync.** Once the first device has synced successfully, choose **Join existing iCloud vault** on a fresh installation signed into the same account. Enter the original recovery key, create and confirm a PIN for this device and authenticate. Create a backup before editing the shared library.
- **Destination already has a vault.** Restore and join refuse to overwrite an existing vault. Keep each installation intact, make and verify an independent backup of each one, and test restoration in a fresh installation or a separate Mac user account. To transfer selected versions into another library, export them and explicitly import them there.
- **Key lost but Wisp still opens.** Keep that device. Export all required versions using the steps below, check the extracted files, and create a new vault with a new verified recovery key elsewhere. Wisp cannot display the original key again. Losing both access to the device key and the recovery key makes the ciphertext unreadable.

A backup restore preserves deletion dates. Wisp pauses automatic removal on that installation for seven calendar days after the restore, even across relaunches. Inspect **Recently Deleted** immediately and restore anything needed. After the pause, the usual 30-day check applies on unlock. Permanent deletion is still possible during the pause. The pause does not override incoming sync deletions.

Deletion and correction can propagate through sync. Restoring an old copy and then turning sync back on can reconcile older revisions against newer deletion records. Inspect the restored library offline and export any needed versions first. Sync is separate from backup.

## Retrieve files without Wisp

**While the app opens**, use **Settings → General & export → Export unencrypted ZIP**. Choose whether to include previous versions and Recently Deleted. The resulting standard ZIP contains the selected original-format files with safe, disambiguated entry names. Unzip it with Finder or Files. The ZIP has no vault encryption, and original file formats may retain their own passwords. Use an encrypted, private destination and limit who has access. Wisp cannot retract exported copies.

**If the installation expires**, keep a verified backup, its recovery key and a trusted copy of the source files for that version. A standalone reader can extract backup format 1 with library schema 1 or 2 on a Mac with the Swift compiler and Apple SDKs. The reader requires no developer signing account, installed Wisp app or iCloud access. It does not require or use a device keychain item. The backup plus recovery key authorize this offline operation.

In Terminal, change into the project directory containing `Wisp.xcodeproj`. Build the reader locally with the following command.

```sh
work="$(mktemp -d)"
xcrun swiftc -parse-as-library -swift-version 6 -D WISP_RECOVERY_TOOL \
  Wisp/Security/VaultIO.swift Wisp/Security/VaultCrypto.swift \
  Wisp/Security/VaultBackup.swift Wisp/Security/StreamingArchive.swift \
  Wisp/Security/RecoveryReader.swift -o "$work/wisp-recover"
```

Supply the path to a backup and a new ZIP filename on a private encrypted volume. Substitute your actual paths.

```sh
"$work/wisp-recover" "/Volumes/Private/Example.wisp" "/Volumes/Private/Recovered.zip"
```

Enter the key at the hidden Terminal prompt. Do not put the key in the command line. Allow local free space for an encrypted staging copy and sufficient destination space for the unencrypted ZIP. The reader rejects incorrect keys, corrupted archives and existing output paths. It authenticates the backup, then streams every saved document version including Recently Deleted into the new archive. Entries are numbered by document and version, with the earliest version first. Deleted entries have a separate prefix. Unknown extensions use `.bin`. The reader excludes internal inbox keys and catalog metadata. It does not rebuild the app's folder hierarchy. Inspect the extracted files before retiring any other copy.

## Practice recovery

Use a synthetic PDF with a unique sentence and an image. Import them, edit a copy, favorite a document and move another to Recently Deleted. Create and verify an encrypted backup. Confirm that a wrong key fails and restore the original backup into a clean installation. Compare the originals byte-for-byte, check that all versions and deletion states survived, and use the independent ZIP reader. Store the working backup and reader separately from the key. Repeat this drill after substantial OS, signing or file-format changes.
