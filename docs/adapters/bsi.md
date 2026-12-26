# BSI (dataset `bsi`)

`Relaton::Fetch::Adapters::Bsi` populates `relaton/relaton-data-bsi` from the
British Standards Institution's Shopify storefront at shop.bsigroup.com.

It is a **ported** dataset (`mode :enumerable`): the repository's own
`BsiFetcher` (its `Catalog`, `Build` and `Indexer`) is this adapter now. The
ported modules live under `adapters/bsi/` and load from the adapter's own
`autoload` lines.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"bsi"` | `relaton-data-bsi` |
| `mode` | `:enumerable` | record at a time: one per catalogue hit |
| `pubid_flavor` | `:Bsi` | `Pubid::Bsi::Identifier` |
| `item_class` | `Relaton::Bsi::Item` | the model a record round-trips through |
| `source_url` | `https://shop.bsigroup.com` | the storefront (`Relaton::Bsi::HitCollection::DOMAIN`) |
| `default_prefix` | `"BSI"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | `index-v1` is the printed designation, co-published rows included |
| `prune` | `:none` | see below |
| `extra_options` | none | `--force` and `--limit` are the uniform flags; `--reindex` is the CLI's `index` command |

## Enumeration

The storefront's **Algolia** search index (`shopify_products`) — the same index
`Relaton::Bsi::HitCollection` searches — is the one complete, machine-readable
inventory of the catalogue (~190,000 records). The knowledge site's sitemap
lists URLs whose designators only survive into the page payloads.

The index cannot be `browse`d with the storefront's search-only key, and the key
paginates at most one page per query (`paginationLimitedTo`). Every record,
however, carries a numeric Shopify `id`, so the catalogue is walked by
**id-range partitioning**:

1. an exponential probe proves the exclusive upper bound (the smallest power of
   ten past every `id`, by an empty filtered count);
2. a range whose query returns a full page (1000) has more records than one
   page holds, and **splits**, recursively, until every leaf fits one page.

A plain `id > cursor` walk does not work: Algolia answers in its own ranking
order, so a page's largest id is not the next cursor. The split pivots on the
**median id of the returned page**, not the range's numeric midpoint — Shopify
allocates ids in bursts, and a width split would re-walk the same narrow band
dozens of levels deep. Records are de-duplicated by `objectID` across the
overlapping partitions. A range that is full at minimum width (a thousand
variants sharing one id) is dropped **loudly** — a warning naming the count —
rather than truncated silently or looped over forever.

Every query goes through `ctx.http`: the shared pacer spaces the walk (the
hundreds of queries the partitioning costs), and the agent's retry budget
covers the CDN's transient 5xx.

## `fetch`

The hit is mapped onto the flavor model with the repository's own mapping — the
field mapping of `Relaton::Bsi::Scraper` (the live flavor's per-item GraphQL
client) minus its GraphQL-only enrichment (abstract, committee contributor,
ISBN), because the catalogue walk must not cost one Shopify request per
product: docidentifier, titles (intro/main/part split), published date, status,
publisher, ICS, doctype (with the `Flex` and `PAS` special cases), structured
identifier, source link, London place.

Three behaviours are load-bearing and are kept:

* **The printed identifier is cleaned before it is parsed.** The catalogue
  prints `LOOSELEAF`, `(A5 LAMINATED)` and the `- TC` technical-change marker
  as suffixes on the designator; the flavor's `HitCollection` strips them off
  the code it parses, and so does the adapter — or every technical-change row
  would defeat the grammar. The shop's **product form** — `(CD-ROM)`,
  `(Pack of 100 laminated)`, `CD-ROM`, `Series Kit`, `- SET`, `Version 1` — is
  stripped too, case-insensitively and repeatedly (`(Spanish) (Paperback)` →
  `(Spanish)`): it is a product attribute, not part of the designation, and it
  kept 83 of the 311 BSI-family rows pubid 2.0.98 cannot index unparseable
  (relaton-data-bsi#4). A parenthesised **language** (`(Spanish)` — the
  grammar's `translation_lang`), a `(R2002)` reaffirmation and a `(2R)`
  revision stay.
* **A fresh hit is not mapped again.** A record whose stored `fetched:` date
  is on or after the hit's catalogue `updated_at` is answered from `data/`, so
  a crawl resumes and the daily run rebuilds only what changed upstream.
  `--force` re-maps every hit.
* **An unparseable designator is kept or skipped by what the row is.** A
  `standard` or `fast-track-standard` row whose designator the grammar cannot
  read (`BS 381C SET:1996 (R2002)`) stays in the corpus — a standard without a
  parseable id is a grammar gap to report — and is warned about with
  "keeping". Any other row with an unparseable designator (a marketing kit, a
  publication) is not a standard: `fetch` answers `nil`, which the pipeline
  counts as skipped. A row with no designator at all is skipped the same way.

A row the mapping cannot read (a published date the catalogue spells wrongly)
is `UpstreamChanged`: counted, listed, never fatal to the crawl.

## The index key of a record

`index-v2` carries `Pubid::Bsi` identifiers only, exactly as the repository's
indexer built it: a designator that parses into **another flavor's** identifier
— the catalogue's co-published `ISO 9001:2015`, `IEC 60068-2-1:2007`,
  `EN 13306:2016` rows — is refused by `Adapter#parse_pubid`, so the callers
report it and leave the record out of the structured index, while `index-v1`
keeps the row by its printed string. The canonical ISO/IEC/CEN records live in
their own flavors' datasets.

A **foreign publisher's** designation is routed by its leading prefix before
any parse (`ASTM`, `ISO` and `ISO/…`, `SAE`, `ASME`, `API`, `IEC`, `ANSI`,
`AAMI`, `CSA`, `CEN`, `CENELEC`, `CLC`, `IEEE`, `EN`): BSI resells those
standards under their own designations, and at the 2026-12-26 rebuild 85,062 of
the 85,373 unindexed rows (99.6%) are these — ASTM 38,148, ISO 31,5xx, SAE
10,244, ASME 1,557, API 1,215, IEC 1,290, the AAMI family ~300. Parsing each
one as a BSI identifier bought 85k failing parses per build and a grammar
complaint that says nothing about the row; `parse_pubid` now names it as a
foreign designation, and the record still stays in `index-v1` (relaton-data-bsi#4).

## Pruning

The repository's crawl never deletes: `Build` writes and updates, `Indexer`
rebuilds both indexes over whatever `data/` holds. A product that left the
catalogue is a source's silence rather than a deletion. `prune :none` says the
same here.

## File names

The catalogue **handle** (`bs-en-iso-9001-2015-quality-management-systems-requirements`),
which is what the published corpus is keyed on and not a slugging of the
designation.

## Quirks

* **`--reindex`** is the CLI's `index` command: `bundle exec relaton-fetch
  index bsi` rebuilds both indexes over `data/` and crawls nothing.
* **`--limit N`** walks the whole catalogue (the walk is cheap: ~190 queries)
  and maps at most N hits; the index still covers everything on disk.
* **`--since`** is real here: the catalogue's `updated_at` is the record's
  date.

## Running it

```sh
bundle exec relaton-fetch bsi --output /tmp/relaton-data-bsi --dry-run
bundle exec relaton-fetch bsi --output /tmp/relaton-data-bsi --limit 5
bundle exec relaton-fetch index bsi --output ../relaton-data-bsi
```
