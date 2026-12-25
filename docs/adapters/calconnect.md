# CalConnect (dataset `calconnect`)

`Relaton::Fetch::Adapters::Calconnect` populates
`relaton/relaton-data-calconnect` from the CalConnect standards register at
`standards.calconnect.org`.

It is a **wrapped** dataset (`mode :passthrough`):
`Relaton::Calconnect::DataFetcher` does the whole crawl and writes `data/` and
the pubid `index-v2` itself. The adapter declares what the dataset is, hands the
fetcher today's options, and owns the legacy index and the artifacts around the
fetch — the index zip and release manifest, `provenance.json`,
`crawl-report.json` and the stage list.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"calconnect"` | `relaton-data-calconnect` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"calconnect"` | the fetcher takes no source name (`fetch(_source = nil)`); this is the pipeline's name for the one source it crawls |
| `pubid_flavor` | `:Calconnect` | `Pubid::Calconnect::Identifier` |
| `item_class` | `Relaton::Calconnect::Item` | the model a record round-trips through |
| `source_url` | `https://standards.calconnect.org/cc/index.json` | the register the fetcher reads |
| `default_prefix` | `"CalConnect"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher; the pipeline deletes nothing itself |

## The crawl it wraps

```ruby
Relaton::Calconnect::DataFetcher.fetch(prune: true)   # what crawler.rb does today
```

One conditional `GET` of `cc/index.json`. The register's entries carry each
record's whole payload, so the crawl is: parse every entry, write `data/`, index
each document by the `Pubid::Calconnect::Identifier` its primary docidentifier
parses to, save the index. An `ETag` stored beside the records
(`data/etag.txt`) makes an unchanged upstream answer `304 Not Modified`, and the
run then leaves the tree exactly as it was.

## `--force` is the repository's own `--force`

`crawler.rb` reads `--force` out of `ARGV` and wipes `data/` (which holds the
stored `ETag`, so the next fetch cannot answer 304) and `index-v2.{yaml,zip}`
before fetching. The uniform `--force` flag reaches the adapter as
`ctx.options.force`, and {Adapter#prepare} does the same wipe — **except on a
dry run**, which writes nothing at all and that includes deletions.

The index wipe on an *ordinary* run is gone by design: the pipeline rebuilds
`index-v2.yaml` from `data/`, so there is no stale index to delete and no glob
that can take a helper's own source file with it (the bug relaton-data-bipm
hit, and the reason its own glob is `index-v*`).

## The legacy index

`index-v1.yaml` is **derived from `data/`**: one row per record, keyed on the
document's own printed docidentifier (`CC/A 0001:2000`). It is not derived from
`index-v2` the way ecma, w3c, iana and bipm derive theirs, and it does not
depend on pubid at all — a renderer change cannot silently rewrite the file
every released relaton v2 consumer reads, and a document whose id pubid cannot
parse keeps its v1 row instead of disappearing.

## Quirks

* **An empty crawl fails the job.** The fetcher swallows every per-document
  scrape error and never raises, so `data/` holding nothing is the one signal
  that a crawl produced nothing. `crawler.rb` aborts on `IndexV1.write`'s `nil`
  for exactly this reason; here `validate_corpus` refuses the empty corpus
  before any index is built over it.
* **`data/etag.txt` is a record-adjacent cursor.** It lives in `data/` because
  that is where the fetcher writes it, and it is therefore staged with the
  records; a fresh clone with no ETag simply fetches everything once.
* **Pruning is the fetcher's.** `prune: true` keeps `data/` between runs and
  deletes what the run did not write, behind the fetcher's own 90% ratio guard;
  `prune_unwritten` stays off, so the gem does not delete a second time and
  writes no tombstone for what the fetcher removed (the shared crawler workflow
  derives `tombstones.yaml` from `git diff` until the workflow wave).
* **Every published designation parses today** (191 records at the 2026-12
  census), so the corpus holds no "reported, never dropped" case; the path is
  still covered by the framework's own specs and by every other wrapped dataset
  that has one.

## Running it

```sh
bundle exec relaton-fetch calconnect --output /tmp/relaton-data-calconnect --dry-run
bundle exec relaton-fetch calconnect --output /tmp/relaton-data-calconnect --force
```

`--dry-run` runs no source and writes nothing — it prints the source, the prune
state and the output directory, which is the pre-flight the data repository's
workflow verification uses. `--limit` bounds *sources*, and this dataset has
one, so it is not a bounded crawl: the underlying `DataFetcher.fetch` has no
limit knob and truncating `data/` afterwards would publish a deletion.
