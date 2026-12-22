#!/usr/bin/env python3
"""Writes bench/osworld/candidates.json: the OSWorld office tasks a harder suite can be picked from.

The verified tasks are listed by OSWorld id with a short local id and a title written for this bench.
Run after bench/osworld/setup (missing files are downloaded into the same home)."""
import hashlib, json, os, pathlib, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent
HOME = pathlib.Path(os.environ.get("WRANGLE_OSWORLD_HOME", pathlib.Path.home() / ".wrangle/osworld"))
OSW = HOME / "OSWorld/evaluation_examples/examples"
APP = {"libreoffice_calc": "Calc", "libreoffice_writer": "Writer", "libreoffice_impress": "Impress"}

MAPPING = {
# calc
"42e0a640-4f19-4b28-973d-729602b5a4a7": ("calc-total-revenue", "Totals of revenue and expenses on a new sheet"),
"51719eea-10bc-4246-a428-ac7c433dd4b3": ("calc-revenue-pivot", "Revenue column and a pivot table"),
"1954cced-e748-45c4-9c26-9855b97fbc5e": ("calc-invoice-pivot", "Count invoices in a pivot table"),
"3aaa4e37-dc91-482e-99af-132a612d40f3": ("calc-export-csv", "Export the sheet as CSV"),
"12382c62-0cd1-4bf2-bdc8-1d20bf9b2371": ("calc-sales-cogs-chart", "Clustered column chart of sales and COGS"),
"f9584479-3d0d-4c79-affa-9ad7afdd8850": ("calc-fill-totals", "Fill in the missing totals"),
"535364ea-05bd-46ea-9937-9f55c68507e8": ("calc-two-pivots", "Two revenue pivot tables"),
"7e429b8d-a3f0-4ed0-9b58-08957d00b127": ("calc-vlookup-officers", "Look up branch officers"),
"04d9aeaf-7bed-4024-bedb-e10e6f00eb7f": ("calc-asset-changes", "Percentage changes in assets"),
"6054afcb-5bab-4702-90a0-b259b5d3217c": ("calc-hide-na", "Hide N/A cells"),
"abed40dc-063f-4598-8ba5-9fe749c0615d": ("calc-unique-names", "List unique names"),
"37608790-6147-45d0-9f20-1137bb35703d": ("calc-split-names", "Split names and ranks"),
"26a8440e-c166-4c50-aef4-bfb77314b46b": ("calc-monthly-totals", "Monthly sales totals on a new sheet"),
"d681960f-7bc3-4286-9913-a8812ba3261a": ("calc-student-grades", "Assign student grades from the scale"),
"035f41ba-6653-43ab-aa63-c86d449d62e5": ("calc-gross-profit", "Gross profit and year labels"),
"7efeb4b1-3d19-4762-b163-63328d66303b": ("calc-seq-numbers", "Number the sequence column"),
"1de60575-bb6e-4c3d-9e6a-2fa699f9f197": ("calc-promo-pivot", "Revenue by promotion type"),
"ecb0df7a-4e8d-4a03-b162-053391d3afaf": ("calc-pass-fail-validation", "Add Pass/Fail/Held dropdowns"),
"8b1ce5f2-59d2-4dcc-b0b0-666a714b9a14": ("calc-weekend-red", "Highlight weekends in red"),
"0326d92d-d218-48a8-9ca1-981cd6d064c7": ("calc-sales-growth-charts", "Sales totals and growth charts"),
"0a2e43bf-b26c-4631-a966-af9dfa12c9e5": ("calc-monthly-line", "Monthly totals with a line chart"),
"4188d3a4-077d-46b7-9c86-23e1a036f6c1": ("calc-freeze-header", "Freeze the header row and column"),
"347ef137-7eeb-4c80-a3bb-0951f26a8aff": ("calc-cost-bar-charts", "Bar charts of yearly costs"),
"eb03d19a-b88d-4de4-8a64-ca0ac66f426b": ("calc-transpose-table", "Transpose a table in place"),
"0cecd4f3-74de-457b-ba94-29ad6b5dafb6": ("calc-sheet-copies", "Rename and copy sheets"),
"1d17d234-e39d-4ed7-b46f-4417922a4e7c": ("calc-investment-merge", "Merged investment headings"),
"01b269ae-2111-4a07-81fd-3fcd711993b0": ("calc-fill-down", "Fill blank cells from above"),
"a9f325aa-8c05-4e4f-8341-9e4358565f4f": ("calc-clean-titles", "Clean up movie titles"),
"7a4e4bc8-922c-4c84-865c-25ba34136be1": ("calc-reorder-columns", "Reorder the columns"),
"4de54231-e4b5-49e3-b2ba-61a0bec721c0": ("calc-combined-column", "Compute acceleration and a combined column"),
"4172ea6e-6b77-4edb-a9cc-c0014bd1603b": ("calc-maturity-date", "Calculate loan maturity dates"),
"1334ca3e-f9e3-4db8-9ca7-b4c653be7d17": ("calc-zoom-out", "Zoom out the oversized cells"),
"3a7c8185-25c1-4941-bd7b-96e823c9f21f": ("calc-sort-line-chart", "Sort and chart the sales data"),
"21ab7b40-77c2-4ae6-8321-e00d3a086c73": ("calc-period-rate", "Period rate and highlight the maximum"),
# writer
"0b17a146-2934-46c7-8727-73ff6b6483e8": ("writer-h2o-subscript", "Subscript the 2 in H2O"),
"4bcb1253-a636-4df4-8cb0-a35c04dfef31": ("writer-export-pdf", "Export the document as PDF"),
"6a33f9b9-0a56-4844-9c3f-96ec3ffb3ba2": ("writer-clear-highlight", "Remove all highlighting"),
"8472fece-c7dd-4241-8d65-9b3cd1a0b568": ("writer-vowel-colors", "Color vowel and consonant words"),
"88fe4b2d-3040-4c70-9a70-546a47764b48": ("writer-sentence-spacing", "Separate sentences with blank lines"),
"936321ce-5236-426a-9a20-e0e3c5dc536f": ("writer-csv-to-table", "Convert comma-separated text to a table"),
"adf5e2c3-64c7-4644-b7b6-d2f0167927e7": ("writer-add-reference", "Add a reference and cross-reference"),
"b21acd93-60fd-4127-8a43-2f5178f4a830": ("writer-essay-spacing", "Set spacing for essay sections"),
"d53ff5ee-3b1a-431e-b2be-30ed2673079b": ("writer-lowercase", "Convert uppercase text to lowercase"),
"e246f6d8-78d7-44ac-b668-fcf47946cb50": ("writer-italic-size", "Enlarge italic text to 14 pt"),
"e528b65e-1107-4b8c-8988-490e4fece599": ("writer-title-case", "Capitalize each word"),
# impress
"af23762e-2bfd-4a1d-aada-20fa8de9ce07": ("impress-summary-slide", "Make a summary slide"),
"9ec204e4-f0a3-42f8-8458-b772a6797cab": ("impress-duplicate-slides", "Duplicate the last two slides in alternation"),
"358aa0a7-6677-453f-ae35-e440f004c31e": ("impress-font-all", "Set the font on every text box"),
"73c99fb9-f828-43ce-b87a-01dc07faa224": ("impress-page-one", "Add Page 1 to slide 2"),
"986fc832-6af2-417c-8845-9272b3a1528b": ("impress-underline-dark-red", "Underline body and recolor text"),
"a434992a-89df-4577-925c-0c58b747f0f4": ("impress-orange-red", "Resize and recolor the slide"),
"7dbc52a6-11e0-4c9a-a2cb-1e36cfda80d8": ("impress-note-title", "Add a title note and bold the title"),
"841b50aa-df53-47bd-a73a-22d3a9f73160": ("impress-app-note-purple", "Add an APP note and purple background"),
"8979838c-54a5-4454-a2b8-3d135a1a5c8f": ("impress-purple-title-note", "Purple background with title note"),
"b8adbc24-cef2-4b15-99d5-ecbe7ff445eb": ("impress-online-shopping", "Rename slide 2 title in matching style"),
"9cf05d24-6bd9-4dae-8967-f67d88f5d38a": ("impress-green-background", "Give slide 1 a green background"),
"08aced46-45a2-48d7-993b-ed3fb5b32302": ("impress-right-align-note", "Right-align the slide 2 title"),
"39be0d19-634d-4475-8768-09c130f5425d": ("impress-features-table", "Insert a table on the Features slide"),
"f23acfd2-c485-4b7c-a1e7-d4303ddfe864": ("impress-add-bullet", "Add a bullet to the content"),
"70bca0cc-c117-427e-b0be-4df7299ebeb6": ("impress-match-title-color", "Match slide 2 background to its title"),
"af2d657a-e6b3-4c6a-9f67-9e3ed015974c": ("impress-happy-family", "Add a title in a specific font"),
"57667013-ea97-417c-9dce-2713091e6e2a": ("impress-yellow-text", "Make slide 5 text yellow"),
"0a211154-fda0-48d0-9274-eaac4ce5486d": ("impress-people-slides", "Recolor people slides and rename slide 2"),
"a53f80cd-4a90-4490-8310-097b011433f6": ("impress-bold-clean-slide", "Bold titles and clean personal info"),
"7ae48c60-f143-4119-b659-15b8f485eb9a": ("impress-picture-heights", "Set picture heights per slide"),
"5cfb9197-e72b-454b-900e-c06b0c802b40": ("impress-table-header", "Replace the slide 4 table header"),
"05dd4c1d-c489-4c85-8389-a7836c4f0567": ("impress-text-alignment", "Align text boxes on three slides"),
"4ed5abd0-8b5d-47bd-839f-cacfa15ca37a": ("impress-title-black-underline", "Make titles black and underlined"),
"e4ef0baf-4b52-4590-a47e-d4d464cca2d7": ("impress-height-and-text-size", "Resize picture and slide 6 text"),
"3161d64e-3120-47b4-aaad-6a764a92493b": ("impress-two-font-sizes", "Set two font sizes on slide 14"),
}


