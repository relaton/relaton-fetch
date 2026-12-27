# ASD-STAN (dataset `asd-stan`)

`Relaton::Fetch::Adapters::AsdStan` populates `relaton/relaton-data-asd-stan`
from the four listing pages ASD-STAN publishes on `www.asd-europe.org`.

An **`enumerable`** dataset over **four HTML listing pages and the seven
specification sites they link** — eleven requests for the whole catalogue.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"asd-stan"` | `relaton-data-asd-stan` |
| `mode` | `:enumerable` | one record per document a page names |
| `pubid_flavor` | `:AsdStan` | `Pubid::AsdStan::Identifier` |
| `item_class` | `Relaton::AsdStan::Item` | the model a record round-trips through |
| `source_url` | `https://www.asd-europe.org/standards-specifications/` | the listing pages' parent |
| `default_prefix` | `"ASD-STAN"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | deletes what a complete crawl did not see, behind the 10% guard |

## The source: four listing pages

ASD-STAN publishes no API, no sitemap of its own and no search. What it
publishes is one page per programme, each naming its documents in its own shape
(all read 2026-12-27):

| page (`LISTINGS` key) | shape | records |
|---|---|---|
| `sms` | `<h5>` headings carrying the document's whole name and an eight-digit date, linked to a PDF on `umbraco.asd-europe.org` | 3: `SM-0001.01`, `SM-0001 Issue C`, `SM-0001 Issue B` |
| `s-series` | links to each specification's own `s-series.org` site by its slug, and states nothing else | 7: `S1000D` … `SX000i` |
| `checklists` | `<h5>` headings naming a checklist, linked to its PDF | 3 |
| `ste` | an `<h1>` headlining `ASD-STE100 Simplified Technical English` | 1 |

**Fourteen records** at the 2026-12-27 count, in eleven requests at one a
second.

Three quirks are worth knowing:

* **A heading states the designation inside the document's name.** The SMS page
  headlines `SMS Standard SM 0001 Issue C` — the designation is in the middle of
  it, printed with a **space** where the grammar wants a hyphen. `SM_DESIGNATION`
  reads the token out of the heading (issue included) and the flavour's
  `Designation.for` joins it; the heading stays the title.
* **The S-Series sites are read for their titles.** The listing page links one
  site per specification and names it nowhere, so the designation is the site's
  own slug (`/sx000i/` is `SX000i`) and the title is what that site headlines
  minus its sentence's subject (`S1000D is an international specification …`).
* **Only the SMS page states dates.** Its headings end with an eight-digit day
  (`20251118`), which becomes `date/published`. The specification sites and the
  STE page state no publication date, so their records carry none rather than an
  invented one.

**The fifth listing page is walked by nothing.** `performance-based-contracts-pbc/`
offers two CSSTOG guidance documents that state no designation: a record with no
designation has no file name, no docidentifier and no index row, so they are
skipped — the same reason AAMI's guides are.

**A checklist is written but not indexed.** Its name is its designation
(`ASD S Series Checklist S1000D (V.1.0)`), a form `Pubid::AsdStan` has no rule
for, so the record is stored and reported under `unindexed` — what an unreadable
designation does everywhere else in the fleet.

## Output

* `data/<slug>.yaml` — one record per document, the designation in the canonical
  form the grammar renders (`SM-0001 Issue C`, not the page's `SM 0001 Issue C`).
* `index-v2.yaml`, `index-v2.zip`, `index-v2.release.json` — the pubid index.
* `provenance.json`, `crawl-report.json` — each record's provenance names the
  listing page it was read off (`listing`).
