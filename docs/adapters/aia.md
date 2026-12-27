# AIA (dataset `aia`)

`Relaton::Fetch::Adapters::Aia` populates `relaton/relaton-data-aia` from AIA's
NAS/NASM mailings.

An **`enumerable`** dataset over **PDF memoranda**: one row of a mailing is one
record.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"aia"` | `relaton-data-aia` |
| `mode` | `:enumerable` | one record per mailing row |
| `pubid_flavor` | `:Aia` | `Pubid::Aia::Identifier` |
| `item_class` | `Relaton::Aia::Item` | the model a record round-trips through |
| `source_url` | `https://www.aia-aerospace.org/standards/` | the page linking the mailings |
| `default_prefix` | `"AIA"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | deletes what a complete crawl did not see, behind the 10% guard |

## The source: NAS/NASM mailings

AIA publishes no catalogue search, no JSON endpoint and no Crossref source. What
it publishes is one **NAS/NASM mailing** a month at
`https://www.aia-aerospace.org/standards/` — a PDF memorandum addressed to the
National Aerospace Standards Committee. Fourteen public mailings at the
2026-12-27 count (`25-10` … `26-10`), holding 198 standards between them.

A mailing is a fixed-column table:

```
 NAS No.            Date          Rev   Status   Project/Custodian   3D   Title
 NAS1032       October 31, 2026     8      **      P755AIA-20207       Y    NUT, SELF-LOCKING, PLATE, …
 NAS9927       October 31, 2026     1      X       CARS1005            N    SAFETY MANAGEMENT SYSTEM …
```

and closes with its **status legend**: `**` New Revision, `+` New Standard,
`*` Inactive for New Design, `X` Cancelled, `R` Reaffirmed, `RA` Reactivated,
`S` Stabilized, `A` Amendment.

## How a mailing is read

* **`pdftotext -layout`** (poppler) renders the PDF's columns as fixed-width
  text; the adapter's `self.pdf_text` is the one place the binary is called
  (the tool the Adobe adapter reads tech-note covers with). A machine without
  it gets `Errors::UpstreamError` naming the mailing, never a silent empty run.
* **`MailingText`** splits the layout text into rows: a row matches a series
  token, a date, a revision, a status code, a project/custodian and the 3D flag
  (`ROW`), and the **title cell is centered on its row** — the layout render puts
  as many of its lines above the row as below it, and the row line carries the
  fragment in the middle. Each row therefore takes as many lines after it as it
  has before it, and its title is its fragments read in line order:

  ```
  SCREW, CAPTIVE, PAN HEAD, OFFSET                          <- above
  NA0132        October 31, 2025   3   **   P755AIA-17446  Y  CRUCIFORM RECESS, TITANIUM, 660 MPa
  SHEAR, METRIC                                             <- below
  ```

  The title column is found from the table's own header (everything after its
  `3D` column); the memorandum's head, page footers and legend sit left of it
  and are ignored.
* **Enumeration reads each mailing once**: `enumerate` downloads the PDF, splits
  it into rows, and yields one `Record` per row carrying the row in `raw`, so
  `fetch` maps it without a second download.
* **A designation range is one record** (`NAS1121-NAS1128 Rev 15`), as the
  mailing lists it.

## Output and quirks

* The designation is the row's designation and revision joined
  (`NAS1032 Rev 8`), in the canonical form `Pubid::Aia` renders.
* `docididentifier` carries the designation (type `AIA`) and the project/custodian
  beside it as `AIA-PROJECT`.
* `status/stage` is the row's status code through the memorandum's own legend;
  a compound code (`R,S`) takes its first (`reaffirmed`).
* `date` is the memorandum's own date, typed **`circulated`**: it is a
  circulation to the committee, not a publication date.
* `ext/doctype` is `standard` for a part standard (a `NAS`/`NASM` row),
  `military-standard` for an `MS` row, `report` for an `AIA R-…` report.
* No abstract is copied; titles are the mailing's own, upper case as printed.