def main():
    revision = json.load(open(ROOT / "quick.json"))["osworld_revision"]
    tasks = []
    for osworld_id, (short, title) in MAPPING.items():
        domain = next(d for d in APP if (OSW / d / f"{osworld_id}.json").exists())
        task = json.load(open(OSW / domain / f"{osworld_id}.json"))
        urls = []
        for config in task["config"]:
            if config["type"] == "download":
                urls += [f["url"] for f in config["parameters"]["files"]]
        expected = task["evaluator"].get("expected")
        for spec in (expected if isinstance(expected, list) else [expected]):
            if spec and spec.get("type") == "cloud_file":
                urls.append(spec["path"])
        files = {}
        for url in dict.fromkeys(urls):
            path = HOME / "files" / url.split("/resolve/main/")[-1]
            if not path.exists():
                path.parent.mkdir(parents=True, exist_ok=True)
                urllib.request.urlretrieve(url, str(path) + ".part")
                path.with_suffix(path.suffix + ".part").rename(path)
            files[url] = hashlib.sha256(path.read_bytes()).hexdigest()
        tasks.append({"id": short, "title": title, "app": APP[domain],
                      "osworld": f"{domain}/{osworld_id}", "files": files})
    out = {"osworld_revision": revision, "limit": 300, "tasks": tasks}
    (ROOT / "candidates.json").write_text(json.dumps(out, indent=2) + "\n")

if __name__ == "__main__":
    main()
