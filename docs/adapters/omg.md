# OMG (dataset `omg`)

`Relaton::Fetch::Adapters::Omg` populates `relaton/relaton-data-omg` from the
Object Management Group's Specifications Catalog at omg.org.

It is a **ported** dataset (`mode :enumerable`): the repository's own
`OmgFetcher` (its `Catalog`, `Build`, `YamlStore` and `Indexer`) is this adapter
now, so the crawl runs under the shared pipeline — its pacing, its store, its
index — instead of a private one.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"omg"` | `relaton-data-omg` |
| `mode` | `:enumerable` | record at a time: one per specification version |
| `pubid_flavor` | `:Omg` | `Pubid::Omg::Identifier` |
| `item_class` | `Relaton::Omg::Item` | the model a record round-trips through |
| `source_url` | `https://www.omg.org/spec` | the catalog landing page |
| `default_prefix` | `"OMG"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `delay` | `1.2` | omg.org throttles the default rate (see **Politeness**) |
| `derives_v1` | `true` | the repository publishes both flavours |
| `prune` | `:none` | see below |
| `extra_options` | `--acronyms A,B` | restrict the crawl to named specifications (a partial crawl) |

## Enumeration

Two levels, both read through `ctx.http`:

1. **The acronym list.** The catalog landing page embeds a JSON-LD block whose
   `@imports` list every specification's About page — the acronym list, with no
   listing markup to scrape.
2. **The version list.** Each About page links the specification's version pages,
   whose URL shape is `/spec/<ACRONYM>/<VERSION>` with the version's spaces as
   slashes. The per-version About link is the one-per-version signal; asset and
   format links (PDF, XMI, issue-tracker paths) never carry the About tail.

One record per specification version, spelled `OMG <ACRONYM> <VERSION>`.

## `fetch`

The version page is parsed by `Relaton::Omg::Scraper.scrape_page` — the flavor's
own parser, not a re-implementation. A page that answers 404 (a version the
catalog lists but no longer serves) is an `UpstreamChanged` record failure:
counted and listed, never fatal to the crawl.

**The document carries its own designation.** The catalog spells a version as it
appears in a URL (`1.5 beta1`) where the page prints `1.5 beta`; the designation
of record is the page's, so `fetch` passes it as the document's `record_id`
instead of letting the pipeline's row-identity check reject a page that answered
correctly (six published records depend on this). The file name, on the other
hand, is the catalog's spelling, because that is what the published corpus is
keyed on.

## The index's alias rows

The catalog spelling is also a **lookup key**, so it gets a row of its own.
The legacy indexer accumulated one row per spelling — a page's designation
changed under a URL that did not — and a rebuild from `data/` keys one row per
record on the designation of record, so the 2026-12-25 cutover dropped 21 rows
(261 to 240, no record lost).

`index_aliases(item)` puts them back: the record's own `This Document:` link
(`https://www.omg.org/spec/<ACRONYM>/<VERSION>/About-<ACRONYM>`, with the
version's slashes as spaces) spelled the way `enumerate` spells a catalog
version and parsed like any other designation. A record whose catalog spelling
parses to its own designation (223 of the 240 published records) never had a
second row and gets none.

## Politeness

The listing requests (the landing page and each About page) go through
`ctx.http`. `Relaton::Omg::Scraper` reads the version page through its own
agent, because the flavor's parser owns both the parse and its request. The
adapter makes that request inside `ctx.http.paced`. The shared pacer, the
per-host gate, the governor and the retry budget thus apply to every page, and
`--delay`/`--workers` mean what they say everywhere else.

omg.org answers HTTP 429 when a crawl is too fast. The crawl of 2026-12-29
sent two listing requests a second, and got a 429 after 33 seconds. That is
about 70 requests a minute. The adapter declares `delay 1.2`, which is 50
requests a minute. A full crawl at that rate sent 484 requests in 10 minutes
and got no 429. The limit is an estimate, because the site does not publish it.

## Quirks

* **The crawl never deletes.** `Build` writes and updates, `Indexer` rebuilds both
  indexes over whatever `data/` holds, and a document that disappeared from the
  catalog is a source's silence rather than a deletion. `prune :none` says the
  same, so a run leaves `data/` alone whatever it saw.
* **Every published designation parses** (240 records at the 2026-12 census), so
  the corpus holds no "reported, never dropped" case.
* **`--since` filters nothing**: the catalog carries no modification date. A
  version page states a publication date, which is not when the record changed.
* **The catalog is not the whole specification set.** The crawl covers what the
  catalog lists; the flavor's `Bibliography` falls back to a live scrape on a
  miss, which is why the corpus is small and the index is a convenience rather
  than a complete catalogue.

## Running it

A dry run writes nothing, but it still makes every request the crawl makes: an
`:enumerable` adapter has no dry-run below `fetch`, unlike a passthrough dataset,
whose `--dry-run` runs no source at all. Bound a pre-flight with `--limit` where
the upstream is large.

```sh
bundle exec relaton-fetch omg --output /tmp/relaton-data-omg --dry-run
bundle exec relaton-fetch omg --output /tmp/relaton-data-omg --acronyms UML,AMI4CCM --limit 5
```
