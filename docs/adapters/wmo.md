# WMO (dataset `wmo`)

`Relaton::Fetch::Adapters::Wmo` populates `relaton/relaton-data-wmo` from the
World Meteorological Organization's Knowledge Hub.

It is a **ported** dataset (`mode :enumerable`): the repository's own
`WmoFetcher` (its `Sources::KnowledgeHub`, `Seed` and `Indexer`) is this adapter
now.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"wmo"` | `relaton-data-wmo` |
| `mode` | `:enumerable` | record at a time: one per hub entry |
| `pubid_flavor` | `:Wmo` | `Pubid::Wmo::Identifier` — the grammar is the SSOT, never hand-parsed |
| `item_class` | `Relaton::Wmo::Item` | the model a record round-trips through |
| `source_url` | `https://community.wmo.int/site/knowledge-hub` | the hub the seed reads |
| `default_prefix` | `"WMO"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:none` | see below |

## The crawl

The daily crawl is the **ungated half** of the population strategy: the Knowledge
Hub seed fills any record `data/` does not carry yet, then `index-v2` is rebuilt
over `data/`. The full e-Library walk (library.wmo.int, ALTCHA-gated) was the
one-time bootstrap that populated the corpus.

Two hub pages are the enumeration:

* **the GAW reports page** — a numbered list whose anchor text is only the report
  title, so the `GAW Report No. N` number is read from the paragraph's own text;
* **the WMO-No. 8 page** — one line whose link text states the current edition
  (`(WMO-No. 8), 2021/2018 edition`; the compound edition pair is a Pubid::Wmo
  face).

A generic fallback reads any other link whose text or URL carries an id the
grammar reads (`WMO/TD-No. 1551`). Unparseable links are data for the
parse-improvement round, not records — the machine index cannot carry them.

`fetch` writes the minimal seed record through the WMO flavor model, so it
round-trips like every other record in the corpus.

## Two behaviours that are load-bearing

* **An existing record is never overwritten.** When `data/` already carries a
  record for an entry's id, `fetch` answers that stored record instead of the
  seed — so the e-Library walk's fuller metadata survives the daily seed pass,
  and even `--force` rewrites the same bytes rather than a thinner record.
* **The crawl never deletes.** A hub entry that disappeared is a source's
  silence, not a deletion; `prune :none` says the same.

## The index, and its alias rows

`index-v2` has one row per record, keyed by the Pubid::Wmo parse of the record's
`id` — plus **alias rows**: any other docidentifier that parses as a Pubid::Wmo
id (a GAW report's `WMO/TD-No.` number) points at the same file, so either
series spelling resolves. That is `Adapter#index_aliases`, the one seam the
pipeline needed for this port: the published index holds 3,266 rows over 3,060
records.

## Quirks

* **A hub entry is an id or it is not an entry.** Enumeration yields nothing that
  the grammar cannot read, so the corpus holds neither a failing nor an
  unparseable record.
* **`--since` filters nothing**: the hub states no modification date.
* **The seed record is deliberately minimal** — an id, a title, the e-Library
  link, a doctype by series. The bootstrap walk's records carry the metadata;
  the seed's job is only that the id resolves.

## Running it

A dry run writes nothing, but it still makes every request the crawl makes: an
`:enumerable` adapter has no dry-run below `fetch`, unlike a passthrough dataset,
whose `--dry-run` runs no source at all. Bound a pre-flight with `--limit` where
the upstream is large.

```sh
bundle exec relaton-fetch wmo --output /tmp/relaton-data-wmo --dry-run
bundle exec relaton-fetch wmo --output /tmp/relaton-data-wmo
```
