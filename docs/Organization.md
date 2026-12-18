# Reading and organizing documents

Wisp keeps original files separate from recognized text, metadata and derivative PDFs. The unlocked library supplies records directly to search. There is no additional plaintext index, external inference service or Spotlight index.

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

A macOS run with a fictional pay stub returned structured fields from the on-device model. The validated document type, owner and employer matched the fixture. A synthetic search also returned subject terms.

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
