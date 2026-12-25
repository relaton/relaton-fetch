# W3C (dataset `w3c`)

`Relaton::Fetch::Adapters::W3c` populates `relaton/relaton-data-w3c` from the
World Wide Web Consortium's publications index at api.w3.org.

It is a **wrapped** dataset (`mode :passthrough`):
`Relaton::W3c::DataFetcher` does the whole crawl — it pages the specifications
index, fans every specification and its version history out over a bounded worker
pool, and writes `data/` plus the pubid `index-v2` itself. The adapter declares
what the dataset is, identifies and paces the crawl, and derives the legacy
index.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"w3c"` | `relaton-data-w3c` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"w3c"` | the fetcher takes no source name; this is the pipeline's name for the specifications index |
| `pubid_flavor` | `:W3c` | `Pubid::W3c::Identifier` |
| `item_class` | `Relaton::W3c::Item` | the model a record round-trips through |
| `source_url` | `https://api.w3.org/specifications` | the index the fetcher pages |
| `default_prefix` | `"W3C"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
ConfigureCrawl.apply                     # three ENV defaults — see below
Relaton::W3c::DataFetcher.fetch(prune: true)
IndexV1.write                            # derive_index_v1.rb
```

api.w3.org is fronted by Cloudflare, whose rate limiting is bimodal: a crawl
either never trips it or trips it and stays banned for the rest of the run. The
fetcher therefore aborts (`CrawlIncompleteError`) rather than save a truncated
dataset — incomplete pagination, a rate-limited page it gave up on, or more
resources lost to throttling than its budget allows — and the shared pacer and
governor never see this crawl: no request goes through `ctx.http`, because the
fetcher drives its own client against its own knobs.

## The crawl policy, and why it is the adapter's

`crawler.rb` runs `ConfigureCrawl.apply` before the fetch: three **environment
defaults** — `relaton`'s own knobs, read per crawl — because that is what the
flavor's fetcher reads:

| variable | default | why |
|---|---|---|
| `W3C_API_USER_AGENT` (`W3cApi::Hal::USER_AGENT_ENV_VAR`) | `relaton-data-w3c/crawler (+https://github.com/relaton/relaton-data-w3c) w3c_api/<version> (…)` | W3C asks API consumers to identify themselves so it can tell traffic sources apart and reach an operator instead of throttling silently; `w3c_api` otherwise sends only its own name |
| `RELATON_W3C_FETCH_CONCURRENCY` | `3` | one worker fewer than the fetcher's own default; a bigger pool bursts the per-spec version-history requests fast enough to trip the limiter |
| `RELATON_W3C_GAP` | `0.15` | the gap the fetcher's own pacer leaves between request starts |

`{Adapter#prepare}` applies them: an unset or blank variable gets its default, a
value an operator set is left alone, and {Adapter#after_crawl} writes back what
`prepare` replaced — a crawl leaves no process state behind, and a second crawl
in the same process starts from the environment it was given. (The adapter reads
the variable names from `w3c_api`, which the flavor's own fetcher requires, so
nothing new is loaded to do it.)

## The legacy index

`index-v1.yaml` is **derived from the `index-v2` the run just wrote**, never
crawled a second time, so the two published files cannot drift apart. Its rows
are the bespoke hash released relaton v2 consumers read:

```yaml
- :id:
    :code: CSS2
    :stage: REC
    :date: '19980512'
    :suff: fonts
  :file: data/rec-css2-19980512_fonts.yaml
```

`Relaton::W3c::PubId` and `Pubid::W3c` decompose a reference differently — PubId
splits `year` from `date` and keeps a `/`-suffix in `suff`, where pubid folds
both into the slug — so the pubid is rendered **without its publisher** and
re-parsed by `PubId`, which re-splits the rendered string. 44 rows of the
published corpus depend on it.

The derivation **declines** when there is no v2 index to derive from: nothing is
written and a committed `index-v1.yaml` is left untouched, rather than replaced
with `--- []`. That is the repository's own guard, and it is what keeps a run
correct against a flavor fetcher that writes no v2 index of its own.

## Quirks

* **The index wipe is gone.** `crawler.rb` removes `index-v*.{yaml,zip}` before
  a crawl (and keeps the glob narrow, because `index*` also matched the Ruby
  files beside it). The pipeline rebuilds both indexes from what the run
  produced, so there is no stale index to delete.
* **Every published designation parses** (18,239 records at the 2026-12 census),
  so the corpus holds no "reported, never dropped" case; the path is covered by
  the framework's own specs and by every other wrapped dataset that has one.
* **Pruning is the fetcher's.** `prune: true` keeps `data/` and deletes what the
  run did not write behind its own 90% ratio guard; `prune_unwritten` stays off.
* **The fetcher can outlive a ban by aborting.** A `CrawlIncompleteError` is a
  failed source, counted and listed in `crawl-report.json`, and the run publishes
  no index rows for it — never a partial corpus over a complete one.

## Running it

```sh
bundle exec relaton-fetch w3c --output /tmp/relaton-data-w3c --dry-run
bundle exec relaton-fetch w3c --output /tmp/relaton-data-w3c
```

`--dry-run` runs no source and writes nothing. `--limit` bounds *sources*, and
this dataset has one, so it is not a bounded crawl: the underlying
`DataFetcher.fetch` has no limit knob and truncating `data/` afterwards would
publish a deletion.
