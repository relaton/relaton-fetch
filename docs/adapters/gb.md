# GB (dataset `gb`)

`Relaton::Fetch::Adapters::Gb` populates `relaton/relaton-data-gb` from two
sources: China's national standards catalogue on openstd.samr.gov.cn (GB, GB/T
and GB/Z) and, for the engineering-construction national standards (the
GB/GB-T/GB-Z 5xxxx series openstd excludes) that catalogue's second source,
jianbiaoku.com (建标库, `Adapters::Gb::Jianbiaoku`).

It is a **ported** dataset (`mode :enumerable`): the repository's own
`GbFetcher` (its `Catalog`, `Build`, `YamlStore`, `Jianbiaoku` and `Indexer`)
is this adapter now. All per-page parsing stays in the gem's
`Relaton::Gb::GbScraper`, exactly as it did: the adapter enumerates the
openstd catalogue, fetches each hit's detail page through the crawl's own
agent, and hands the page to `GbScraper.scrapped_data`. The jianbiaoku books
are built from the book page's metadata and the first chapter's preamble
(below).

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"gb"` | `relaton-data-gb` |
| `mode` | `:enumerable` | record at a time: one per catalogue hit |
| `pubid_flavor` | `:Gb` | `Pubid::Gb::Identifier` |
| `item_class` | `Relaton::Gb::Item` | the model a record round-trips through |
| `source_url` | `https://openstd.samr.gov.cn/bzgk/std/std_list` | the std_list catalogue |
| `default_prefix` | `"Chinese Standard"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | see below |
| `extra_options` | `--types 1,2,3`, `--page-workers N` | see below |

## Enumeration

The portal's `std_list` page lists every national standard in a `result_list`
table, filtered by type (`p.p1`): 1 mandatory (GB), 2 recommended (GB/T),
3 guidance technical documents (GB/Z). The foreign-language versions (`p.p1=6`)
are translations of the same documents and are out of scope, as are the
sector/social standards (the GB flavor's other portals).

Paging is `page`/`pageSize` at 200 rows (the largest page the portal answers
quickly); the page's own script carries the page count (`var count = N` — pages,
not rows). Page 1 of a type is fetched first, then that type's remaining pages
concurrently (`--page-workers`, default 6) — the portal is slow per page.

Each row gives the 32-hex `hcno` that keys the detail page, the code, the status
and the release date. Rows are **de-duplicated by code**: the catalogue can list
a code twice (a withdrawn and a current row) and one file must hold one document.
The release date becomes the record's date, so `--since` means what it says.

### The jianbiaoku engineering-construction source

The engineering-construction national standards (工程建设国家标准 — the
GB/GB-T/GB-Z 5xxxx series) are outside openstd's system, which states that
工程建设 standards are not included there. `Adapters::Gb::Jianbiaoku`
enumerates them from jianbiaoku.com's category listings: 国家规范 (117–123,
167, 887) and 施工验收 (172, 178–181, 306, 307), paged
`/webarbs/list/<category>/<page>.shtml` with the page's own
`data-page-count`. Each `book_item` row gives the book id, title, printed
designation and update date. Rows are filtered to designations matching the
GB/GB-T/GB-Z 5xxxx range (`GB 50016-2014（2018年版）`, `GB/T 50378-2019`,
`GB 55016-2021`) and de-duplicated by book id and by base designation (the
newest listing row wins); the listing's update date becomes the record's
`updated_at`, so `--since` applies.

A **full crawl** (no `--types`) enumerates jianbiaoku alongside openstd.
`--types` restricts the crawl to the openstd catalogue (a partial crawl), as
the repository's own crawler did, so the openstd-only flag keeps its meaning.

The book's record is built from the book page (`/webarbs/book/<id>.shtml`:
`<meta name="keywords">` carries the title and printed designation, the first
TOC chapter link is followed) and the first chapter's preamble
(`div.book-content-text`: the approving ministry's announcement date, else the
implementation date 施行日期, and the approving ministry — 住建部 or 建设部).
The primary docidentifier is the base designation pubid reads (`GB 50016-2014`);
when the site prints an edition note (`GB 50016-2014（2018年版）`) the printed
designation is a secondary docidentifier. `ext.gbtype.topic` is
`engineering-and-construction`, the source URI is the book page, and only
bibliographic metadata is recorded — never the standard's text.

## `fetch`

The detail page (`newGbInfo?hcno=`) is fetched through `ctx.http` and parsed by
the gem's `GbScraper.scrapped_data`. Two normalizations the repository's own
build applies are kept:

* **CCS codes are upper-cased, and an unresolvable one is dropped.** The
  portal's CCS column occasionally prints `k04` or a code missing from the cnccs
  reference data; cnccs raises for an unknown code while the item is serialized.
  The document is still written, without its classification.
* **A blank ICS entry is dropped**, so the record round-trips.

`item.fetched` stays **nil**, as in the repository: an unchanged record stays
byte-identical, so a daily crawl commits only real changes (the pipeline's own
unchanged-record check compares everything but the `fetched:` line).

## Pruning

`prune :guard` is the repository's own 90% ratio guard seen from the other side:
refuse to delete more than a tenth of the existing corpus without `--force`, so
a crawl that stopped early leaves `data/` as it was rather than committing a
mass deletion. A partial crawl (`--limit`, `--since`) prunes nothing.

## Quirks

* **`--types 1,2,3`** restricts the crawl to catalogue `p.p1` filter values (a
  partial crawl: the jianbiaoku source is skipped too).
* **`--workers` is the pipeline's**, defaulting to 4 where the repository's own
  default was 24 detail fetches: pass `--workers 24` to restore it. The listing
  pages have their own `--page-workers` (default 6 for openstd, 4 for
  jianbiaoku).
* **Every published code parses** (70,341 records at the 2026-12 census), so the
  corpus holds no "reported, never dropped" case.
* **A detail page that lost its structure** is an `UpstreamChanged` record
  failure — counted and listed, never fatal to the crawl.
* **A jianbiaoku book page without its metadata** falls back to the listing
  row's title and designation (no chapter preamble: no date, no publisher).
  A missing book page (HTTP 4xx) is an upstream failure counted for the
  crawl.

## Running it

A dry run writes nothing, but it still makes every request the crawl makes: an
`:enumerable` adapter has no dry-run below `fetch`, unlike a passthrough dataset,
whose `--dry-run` runs no source at all. Bound a pre-flight with `--limit` where
the upstream is large.

```sh
bundle exec relaton-fetch gb --output /tmp/relaton-data-gb --dry-run
bundle exec relaton-fetch gb --output /tmp/relaton-data-gb --types 3 --limit 5
bundle exec relaton-fetch gb --output /tmp/relaton-data-gb --workers 24
```
