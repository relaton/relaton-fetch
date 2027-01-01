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

The dataset holds BSI's own documents **and** the standards BSI resells, and
its `index-v2` rows are keyed by whichever identifier the printed designation
names: `pubid_class` is the base `::Pubid::Identifier` (the NISO pattern), so a
row may carry a `Pubid::Bsi` hash or a foreign publisher's hash.

* **BSI's own designations** (`BS EN ISO 9001:2015`, `BS 7671:2018+A1:2020`,
  `PAS 24:2016`) are keyed by their `Pubid::Bsi` parse, as they always were.
  The BSI spelling is its own identifier and stays the structured key — the
  reseller forms BSI prints (`BS EN ISO …`, `BS ISO …`) match through it.
* **Resold designations** — BSI sells another publisher's standard under that
  publisher's own designation: `ASTM D5585 - 21`, `SAE AS 5652A:2025`,
  `ISO 17097:2024`, `IEC 62629-1-2:2021`, `EN 13306:2016` — are routed to the
  publisher's grammar (`FOREIGN_FLAVORS`: ASTM, SAE, ASME, CSA, API, AAMI, UL,
  ISO, IEC, CenCenelec, ANSI — the declared order) and keyed by **that** pubid,
  pointing at the BSI record's file (relaton-data-bsi#4). A lookup for the
  standard therefore finds the BSI realisation beside the publisher's own
  record. The stored record's docidentifier is never touched — the record
  stays BSI's, and the printed BSI spelling stays in `index-v1`. A designation
  the BSI grammar itself reads as another flavor's identifier (the co-published
  `ISO 13823:2008`, `CWA 15455:2005` rows) is routed the same way.
* **A designation no grammar reads** (`BSI Shade gauge`, `BSI Unknown
  Product`) raises from `parse_pubid`; the callers report it and leave the
  record out of `index-v2` while `index-v1` keeps it by its printed string.
  The curated catalogue products with no standard designation (the owner-
  approved special-case policy, pubid-grammar#226; the same list
  `Relaton::Bsi::INDEX_EXCEPTIONS` the Pages machine index excludes) are
  skipped from `index-v2` without being listed as unindexed.

A resold designation never reaches the BSI grammar: its leading prefix
(`ASTM`, `ISO`/`ISO/…`, `SAE`, `ASME`, `API`, `IEC`, `ANSI`, `AAMI`, `CSA`,
`CEN`, `CENELEC`, `CLC`, `IEEE`, `EN`) is recognised first, because parsing
85k of them as BSI identifiers bought 85k failing parses per build and a
grammar complaint about a row the grammar was never meant to read. The
grammars whose declared prefixes claim a designation are tried before the rest
of the declared order, so a co-published `ISO/IEC 27001:2013` is still decided
by the order and no grammar is consulted that could not read the string.

At the 2026-12-26 rebuild 85,413 of the 189,523 catalogue records were unindexed;
99.6% of them are resold designations (ASTM 38,148, ISO 31,5xx, SAE 10,244, ASME
1,557, API 1,215, IEC 1,290, the AAMI family ~300).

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
* **Record-id spelling variants.** A catalogue row's printed designation can be
  a spelling the pubid grammar normalises on parse — `PD CLC IEC/TR
  61508-0:2019` renders `PD CLC IEC TR 61508-0:2019`, `BIP 2044:2020` renders
  `BS 2044:2020`, `ASIS/BSI BCM.01:2010` renders `BS BCM.01:2010`. The
  document's docidentifier carries the rendered form, so record validation
  compares the canonical designation as well as the raw string
  (relaton-fetch#59).
* **Stale stored docids are re-mapped.** A stored record whose `fetched:`
  covers the hit's `updated_at` but whose docidentifier no longer names the
  row's current designator (`EP 210` stored as `BS 210`, `BS EN 61526:2007`
  stored as `BS EN IEC 61526:2007`) is fetched again rather than handed on,
  so validation sees the current spelling (relaton-fetch#62).

## Running it

```sh
bundle exec relaton-fetch bsi --output /tmp/relaton-data-bsi --dry-run
bundle exec relaton-fetch bsi --output /tmp/relaton-data-bsi --limit 5
bundle exec relaton-fetch index bsi --output ../relaton-data-bsi
```
