# CEN (dataset `cen`)

`Relaton::Fetch::Adapters::Cen` populates `relaton/relaton-data-cen` from the
CEN/CENELEC standards portal at standards.cencenelec.eu.

It is a **ported** dataset (`mode :enumerable`): the repository's own
`CenFetcher` (its `Search::Client`, `Enumerate`, `Build` and `Indexer`) is this
adapter now. The ported modules live under `adapters/cen/` and load from the
adapter's own `autoload` lines.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"cen"` | `relaton-data-cen` |
| `mode` | `:enumerable` | record at a time: one per catalogue row |
| `pubid_flavor` | `:CenCenelec` | `Pubid::CenCenelec::Identifier` |
| `item_class` | `Relaton::Cen::Item` | the model a record round-trips through |
| `source_url` | `https://standards.cencenelec.eu` | the portal (APEX application 205, page 105) |
| `default_prefix` | `"CEN"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository publishes no legacy index |
| `prune` | `:guard` | see below |
| `extra_options` | `--committee ID` | see below |

## Enumeration

The portal has no API and no index. Its search form (`wwvFlowForm`) is driven
the way `Relaton::Cen::HitCollection#search` drives it: GET the portal, follow
the redirect, read the form's controls in document order (the `f10` key +
`f11` value pairs), fill `STAND_REF` and POST to the form's action with the
session cookie and the page as Referer.

A search returns at most **1000 rows** and says so when it truncates
("Your search returned more than 1000 rows. Only the first 1000 are
displayed."), so the catalogue is enumerated by partitioning on the form's own
facets, depth-first:

1. the committee (`TC_CODE_LIST`) — one search per committee option (the select
   lists 49 committees twice; one search per distinct value);
2. the deliverable type (`HEAD_LIST`: CWA, EN, HD, TR, TS) — for the committees
   whose whole result truncates;
3. the printed-reference prefix — `STAND_REF` is a SQL **LIKE** pattern: the
   family token before the number (`"EN "`, `"EN IEC "`, `"prEN "`) followed by
   the first digit (`"EN 6%"`), narrowed a digit at a time (`"EN 60%"`, …)
   while a part still truncates. The family tokens come from the rows the
   truncating page did show, with their leading-word truncations (`"prEN IEC "`
   and `"prEN "`, so the short forms the first 1000 rows may only hint at are
   asked for too).

A scope that truncates and can be split no further (its page showed no row with
a digit in its code) is an `UpstreamChanged` failure rather than a silently
short catalogue.

Rows are de-duplicated by printed code: partitions overlap (the search is a
substring match), and the portal holds a few duplicate records for one
designation under two `FSP_PROJECT` ids. One record per code.

## `fetch`

The detail page is parsed by `Relaton::Cen::Scraper.parse_page`, reached
through `Relaton::Cen::Hit#item` exactly as the repository reached it — the
flavor's parser is not re-implemented. The hit's collection is the adapter's
own `Collection`, whose `agent` answers the page the crawl fetched through
`ctx.http`, so every detail page goes through the shared pacer, the per-host
gate and the governor, whatever worker asks for it (the portal answers HTTP 500
to eight concurrent requests; four workers with a 0.5 s gap is the settled
shape — `--workers 4 --delay 0.5`, the uniform flags' defaults).

A page the scraper cannot read (a selector that matches nothing, a session that
expired) is `UpstreamChanged`: counted, listed, never fatal to the crawl.

## Pruning

`prune :guard` is the repository's own rule seen from the other side: the
crawler deleted what a complete crawl did not see, and only when the crawl saw
at least 90% of the existing corpus. The pipeline's guard refuses to delete
more than a tenth without `--force` — the same threshold.

`--committee` makes a crawl partial whatever the uniform flags say, so the
adapter's `complete?(ctx)` answers false for it and the prune step never runs
(`Adapter#complete?` is the hook; `--limit` and `--since` are partial by the
pipeline's own reading).

## File names

The printed designation, slugged the CEN way — which is the pipeline's own
default, because the default was taken from this repository: `"EN 13306:2017"`
→ `en-13306-2017`, and `"EN 285:2015+A1:2021"` →
`en-285-2015-plus-a1-2021`, so a consolidated identifier cannot collide with
the `/A1` amendment of the same base document.

Two different designations that slug to the same name both get a digest suffix
(the pipeline's, `sha256(id)[0,8]`; the repository's was `md5[0,6]`). Three of
the 59,240 published records are such a pair, so the first run under this
adapter renames them and tombstones the old names.

## Quirks

* **The enumeration is long**: ~50 minutes for the committee walk (and the
  crawl itself ~3.5 hours at ~3 documents/s with 6 workers). Every request
  goes through `ctx.http`, so `--delay` is the gap between request *starts*,
  shared by every worker.
* **`--rows-file PATH`** caches the enumerated rows as JSON: written by
  `after_crawl` after an enumeration, read by `prepare` on the next run, so a
  restarted crawl skips the walk. A dry run writes nothing, the cache included.
* **`--committee ID`** restricts the walk to one `TC_CODE_LIST` value — a
  partial crawl that prunes nothing.
* **`--reindex`** is the CLI's `index` command: `bundle exec relaton-fetch
  index cen` rebuilds `index-v2` over `data/` and crawls nothing.
* **A designation the grammar cannot read** (a draft such as `prEN 13306 rev`)
  is written to `data/` and left out of `index-v2`, warned about and listed in
  `crawl-report.json` — reported, never dropped.
* **A portal row carries no date**, so `--since` filters nothing here.
* **The session is a sequence of pages**: every search is posted from the page
  the previous one returned. An answer without the search form is not a result
  page but a session that expired; the client re-opens the session and sends the
  search again (three attempts) rather than reading the partition as empty.

## Running it

A dry run writes nothing, but it still makes every request the crawl makes —
including the enumeration's. Bound a pre-flight with `--limit`, and keep the
enumeration's cost in mind.

```sh
bundle exec relaton-fetch cen --output /tmp/relaton-data-cen --limit 5
bundle exec relaton-fetch cen --output ../relaton-data-cen --rows-file /tmp/cen-rows.json
bundle exec relaton-fetch cen --output ../relaton-data-cen --committee 3654152 --rows-file /tmp/cen-rows.json
bundle exec relaton-fetch index cen --output ../relaton-data-cen
```
