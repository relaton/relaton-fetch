# ETSI (dataset `etsi`)

`Relaton::Fetch::Adapters::Etsi` populates `relaton/relaton-data-etsi` — the
largest of the wrapped datasets, ~68,000 records — from ETSI's standards-search
endpoint.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Etsi::DataFetcher`
does the whole crawl and writes `data/` and `index-v2.yaml` itself. The adapter
declares what the dataset is, hands the fetcher today's options, and derives the
legacy index.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"etsi"` | `relaton-data-etsi` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"etsi"` | the fetcher takes no source name; this is the pipeline's name for the search it pages |
| `pubid_flavor` | `:Etsi` | `Pubid::Etsi::Identifier` |
| `item_class` | `Relaton::Etsi::Item` | the model a record round-trips through |
| `source_url` | `https://www.etsi.org/custom/standardssearch/data.php` | the JSON endpoint, paged at 50 records |
| `default_prefix` | `"ETSI"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Etsi::DataFetcher.fetch(prune: true)   # what crawler.rb does today
EtsiIndexBuilder.build_index_v1                 # -> #derive_v1_rows here
```

The endpoint is paged 50 records at a time with `version=1`, which keeps the
**superseded editions** in the result set (`version=0` would return only the
current edition of each branch and lose e.g. two of the three editions of
`ETSI EN 319 142-1`). It makes the crawl about 2.4 times larger — see the
flavor's own `docs/etsi.md` before changing it. Documents with parts are deferred
and fetched after the first pass, so a part is never written without its parent.

## The legacy index it derives

`index-v1.yaml` is rebuilt from the `data/` tree, keyed on each record's primary
docidentifier verbatim, and **every record must reach it**: the released
`relaton-etsi` 2.1.x line still reads `index-v1.zip` from this repository, and an
index quietly one record short is the divergence behind
metanorma/metanorma-pdfa#95 — a row naming a data file the crawl had deleted,
which every lookup answered "not found". A record whose id cannot be read raises
`Errors::IndexBuildError` rather than dropping out.

No uniqueness guard, unlike OGC: the fetcher writes the data file and adds the v2
row in one method and returns before either when pubid rejects the id, so two
records cannot share a designation here.

## Politeness

The pipeline's pacer and governor see none of this crawl — the fetcher paces its
own requests against the endpoint — which is the trade a wrapped dataset makes.

## Quirks

* **Every published designation parses** (`Pubid::Etsi` reads the deliverable
  type, the number, the `V…` version and the `(YYYY-MM)` date), so this corpus has
  no "reported, never dropped" case.
* **The printed designation carries the edition** (`ETSI ETR 076 ed.1 (1993-03)`
  beside `… ed.3 (1995-02)`), so two editions of one deliverable are two records
  with two legacy rows, not one row overwritten.
* **Pruning is the fetcher's**: `prune: true`, its own 90% ratio guard,
  `prune_unwritten` off, no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch etsi --output /tmp/relaton-data-etsi --dry-run
bundle exec relaton-fetch etsi --output /tmp/relaton-data-etsi
```
