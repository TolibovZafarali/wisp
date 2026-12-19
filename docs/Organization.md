# Reading and organizing documents

Wisp keeps original files separate from recognized text, metadata and derivative PDFs. The unlocked library supplies records directly to search. There is no additional plaintext index, external inference service or Spotlight index.

## Add filing instructions

Ordinary imports go straight to automatic filing. To review files first, turn on **Import instructions** in the [iPhone library menu](../Screenshots/Import/iPhone-Library-menu.png) or **Review imports** in the Mac sidebar. Wisp remembers this choice on that device. Turn it off to skip review on future imports.

1. Choose **Import files** or **Choose photos**, open a file in Wisp, or drop files into the Mac library.
2. In [Review import](../Screenshots/Import/iPhone-Import-review.png), enter a short request. Use Return on iPhone or Option–Return on Mac for another line. Each field accepts up to 1,200 characters and 8 KiB of UTF-8 text.
3. For a batch, use **All documents** for shared instructions. Expand a file under **Individual documents** to [give it a different request](../Screenshots/Import/Mac-Individual-instructions.png). A nonempty entry replaces the entire batch request for that file. Leave the individual field blank to inherit the batch instructions. Leave both blank for automatic filing.
4. Choose **Import document** or the button showing the batch count. Check **Needs Review** for uncertain results. Open a document and choose **Edit details** to correct its title, owner, folder, tags or dates. Use **Favorite** or **Remove favorite** in the document menu to change its favorite status.

