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

## File names

The **sitemap slug** (`evs-en-18216-2026`), which is not always a slugging of
the printed designation: a consolidated adoption's `+A1` becomes `-a1` in the
shop's slug, not `-plus-a1`. The document carries its slug from its row, and its
designation from its page — the sitemap has no designation to give.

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
