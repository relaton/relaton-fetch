# EVS (dataset `evs`)

`Relaton::Fetch::Adapters::Evs` populates `relaton/relaton-data-evs` from the
Estonian Centre for Standardisation's shop at evs.ee.

It is a **ported** dataset (`mode :enumerable`): the repository's own
`EvsFetcher` (its `Catalog`, `Build`, `YamlStore` and `Indexer`) is this adapter
now.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"evs"` | `relaton-data-evs` |
| `mode` | `:enumerable` | record at a time: one per product page |
| `pubid_flavor` | `:Evs` | `Pubid::Evs::Identifier` |
| `item_class` | `Relaton::Evs::Item` | the model a record round-trips through |
| `source_url` | `https://www.evs.ee` | the shop |
| `default_prefix` | `"EVS"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | `index-v1` is the printed designation |
| `prune` | `:none` | see below |
| `extra_options` | `--shard N`, `--reindex` | see below |

## Enumeration

evs.ee has no search endpoint and no listing markup (the shop search is
client-rendered), but it publishes a **sitemap index** whose shards list every
product page with a `<lastmod>` per URL — the one complete, machine-readable
inventory of the catalogue.

Only the English product pages are selected (`/en/evs-…`): the `/et/` pages are
the same publications in Estonian (the flavor's slug derives the locale from the
language suffix), and the remaining sitemap URLs are shop chrome (categories,
cart, news). A publication listed once per language block pointing at the same
English page is kept once, with the newest `lastmod` — which becomes the
record's date, so `--since` means what it says.

## `fetch`

The page is parsed by `Relaton::Evs::Scraper.parse_doc` — the flavor's own
parser, handed the page this crawl fetched through `ctx.http`.

Three behaviours are load-bearing and are kept:

* **A fresh page is not requested again.** A page whose stored record was
  fetched on or after the day the sitemap says it last changed is answered from
  `data/`, so the daily run re-fetches only what changed. `--force` re-fetches
  every page.
* **A page that is not a publication is skipped, not failed.** The catalogue
  carries newsletter issues, committee registrations and news posts whose
  heading becomes a "docidentifier"; a record the grammar cannot parse AND that
  lacks the product regions (no title, no ICS) is invisible to every consumer
  downstream and only pollutes the corpus. `fetch` answers `nil`, which the
  pipeline counts as skipped. A page **with** product data stays even when its
  id is unparseable: the grammar's gaps (EVS-ETS adoptions, EVS/TS) are
  reported, not a reason to drop real standards.
* **The crawl never deletes.** `Build` writes and updates, `Indexer` rebuilds
  both indexes over whatever `data/` holds. `prune :none` says the same.

Two repairs are made to the page before the flavor's scraper reads it, both of
which the committed corpus carried broken:

* **The body is decoded to UTF-8.** The shop declares no charset in its
  `Content-Type` and has served its product pages as windows-1252: a body read
  raw turns each single-byte quotation mark into a C1 control (`0x93` →
  U+0093, `0x96` → U+0096), which Psych refuses to emit — so the record is
  written and the index build over the corpus fails after it. The body is read
  as UTF-8 when its bytes are UTF-8, else in the charset the response (or the
  page's own meta) declares, else windows-1252; a page that arrives already
  carrying the C1 range is read back through the same map.
* **Block boundaries become word boundaries.** The description is HTML whose
  prose is separated by markup, and `#text` on an element joins text nodes
  with nothing between them — `sectors.<br />This` came out `sectors.This`,
  and a description wrapped every 60-odd characters came out
  `classificationprocedures`, `andcomponents`, `tobemeasured`. A space is put
  at every `<br>` and block-tag boundary, and the runs that leaves are
  collapsed to one.

## File names

The **sitemap slug** (`evs-en-18216-2026`), which is not always a slugging of
the printed designation: a consolidated adoption's `+A1` becomes `-a1` in the
shop's slug, not `-plus-a1`. The document carries its slug from its row, and its
designation from its page — the sitemap has no designation to give.

## The index's alias rows

An EVS national adoption of a CENELEC EN that adopts an IEC document (the 517
`EVS-EN 60052:2003`-style records) carries the adopted IEC document in its
`base` chain, and a settled pubid **derives** `implicit_adoption: true` on that
chain from the designation. The rebuild keys the row on the hash that carries the
flag; the rows the legacy indexer wrote do not carry it, so the 2026-12-25
cutover dropped them — 45,766 rows to 45,249, no record lost.

`index_aliases(item)` answers that pre-derivation shape: the same parsed
identifier with the derived flag cleared, which serializes to exactly the hash
the legacy row holds. Every record that derives the flag gets the alias (803 of
the 45,734 published records at the 2026-12-26 rebuild); no other record ever
had a second row, and none gets one.

## Quirks

* **`--reindex`** skips the crawl entirely and rebuilds both indexes over
  `data/`, which is the repository's own `--reindex`.
* **`--shard N`** crawls one sitemap shard (1-based): a partial crawl.
* **One published designation does not parse**
  (`EVS-EN 301 841-2 V1.1.12004`): it is written to `data/`, left out of
  `index-v2`, and listed in `crawl-report.json` — reported, never dropped.

## Running it

A dry run writes nothing, but it still makes every request the crawl makes: an
`:enumerable` adapter has no dry-run below `fetch`, unlike a passthrough dataset,
whose `--dry-run` runs no source at all. Bound a pre-flight with `--limit` where
the upstream is large.

```sh
bundle exec relaton-fetch evs --output /tmp/relaton-data-evs --dry-run
bundle exec relaton-fetch evs --output /tmp/relaton-data-evs --limit 5
bundle exec relaton-fetch evs --output /tmp/relaton-data-evs --reindex
```
