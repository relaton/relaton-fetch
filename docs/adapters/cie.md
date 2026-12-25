# CIE (dataset `cie`)

`Relaton::Fetch::Adapters::Cie` populates `relaton/relaton-data-cie` from the
CIE — International Commission on Illumination — catalogue, which Techstreet
hosts on CIE's behalf behind Cloudflare.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Cie::DataFetcher`
does the whole crawl and writes `data/` and `index-v2.yaml` itself. The adapter
declares what the dataset is, hands the fetcher today's options, and owns the
artifacts around it — the index zip and release manifest, `provenance.json`,
`crawl-report.json` and the stage list.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"cie"` | `relaton-data-cie` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"cie"` | the fetcher takes no source name (`fetch(_source = nil)`); this is the pipeline's name for the one source it crawls |
| `pubid_flavor` | `:Cie` | `Pubid::Cie::Identifier` parses the printed designations |
| `item_class` | `Relaton::Cie::Item` | the model a record round-trips through |
| `source_url` | the Techstreet search | what the fetcher walks |
| `default_prefix` | `"CIE"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` — **frozen** | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher; the pipeline deletes nothing itself |

## The crawl it wraps

```ruby
Relaton::Cie::DataFetcher.fetch(prune: true)     # what crawler.rb does today
```

Two phases, both inside the flavor's fetcher:

1. **Listing, serial.** The search at
   `www.techstreet.com/cie/searches/31156444?page=1&per_page=100` is walked
   page by page behind its `a.next_page` link (~12 pages, ~1,160 hits at the
   2026-12 crawl).
2. **Detail pages, parallel.** The hits are fanned out over a bounded pool of
   **stealth Ferrum (Chrome) agents** — one browser per worker, each with its
   own adaptive pacing that starts at 1 s and doubles to 32 s on trouble. The
   pool size is `RELATON_CIE_CONCURRENCY` (default 5). Linux runs headful under
   Xvfb; the agent masks the usual headless tells and waits out the Cloudflare
   "Just a moment…" challenge (up to 30 s) before parsing.

A translation hit (`…-de?product_id=…`) carries its English document's primary
id, so it is deferred and merged into that record as a `hasTranslation` relation
rather than overwriting it. Two hits that map to one output file resolve to the
last-by-position one, so the output does not depend on worker completion order.

## Politeness

**The pipeline's pacer and governor do not see this crawl.** No request goes
through `ctx.http`: the fetcher drives its own browsers, so `--delay` and
`--workers` have no effect here and the politeness is the fetcher's — per-worker
adaptive gaps, small pool, challenge waits. That is the trade a wrapped dataset
makes; a port (W2's `Adobe`, `Omg`, …) is how a crawl moves under the shared
pacing.

## Quirks

* **`index-v1.yaml` is frozen.** The committed file is read by every released
  relaton line and nothing has re-derived it since the pubid migration, so the
  adapter declares `derives_v1 false` and the IndexBuilder touches only
  `index-v2`. Re-deriving one from `data/` would republish a file consumers pin.
* **Eleven designations do not parse** (`CIE PO05 Pages 224-229`, the `CIE PS`
  and `CIE TN` series — conference volumes and notes, not standards). They are
  written to `data/`, left out of `index-v2`, and listed in
  `crawl-report.json` (`lists.unindexed`): reported, never dropped.
* **Pruning is the fetcher's.** `prune: true` keeps `data/` between runs and
  deletes what the run did not write, behind the fetcher's own 90% ratio guard;
  `prune_unwritten` stays off, so the gem does not delete a second time and
  writes no tombstone for what the fetcher removed (the shared crawler workflow
  derives `tombstones.yaml` from `git diff` until the workflow wave).
* **A failed crawl can be a browser failure.** The fetcher raises out of
  `fetch` if a Chrome launch fails or the challenge never clears; the pipeline
  counts the source as failed, lists it, and publishes no index rows for it.

## Running it

```sh
bundle exec relaton-fetch cie --output /tmp/relaton-data-cie --dry-run
bundle exec relaton-fetch cie --output /tmp/relaton-data-cie
```

`--dry-run` runs no source and writes nothing — it prints the source, the prune
state and the output directory, which is the pre-flight the data repository's
workflow verification uses. `--limit` bounds *sources*, and this dataset has
one, so it is not a bounded crawl: the underlying `DataFetcher.fetch` has no
limit knob and truncating `data/` afterwards would publish a deletion.
