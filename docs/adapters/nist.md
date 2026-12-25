# NIST (dataset `nist`)

`Relaton::Fetch::Adapters::Nist` populates `relaton/relaton-data-nist` from the
NIST-Tech-Pubs MODS export (supplemented with the CSRC pubs-export feed for
draft-stage records), plus two curated records the repository keeps itself.

It is a **wrapped** dataset with a **curated static tree** (`mode :passthrough`).

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"nist"` | `relaton-data-nist` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"latest"` | the source **is** the release the crawl reads: `fetch(source)` builds the download URL from it, and `"latest"` is what the repository's argument-less `fetch(prune: true)` resolves to |
| `pubid_flavor` | `:Nist` | `Pubid::Nist::Identifier` |
| `item_class` | `Relaton::Nist::Item` | the model a record round-trips through |
| `source_url` | `https://github.com/usnistgov/NIST-Tech-Pubs/releases` | the MODS export's releases |
| `default_prefix` | `"NIST"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher; the pipeline deletes nothing itself |

## The crawl it wraps

```ruby
Relaton::Nist::DataFetcher.fetch(prune: true)   # what crawler.rb does today
Dir["static/*.yaml"].each { … index.add_or_update pid, file }   # then the curated records
```

The fetcher reads the NIST-Tech-Pubs release's `allrecords-MODS.xml` and supplements it
with the CSRC `pubs-export.zip` for the draft rows the MODS does not carry; an
incremental run (`prune: true`) keeps the tree, skips byte-identical records and prunes
what the run no longer produces behind its own 90% guard. With `prune: false` the
fetcher wipes the tree itself — which is why `--no-prune` here is a different crawl, not
a slower one.

## The frozen legacy index

`index-v1.yaml` is committed and **frozen**: it is the 19,515-row file a released
consumer pins, 1,494 records behind the corpus, and **nothing rewrites it**. Deriving
one from `data/` would republish a different file under the name those consumers read, so
`derives_v1` stays false and the pipeline leaves the file alone.

The repository's `crawler.rb` opens with `FileUtils.rm Dir.glob('index*')`, which deleted
that committed file out of the working tree on every run. It never reached git — the
shared workflow's `git add index*.yaml` glob expands to the files that *exist*, so a
deleted one staged nothing — but the dataset no longer depends on that accident: the
index wipe is not ported, and the pipeline only ever rewrites the index it declared.

## The curated static tree

`static/` holds two dataset-level records (`NIST Research Library 2022`/`2023`). The
repository's own crawler merged them into the pooled index after the fetch, parsing each
record's primary docidentifier with `Pubid::Nist` — never a raw String, because the index
sorts by the id's number and a String crashed the save — and skipping one that would not
parse.

That is `Adapter#index_paths`: the index is rebuilt from scratch *after* `after_crawl`,
so merging into a pooled index would be undone by the rebuild. The IndexBuilder keys
each record the same way (the parsed primary docidentifier) and lists rather than fails
an id it cannot parse.

## Quirks

* **The static records do not round-trip byte-for-byte** through `Relaton::Nist::Item`
  (the model adds `schema_version:`) — they are read for the index only, never written.
* **Every published designation parses today**, so the corpus holds no "reported, never
  dropped" case; a handful of older `NBS …` records that the frozen `index-v1` predates
  are indexed by `index-v2`.
* **`--no-prune` wipes the tree** (the fetcher's own behaviour): leave the default.

## Running it

```sh
bundle exec relaton-fetch nist --output /tmp/relaton-data-nist --dry-run
bundle exec relaton-fetch nist --output /tmp/relaton-data-nist
```

`--limit` bounds *sources*, and this dataset has one, so it is not a bounded crawl.
