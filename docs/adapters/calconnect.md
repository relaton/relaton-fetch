# CalConnect (dataset `calconnect`)

`Relaton::Fetch::Adapters::Calconnect` populates
`relaton/relaton-data-calconnect` from the CalConnect standards register at
`standards.calconnect.org`.

It is a **wrapped** dataset (`mode :passthrough`):
`Relaton::Fetch::Fetchers::Calconnect` does the whole crawl and writes `data/` and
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
| `source_url` | `https://standards.calconnect.org/catalog.json` | the catalogue the fetcher reads |
| `default_prefix` | `"CalConnect"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher; the pipeline deletes nothing itself |

## The crawl it wraps

```ruby
Relaton::Fetch::Fetchers::Calconnect.fetch(prune: true)   # what crawler.rb does today
```

The fetcher sends one conditional `GET` for `catalog.json`. Its `items` list the
documents, and each item names one RXL file. For each document, the fetcher:

1. Downloads the RXL file.
2. Writes the record to `data/`. The `slug` of the item is the file name.
3. Indexes the record by the `Pubid::Calconnect::Identifier` of its primary
   docidentifier.

The catalogue lists each edition of a document. The editions share one `slug` and
one RXL file, so the fetcher reads them one time. It ignores a document with a
placeholder number, such as `CC/WD XXXXX:2026`.

The fetcher stores the `ETag` of the catalogue in `data/etag.txt` after a crawl
in which no document failed. If the catalogue did not change, the site answers
`304 Not Modified`, and the run does not change the tree.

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

* **An empty crawl fails the job.** The fetcher raises
  `Relaton::Calconnect::Error` if the catalogue has no `items`. It swallows every
  per-document scrape error, so an empty `data/` is the one signal that every
  document failed. `crawler.rb` aborts on `IndexV1.write`'s `nil`
  for exactly this reason; here `validate_corpus` refuses the empty corpus
  before any index is built over it.
* **`data/etag.txt` is a record-adjacent cursor.** It lives in `data/` because
  that is where the fetcher writes it, and it is therefore staged with the
  records; a fresh clone with no ETag simply fetches everything once.
* **Pruning is the fetcher's.** `prune: true` keeps `data/` between runs and
  deletes what the run did not write, behind the fetcher's own 90% ratio guard.
  If a document failed, the fetcher deletes nothing;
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
