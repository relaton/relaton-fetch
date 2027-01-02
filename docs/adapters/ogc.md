# OGC (dataset `ogc`)

`Relaton::Fetch::Adapters::Ogc` populates `relaton/relaton-data-ogc` from the
Open Geospatial Consortium's Naming Authority register.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Fetch::Fetchers::Ogc`
does the whole crawl and writes `data/` and `index-v2.yaml` itself. The adapter
declares what the dataset is, hands the fetcher today's options, and owns the
artifacts around it — including the legacy `index-v1`, which it derives.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"ogc"` | `relaton-data-ogc` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"ogc"` | the fetcher takes no source name; this is the pipeline's name for the register it reads |
| `pubid_flavor` | `:Ogc` | `Pubid::Ogc::Identifier` |
| `item_class` | `Relaton::Ogc::Item` | the model a record round-trips through |
| `source_url` | the register's `docs.json` | one document, conditionally fetched |
| `default_prefix` | `"OGC"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Fetch::Fetchers::Ogc.fetch(prune: true)   # what crawler.rb does today
OgcIndexBuilder.build_index_v1                 # -> #derive_v1_rows here
```

The register is **one document**: `docs.json` under the `opengeospatial/
NamingAuthority` repository, fetched with `If-None-Match` from an ETag the
fetcher caches at `data/etag.txt`. Each list entry carries its record's whole
payload, so one request enumerates and describes every document (~1,295 at the
2026-12 crawl); entries of `type "CC"` (committee records) are skipped.

## The legacy index it derives

`index-v1.yaml` is rebuilt from the `data/` tree and nothing else, because every
released relaton line still reads `index-v1.zip` from this repository. Each
row's id is the document's primary docidentifier **verbatim** — the corpus
holds `11-038R2` with an upper-case revision and `20-001r2 ` with a trailing
space, and that is the string the released client searches for. pubid's
canonical form is a v2 concern and must not leak back into v1.

Two guards, both inherited from the repository's own `OgcIndexBuilder`, because
each is the difference between a red crawl and an index that is quietly short:

* **completeness** — a document whose primary docidentifier cannot be read
  raises instead of being dropped. That is the divergence behind
  metanorma/metanorma-pdfa#95: a row naming a data file the crawl had deleted,
  which every lookup answered "not found".
* **uniqueness** — two rows may not share an id. The fetcher indexed through
  `Relaton::Index::Type#add_or_update`, which overwrites, so a plain walk of
  `data/` would publish duplicate rows resolving to whichever file a client's
  scan reaches first.

Both raise `Errors::IndexBuildError`, which is fatal: a run that cannot publish
a whole index publishes none.

## Politeness

One conditional GET per run. The pipeline's pacer and governor see none of it —
the fetcher uses its own `Net::HTTP` — which is the trade a wrapped dataset
makes.

## Quirks

* **File names are not designations.** The register writes `08-069R2.yaml` while
  the printed designation is `08-069r2`; the v1 row keys on the latter and the
  file on the former. Both are the published corpus's own convention.
* **`data/etag.txt` is never committed.** The fetcher writes the register's ETag
  there to make the next run a `304`, but the file is not in the committed tree
  (the shared workflow stages `data/*` at its own discretion and has not staged
  this one), so in CI every run answers `200` and re-reads the whole register.
  Declaring `commit_paths "data/etag.txt"` would start committing it — a
  behaviour change, so it is left as it is today.
* **The digest ledger is off.** The fetcher can skip an unchanged list entry
  (`unchanged?`), but only when `digest_ledger: true` is passed, and the
  repository's crawl does not pass it: every entry is parsed and written.
* **Every published designation parses.** All 1,295 parse as `Pubid::Ogc` ids,
  so this corpus has no "reported, never dropped" case — the shared example that
  needs one skips for this adapter.
* **Pruning is the fetcher's.** As for CIE: `prune: true`, the fetcher's own 90%
  ratio guard, `prune_unwritten` off, and no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch ogc --output /tmp/relaton-data-ogc --dry-run
bundle exec relaton-fetch ogc --output /tmp/relaton-data-ogc
```
