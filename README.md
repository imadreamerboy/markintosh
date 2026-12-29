# Markintosh

Drop a PDF, scan or folder onto Markintosh to turn it into editable Markdown. The app runs on your Mac and uses Apple Vision to read scans. It works offline, with no Python installation, API key or separate model download.

[Download the 0.3.0 beta](https://github.com/imadreamerboy/markintosh/releases/download/v0.3.0/Markintosh-0.3.0-macOS-arm64.zip) · [See the examples](https://imadreamerboy.github.io/markintosh/#examples) · [Release notes and checksum](https://github.com/imadreamerboy/markintosh/releases/tag/v0.3.0)

**Apple silicon · macOS 26 or later.** The beta uses an ad hoc signature and hasn’t been notarised by Apple. macOS may block it. Only open a download you trust. See [Apple’s guidance](https://support.apple.com/en-us/102445) or [build from source](#build-from-source).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/print-dark.webp">
  <img src="docs/assets/print.webp" width="980" alt="Markintosh showing a scanned harbour log and the resulting Markdown table side by side">
</picture>

## Try it

1. Unzip the download, drag **Markintosh.app** into Applications and open it.
2. Drop in the [sample scan](docs/samples/Harbour%20log.pdf), open a file with ⌘O or paste a screenshot with ⌘V. The first scan can take longer while macOS prepares Vision.
3. Choose **Original** (⇧⌘O) to compare the result with your PDF or image. Edit the Markdown directly. **Preview** (⇧⌘P) shows how it will look.
4. Save with ⌘S or copy the whole document with ⇧⌘C. Press ⌘? for the shortcut guide.

### Long PDFs and scans

**Open PDF Pages** (⌥⌘P) accepts a single page or a range such as `12–20`. Count from the first page in the file. The editor shows an excerpt while the other pages finish. Jump to a page with ⌘G.

- **Automatic** keeps selectable text and reads scans and large image inserts with Vision.
- **Text only** skips recognition, including text inside figures.
- **OCR every page** reads what’s visible. Try it on a short range when the existing text layer is wrong.

Use **Check Page** to visit flagged pages. **Read Page Again** lets you compare a second reading, edit it and choose **Use for Page**. Edits across page breaks can remove the link to the original page. You can still copy the new text by hand.

Check names, numbers, signs and units against the original, even if a page has no warnings. An early version of the harbour log lost a row label and gained stray digits during OCR. The example above uses clearer type and a full grid. OCR results can vary with the scan and macOS version.

### Folders and batches

Drop a folder or use ⌥⌘O. Edit finished documents while the queue runs. Search hides non-matching files but keeps them checked. Use **Select Only Matches** to narrow the export.

**Save Files** (⇧⌘S) writes one file per checked result to a folder you choose. **Save Beside Originals** writes to the source folders. Both keep existing files by adding a suffix when names collide. **Save Combined** and **Copy Combined** join multiple results under filename headings.

## Supported files

| Input | What to expect |
| --- | --- |
| PDF | Selectable text, headings, tables and scans. Complex layouts, equations, forms, annotations and small images can lose information. Unlock encrypted PDFs first. |
| PNG, JPEG, HEIC, HEIF, BMP, GIF, TIFF, WebP | Local OCR. TIFFs include all pages. Other multi-frame images use the first frame. |
| DOCX, DOCM, PPTX, PPTM, PPSX, PPSM | Body text, common heading and list styles, tables, links and slide notes. Pictures, charts, headers and footnotes can be omitted. Macros never run. |
| XLSX, XLSM | Visible worksheets, common numeric formats and dates. Formulas use saved results where available. Markintosh doesn’t recalculate them. |
| ODT, ODS, ODP, EPUB | Basic text and tables. Books follow the spine order. |
| HTML, CSV, TSV, RTF, IPYNB | HTML headings, links and tables, quoted fields, plain RTF text and notebook source with saved text outputs. Scripts and cells never run. |
| TXT, TEXT, MD, MARKDOWN, JSON, JSONL, XML | UTF-8 or UTF-16 with a byte order mark. Markdown spacing is preserved. |

Use trusted documents. Parsing runs in the app process. Folder imports skip hidden files, symbolic links, app bundles and common dependency folders. A batch accepts up to 1,000 inputs and 128 MiB of converted text. Each PDF, image or packaged document can be up to 512 MiB. Other inputs and individual Markdown results are limited to 16 MiB. Select up to 2,000 PDF pages at once.

## Build from source

Use Xcode 26.2 or a compatible Swift 6.2 toolchain with the macOS 26 SDK. Swift Package Manager downloads the pinned [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) dependency on the first build.

```sh
git clone https://github.com/imadreamerboy/markintosh.git
cd markintosh
swift test --disable-automatic-resolution
./build.sh
```

The script prints paths to the locally signed app, the ZIP and its SHA-256 checksum. It builds for the current Mac’s architecture. To choose a destination, pass an empty directory to `./build.sh`. Run `./scripts/check-app.sh /path/to/Markintosh.app` to check the packaged app against the examples.

### Command line

The app’s executable writes Markdown to standard output and warnings to standard error.

```sh
app="/Applications/Markintosh.app/Contents/MacOS/Markintosh"
"$app" --print-markdown "Survey notes.docx" > notes.md
"$app" --print-markdown --pages 12-20 "Report.pdf" > section.md
"$app" --print-markdown --ocr-all --pages 7 "Scan.pdf" > page.md
```

Use `--text-only` or `--ocr-all` before `--pages` to set the PDF reading mode. Omit both for automatic recognition.

## About

Markintosh grew out of [MarkItDown GUI](https://github.com/imadreamerboy/markitdown-gui). It has its own Swift converter, so the two apps can produce different Markdown. The original project also supports Windows and Linux.

[MIT licence](LICENSE)
