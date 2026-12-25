# CCSDS (dataset `ccsds`)

`Relaton::Fetch::Adapters::Ccsds` populates `relaton/relaton-data-ccsds` from the
CCSDS publications list at `ccsds.org/publications/ccsdsallpubs/`.

It is a **wrapped** dataset (`mode :passthrough`):
`Relaton::Ccsds::DataFetcher` does the whole crawl and writes `data/` and the pubid
`index-v2` itself. The adapter declares what the dataset is, hands the fetcher
today's options, and owns the legacy index — which is the one thing this dataset
cannot build in-process at all.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"ccsds"` | `relaton-data-ccsds` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"ccsds"` | the fetcher takes no source name (`fetch(_source = nil)`); this is the string the repository's own `fetch_data("ccsds")` passes |
| `pubid_flavor` | `:Ccsds` | `Pubid::Ccsds::Identifier` |
| `item_class` | `Relaton::Ccsds::Item` | the model a record round-trips through |
| `source_url` | `https://ccsds.org/publications/ccsdsallpubs/` | the publications list, one JSON document |
| `default_prefix` | `"CCSDS"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher; the pipeline deletes nothing itself |

## The crawl it wraps

```ruby
processor = Relaton::Ccsds::Processor.new
processor.fetch_data("ccsds", prune: true)    # what crawler.rb does today
```

One JSON document carries every publication and its relations, so the crawl is:
parse each entry into a record, write `data/`, index it by the
`Pubid::Ccsds::Identifier` its primary docidentifier parses to, save the index.
An incremental crawl keeps the tree — byte-identical records are skipped and the
files this run no longer produces are pruned behind the fetcher's own 90% guard.

`Processor#fetch_data` is a `require` plus a delegation to
`Relaton::Ccsds::DataFetcher.fetch(source, **opts)`, so the adapter makes the
delegated call itself; there is nothing in the processor to wrap.

## The legacy index is a pubid-v1 child process

`index-v1.yaml` here is **not** a string index. Each row is the hash pubid **v1**
renders — `{publisher:, number:, book_color:, part:, series:, retired:, edition:}`
with symbol keys — because that is what the released `relaton-ccsds` line
deserializes. pubid v1 and the pubid v2 this gem runs on both define
`Pubid::Ccsds::Identifier`, so v1 cannot be loaded in this process at all.

So the derivation is a child process, and the child is the repository's own
`build_index_v1.rb` (declared by name, `LEGACY_SCRIPT`): it carries its own
dependency set, reads only each record's primary docidentifier *string* — no model
deserialization, so data-model drift between the two gem lines cannot break it —
and runs under `Bundler.with_unbundled_env` from the output root, exactly as
`crawler.rb` spawns it (`Context#run_subprocess`).

The child writes `index-v1.yaml`; the rows are then read back and handed to the
pipeline, which writes the file again from them. That keeps one writer for the
index's shape, and the rewrite is **byte-identical** to what the child wrote — a
pubid-less `Relaton::Index` save reproduces the published file exactly, symbol keys
and all (pinned by the spec). A stale legacy index is removed before the child
runs, so what is read back is only what the child produced; the repository's own
script does the same, as its first line.

A child that produced no row makes the derivation **decline**: nothing is written
and no `index-v1.zip` appears, rather than an empty index being published — which
still validates, and which no consumer notices. A child that *fails* fails the
index build, as `abort 'build_index_v1.rb failed'` fails the repository's crawl.

## Quirks

* **Two gem lines, one repository.** The records and `index-v2` are pubid v2's;
  `index-v1` is pubid v1's. Neither index can be rebuilt by the other's process,
  which is why the adapter names a script instead of deriving rows itself.
* **Every published designation parses today** (826 records at the 2026-12
  census), so the corpus holds no "reported, never dropped" case; the path is
  still covered by the framework's own specs and by the wrapped datasets that have
  one.
* **The repository's `zip` and `git add` lines are gone**, not ported: the
  pipeline writes the zip beside each index and lists both in
  `.relaton-fetch-stage.txt`.

## Running it

```sh
bundle exec relaton-fetch ccsds --output /tmp/relaton-data-ccsds --dry-run
bundle exec relaton-fetch ccsds --output /tmp/relaton-data-ccsds
```

`--dry-run` runs no source, writes nothing, and therefore spawns no child — it
prints the source, the prune state and the output directory.