[Scans](Scanning.md#filing-a-scan) always offer the optional field. Where the share extension is enabled, unlock Wisp once before sharing. Choose Wisp in the system share sheet, add any instructions, choose **Save to Wisp** and unlock the app to finish importing. The extension encrypts the files and instructions together while they wait.

### Examples

| Request | Expected result |
| --- | --- |
| “Name this December Pay Stub. Add this to Favorites.” | Set the title and mark this document as a favorite. |
| “This is my father’s green card.” | Use Father as the owner and file it under Immigration. Use the exact saved family name when you want a specific person. |
| “Save this under Immigration, inside a USCIS folder.” | Reuse or create the USCIS subfolder within Immigration. |
| “Save this under my Hyundai Santa Fe insurance.” | File it under Vehicles → Hyundai Santa Fe → Insurance. |
| “This belongs to my 2026 tax documents. Tag this with business and travel.” | File under Taxes → 2026 and add both tags. |
| “Remind me 30 days before this expires.” | Set this document’s reminder interval. Check the expiration date and enable **Settings → Reminders** and system notification permission to receive alerts. |

### How instructions are handled

Your explicit choices take priority over automatic classification and remembered filing rules. Wisp uses the document for other details, such as a printed expiration date. It treats text inside files as untrusted data. Only text entered in the instructions field can request filing actions.

Wisp recognizes common requests locally. When needed, it sends only your instruction phrase to a separate on-device Foundation Models session without tools. Entering instructions enables this processing for the import without changing the general model setting. Wisp validates the result before applying it. Instructions cannot delete or share documents, change security settings, run code or overwrite other records. Ambiguous or conflicting requests can require manual review.

If Apple Intelligence is unavailable, Wisp can apply recognized rules immediately and keep the pending request encrypted in the vault. It retries while the vault is open. **Filing instructions pending** marks a request still waiting. **Save details** replaces a pending request with your manual choices. After processing or manual confirmation, Wisp removes the instruction text from the current document record. An encrypted backup taken while a request was pending can still contain it. Editing the pages of the same PDF preserves a pending request. Replacing the source file clears the request so it cannot apply to a different file. Setting a favorite alone leaves Wisp free to refresh the printed owner and expiration date.

## Extraction

- For PDFs, Wisp reads [digital text](https://developer.apple.com/documentation/pdfkit/pdfpage/string) first. It runs [Vision text recognition](https://developer.apple.com/documentation/vision/recognizetextrequest) on pages without text and can rerun recognition across a document. A page with a small digital header and a scanned body may need that second pass. Passwords are never saved. Copy restrictions are respected.
- JPEG, PNG, HEIC, HEIF, TIFF, BMP and WebP images use the system image decoder. Vision uses its accurate recognition mode, automatic language detection and the device’s supported language list. The tested Mac advertised English and Russian. It did not advertise Uzbek. Existing Unicode text can still be indexed. Language identification is an estimate.
- Text and CSV support UTF-8 and marked UTF-16. RTF requires a valid header and uses the [native rich-text decoder](https://developer.apple.com/documentation/foundation/nsattributedstring/documenttype/rtf).
- DOCX extraction reads body text and explicit page breaks. XLSX extraction reads worksheet values and shared strings. Legacy DOC and XLS support is limited to common Word 97–2003 text pieces and Excel BIFF8 cells. Layout, embedded documents, complex spreadsheets and protected Office files may require exporting to PDF first. Wisp never runs macros or formulas.
- A searchable PDF is a new copy with selectable text positioned using Vision’s line bounds. Check text and alignment before relying on it. Searchable copies do not preserve every interactive PDF feature.

Page checkpoints let an interrupted job resume against the same file version. Longer documents commit progress in groups of eight pages. A force-quit can repeat unfinished work. Processing limits include 10,000 pages, 16 MiB of extracted text and 32 MiB of selected Office XML. A failed or unsupported extraction leaves the original available for review.

## Classification and search

Optional [Foundation Models](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) sessions explicitly select the on-device system model and have no tools. Wisp submits up to 2,600 characters as untrusted data. It checks structured output against printed evidence. Known document types map to predefined destinations. Only recognized labels, verified organization or vehicle names, and dates contribute to automatic titles. Later pages can contain details outside the classification excerpt. Ambiguous owners, conflicting evidence, suspicious instructions and uncertain dates require review. Reminder scheduling excludes uncertain expirations.

When the model is unavailable, local rules still run and pending jobs can retry. A refusal or unsupported language falls back to local rules. Confirmed choices take precedence. A filing preference matches the document type, owner and organization.

Search ranks actual records using metadata and text. It handles partial matches and common spelling errors in names, metadata and headings. The optional model can prioritize original query terms. Family searches rely on saved owner names or relationship labels, so use distinct labels for relatives. Wisp does not infer family relationships. Similarity uses a bounded sample of adjacent word pairs and metadata. Similar documents require human review.

## Verification

A macOS run with a fictional pay stub returned structured fields from the on-device model. The validated document type, owner and employer matched the fixture. A synthetic search also returned subject terms. A separate live on-device test interpreted “Please give it the title Orchard Ledger” and verified the title. Mac and iPhone simulator tests checked multiline batch instructions, an individual override and the resulting titles and favorites.

Automated tests covered English image recognition, selectable PDF text, locked PDFs, resumed extraction, interruption, RTF, compressed DOCX/XLSX, filing examples, overlapping family names, uncertain dates, unsafe identifiers and offline search. A test supplied the model-not-ready status to verify deferral without changing device settings. Separate checks recognized a printed Russian word, found it in a searchable copy, and read an Apple-generated DOC and DOCX and a synthetic BIFF8 workbook. These checks do not establish accuracy for handwritten records, other legacy Office variants or a physical iPhone. Verify important fields before using them.

## Offline search timing

An isolated, optimized Swift 6 build ran on an Apple M3 Pro with macOS 26.7.3. The fixture contained 2,400 fictional records, 4,800 pages and 10,120,008 UTF-8 text bytes. It used eight document types, five owners and repeated English body text. Every tenth record had Cyrillic headings. Twelve records contained “reimbursement” only at the end of page two.

Each cell gives median elapsed milliseconds across five searches after one warm-up. The comparison used the same fixture and ordering on both builds.

| Query | Matches | Before | After |
| --- | ---: | ---: | ---: |
| `ins` | 300 | 298 | 43 |
| `insurance policy` | 300 | 480 | 83 |
| `reimbursement` | 12 | 521 | 90 |
| `платеж` | 240 | 716 | 63 |
| `qzxvzero` | 0 | 633 | 71 |
| `Find my father's passport` | 60 | 112 | 17 |

Search uses up to four concurrent tasks on larger collections. All work is scoped to the query. No document text or index is cached between searches. The six result lists retained their ordering. A separate comparison found identical ordered results and suggestions for 55 queries on 1,068 records. Automated tests also cover all eight requested natural-language examples and eight filing paths.

These are search engine timings over records already in memory. They exclude decryption, building the record list, the interface’s 130 ms typing delay, rendering, optional model inference and suggestions. The no-match suggestion pass took an additional 23 ms. Larger pages, other languages, debug builds, device load and iPhone hardware can produce different results. Search work still scales with the amount of text examined.
