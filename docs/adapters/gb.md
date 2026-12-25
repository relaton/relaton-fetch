# GB (dataset `gb`)

`Relaton::Fetch::Adapters::Gb` populates `relaton/relaton-data-gb` from China's
national standards catalogue on openstd.samr.gov.cn (GB, GB/T and GB/Z).

It is a **ported** dataset (`mode :enumerable`): the repository's own
`GbFetcher` (its `Catalog`, `Build`, `YamlStore` and `Indexer`) is this adapter
now. All per-page parsing stays in the gem's `Relaton::Gb::GbScraper`, exactly
as it did: the adapter enumerates the catalogue, fetches each hit's detail page
through the crawl's own agent, and hands the page to
`GbScraper.scrapped_data`.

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
  partial crawl).
* **`--workers` is the pipeline's**, defaulting to 4 where the repository's own
  default was 24 detail fetches: pass `--workers 24` to restore it. The listing
  pages have their own `--page-workers`.
* **Every published code parses** (70,341 records at the 2026-12 census), so the
  corpus holds no "reported, never dropped" case.
* **A detail page that lost its structure** is an `UpstreamChanged` record
  failure — counted and listed, never fatal to the crawl.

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
