# Scanning, editing and sharing documents

## Capture and preservation

On iPhone, open **Scan**, choose a mode and start the camera. Camera access is requested only when starting capture. Wisp uses [VisionKit’s document camera](https://developer.apple.com/documentation/visionkit/vndocumentcameraviewcontroller). Apple controls document detection, edge adjustment, perspective correction, automatic and manual capture, and the flash controls available on the device. [Apple’s guide to the system scanner](https://support.apple.com/en-us/108963) describes the controls. The device must support document scanning. Files remain available when the camera cannot be used.

On Mac, choose **Scan with iPhone** in the scanner. [Continuity Camera](https://developer.apple.com/documentation/appkit/supporting-continuity-camera-in-your-mac-app) supplies a system menu when a compatible device is nearby. Wisp accepts the PDF or image returned by the service. Finder is available from the same menu.

- **Document** captures one or more pages. Review the edges and small print before saving.
- **ID card** accepts a front and an optional back. With both sides present, choose a shared page or separate pages. The combined layout is for reading. It does not establish the physical size of the card.
- **Receipt** follows the length of the receipt using an 80 mm roll width, scaled down for exceptionally long pages.
- **Multipage** adds a strip of previews. Select a page to rotate, crop, move, replace, retake or remove it. Tone controls can apply to one page or the whole sequence.

Wisp analyzes low resolution, contrast, edge sharpness and isolated patches of saturated white. These checks are suggestions. They can miss glare or blur and flag a clean page with little text. Inspect the preview and retake questionable pages. Brightness, contrast, shadow reduction, grayscale and black-and-white processing use [Core Image](https://developer.apple.com/documentation/coreimage/cifilter-swift.class) locally. No letters or missing areas are reconstructed.

When you save, Wisp creates a PDF of the accepted pages before Wisp’s enhancements. If edits or a layout change produce a different PDF, the vault keeps both as versions. The first version retains the full page images returned by the scanner. VisionKit can already have corrected or filtered a page. It does not expose the untouched sensor capture. Use **Restore previous page** to bring back the last removed or replaced page while editing. Discarded pages, unsaved edits and cancelled sessions are excluded from saved versions. Save before leaving the app. A lock or termination can discard a scan in progress.

**Add from Files** within Scan treats selected files as page sources. To keep the exact original file bytes, including a JPEG, TIFF, protected PDF or signed form, use **Import files** from the library. To retrieve the first version, choose **Export original** in the document menu.

## Filing a scan

The optional instructions field appears in every scan mode, even when import review is off. Enter a request before capture or in the [scan editor](../Screenshots/Import/iPhone-Scan-editor.png) before saving. Leave it empty for automatic filing. The field expands as you type. Use Return on iPhone or Option–Return on Mac for another line.

One request applies to the entire saved document. For a [two-sided card](../Screenshots/Import/iPhone-Card-instructions.png), enter “This belongs to my younger brother” once. The same request applies whether you combine the sides or keep them on separate pages. For a multipage receipt, try “This is a receipt for business expenses. Add this to Favorites.”

Save the scan before locking Wisp. Locking can discard unsaved pages and draft instructions. Once saved, the vault protects the document and any pending request. Open **Edit details** to correct the result. Saving those changes clears any pending instructions.

For separate documents with different filing requests, save each scan individually or use [batch import](Organization.md#add-filing-instructions) from the library. Where available, **Save to Wisp** in the share extension also supports a common request and individual overrides.

## Reader and page edits

[PDFKit](https://developer.apple.com/documentation/pdfkit/pdfview) provides native scrolling, selection, zoom and page thumbnails. Search first uses selectable text on each page and then checks that page’s available recognized text. For an image-only match, Wisp navigates to the matching page. Use **Recognized text** in the document menu to read or copy the transcription.

Use the reader’s **Page and export tools** menu to edit or append pages, export, redact or print. Rearranging, deleting and rotating pages are staged until **Save**. The previous file remains in version history. Saving edits to an image or a text preview creates a PDF version. Use document selection in the library to merge several files. The older versions are still available.

PDFs may restrict copying, page assembly or printing. A password-protected PDF needs its password for preview. When permitted, derived PDF copies may omit the password. The original remains protected as supplied. Import a locked source directly so Wisp can ask for its password before processing it.

Wisp is a document reader and page editor. It does not save interactive form entries as a form editor. Editing or exporting selected pages can invalidate digital signatures, change document structure, or lose bookmarks, attachments, fields and links. For signed or complex forms, retain and export the exact original whenever authenticity or interactivity matters.

## Export and redaction

**Export or split** accepts a selection such as `1, 3-5`. A blank selection means all pages. Multiple JPEGs, PNGs or separate PDFs use a ZIP archive. **Review copy** shows the output and its actual size before saving or sharing. ZIP entries can be inspected individually. Review every page. A saved or shared copy leaves the vault and is controlled by the receiving system or app.

**Redact a copy** requires at least one mark. Drag across every sensitive area and leave a margin. Use Zoom and Pan to place the page, then Draw. Check repeated values, barcodes, signatures and any visible information elsewhere on the page. Review all covered areas on the finished copy. Nothing is shared by drawing a mark or generating a preview.

The renderer applies page rotation and the visible crop box, draws the page into a fresh opaque bitmap, then replaces the marked pixels with black. The same top-left fractional coordinates drive the preview and output. It builds image files or a fresh image-only PDF from these pixels. Every exported page follows this path when a redaction exists, including unmarked pages in the same selection. Original PDF content streams, text layers, comments, links, form objects, source metadata and attachments are excluded. The new encoder can generate its own technical metadata. An invalid mask or an excluded marked page rejects the operation.

Ordinary cropping, drawing on a PDF, exporting the original and making a searchable copy do not redact content. Wisp cannot prevent a person from inferring missing information from context. Automated tests check synthetic documents for visible marks outside the mask across four rotations, multiple preview resolutions and three PDF quality settings. They also check annotations, extracted text and author metadata. A separate security review and tests against representative fictional forms are still needed.

## Output quality and limits

| Option | Processing |
| --- | --- |
| Original quality | Keeps available vector content for an ordinary PDF. Redaction always uses freshly rendered pixels, up to 300 dpi. |
| High quality | Renders at up to 240 dpi using JPEG quality 0.92. |
| Balanced | Renders at up to 180 dpi using JPEG quality 0.80. |
| Small file size | Renders at up to 140 dpi using JPEG quality 0.66. |
| Custom maximum | Tries an eligible original first, then progressively smaller image encodings down to the Small setting. Reports a failure if the target cannot be met. |

Custom limits use decimal KB and MB. When splitting into separate PDFs, the maximum applies to each PDF. Compression can enlarge an already efficient digital PDF. Image-based copies lose selectable text and interactive fields. Visible annotation and form appearances can vary by PDF. Confirm the smallest print remains readable and compare form values with the original before sending.

Interactive source selection and generated PDFs have a 256 MiB limit. A multi-file page export accepts up to 180 MB of combined entries before ZIP assembly. Input images are limited to 64 million pixels per frame. Rendered PDF bitmaps are capped at 20 million pixels and 8,192 pixels per side. Rendering operates page by page, but the source, output and unsaved captures still require memory. Split unusually long jobs into smaller batches. For originals or multi-document selections above 64 MiB, Wisp offers direct streaming to a chosen folder. You can share that file through Files or Finder. Encrypted backup and full-library ZIP export also stream large originals.

## Repeatable checks with fictional pages

The interface tests open an isolated library. `ScanEditorTests` sets `-WispScanPages` with `-WispFixtures` in a Debug simulator build. This feeds two generated office-supply pages into the same editor as a new capture. The test corrects a sideways page, moves it, changes contrast, applies the change to both pages, saves to the test vault and opens the resulting PDF.

`ImportReviewTests` checks the saved scan title on Mac and the iPhone simulator. A separate simulator test switches to ID card mode and checks that combining two fictional pages preserves the requested title. These tests bypass the camera and system file picker. The generated pages are available only in Debug builds on Mac and the iOS simulator.

`HomeTests.testViewerPageToolsAndExportReview` opens a fictional PDF, draws a redaction and generates the finished copy for inspection. The test stops before sharing or saving outside Wisp.

## Physical-device verification

Use only fictional documents.

- On iPhone, check camera denial, permission recovery, automatic and manual capture, corner adjustment, flash, blur, glare and a long receipt. Inspect fronts and backs of a two-sided card and export the first version.
- Scan a fictional card with an explicit title and owner. Check both fields after saving, then import a second example with the instructions blank to verify automatic filing.
- Repeat with a rotated multipage scan. Change the order, retake a page, crop a margin, adjust shadows and compare both versions.
- On Mac, test Continuity Camera with a nearby compatible iPhone, cancel a capture and repeat with multiple pages.
- Verify keyboard dismissal, larger text sizes, the smallest supported screen, a narrow Mac preview pane and full-screen zoom.
- Export a test form with visible and hidden fields. Review it in another reader and check annotations, text extraction and document properties after redaction. Check custom targets of 300 KB, 5 MB and an impossible size.
- Validate printing and AirDrop with a fictional page only after explicitly choosing a destination. Neither path is exercised by automated tests.
