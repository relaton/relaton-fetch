# IANA (dataset `iana`)

`Relaton::Fetch::Adapters::Iana` populates `relaton/relaton-data-iana` from the IANA
registries, read out of the `ietf-tools/iana-registries` mirror.

It is a **wrapped** dataset over a cloned source (`mode :passthrough`):
`Relaton::Fetch::Fetchers::Iana` reads every registry XML under `iana-registries/`, writes
`data/` and the pubid `index-v2` itself, and **aliases** a registry that carries no
record of its own onto the file of the registry that holds its records. The adapter
declares what the dataset is, clones the source, and owns both indexes' extra rules.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"iana"` | `relaton-data-iana` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"iana"` | the fetcher takes no source name (`fetch(_source = nil)` — it reads the checkout) |
| `pubid_flavor` | `:Iana` | `Pubid::Iana::Identifier` |
| `item_class` | `Relaton::Iana::Item` | the model a record round-trips through |
| `source_url` | `https://github.com/ietf-tools/iana-registries` | the registry mirror |
| `default_prefix` | `"IANA"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:none` | see below |

## The crawl it wraps

```ruby
FileUtils.rm_rf "data"
Relaton::Fetch::Fetchers::Iana.fetch      # what crawler.rb does today
IanaIndexBuilder.build_index_v1       # index_builder.rb
```

`prepare` clones the mirror into the output root and **fails the crawl if the clone
fails**, rather than fetching against a missing or stale checkout: `data/` and the
reference index would come out short *together*, so the cross-check below would pass
and publish the truncated result. An existing checkout is left alone — that is what
makes a local rerun safe, since a bare re-clone over one exits 128. `data/` is then
emptied, because the crawl is a snapshot of the mirror.

The index wipe in `crawler.rb` is gone by design (the pipeline rebuilds both indexes),
and with it the bare `index*` glob that would have taken the repository's own
`index_builder.rb` with it — the repository's `spec/crawler_sources_spec.rb` exists to
guard that glob, and the guard is no longer needed.

## The legacy index, and the cross-check

`index-v1` is keyed on the **registry slug** (`rpki/signed-objects`): the record's own
`docnumber`, read without a model, exactly as the repository's `IanaIndexBuilder` reads
it — so the legacy index depends on neither pubid nor the flavor's data model. IANA ids
carry no document number, so the slug *is* the id, and `Adapter#legacy_row_id_for`
states the mapping once: pubid's `number`, and its `sub_registry` after a `/`.

A `data/` walk sees one docnumber per file, but the fetcher files several registries
onto one file, so the index the fetch just wrote is the authoritative id set:

* an **alias** — a slug the data tree carries only through another document's file — is
  appended, so a released-v2 consumer resolves either spelling to the same document;
* a reference id that names a data file the crawl did not produce is an id **lost** to
  the crawl, and that raises `IndexBuildError` naming it. The alternative is a legacy
  index quietly one registry short, which nothing downstream notices.

## The alias rows, in the structured index too

A registry element with no `<record>` children never becomes a document
(relaton-iana#8, #9): when a record-bearing document of the same registry id exists, the
fetcher files the record-less slug as an *alias* onto that document's file
(`rpki-signed-objects` → `data/rpki-signed-objects.yaml`, whose own record is
`rpki/signed-objects`).

An alias is not a record, so a rebuild from `data/` alone would drop it. `after_crawl`
snapshots the index the fetcher wrote, and `Adapter#index_aliases` files those ids again
for the record that owns the file — the same hook `wmo` uses for a report that answers
to two series spellings.

**The rows' paths are made relative before they are used.** The fetcher is handed an
**absolute** `output:` (`Context#fetch_opts` names `<root>/data`) and files it into every
row verbatim, so the index it writes on a real crawl reads
`:file: /home/runner/work/relaton-data-iana/relaton-data-iana/data/rpki-signed-objects.yaml`.
Joining that to the output root again doubled the path and failed the crawl with
`Errno::ENOENT` (run 51791141060) — so `#fetched_rows` strips the root from every row
exactly as `#data_rows` does with the paths it walks, and the cross-check compares
repository-relative paths on both sides. The published index is relative either way: the
pipeline rebuilds `index-v2` from `data/`, and `IndexBuilder` writes `file` relative to
the repository root.

## Quirks

* **`prune :none`.** `crawler.rb` calls `fetch` with no `prune:` and empties `data/`
  itself, so the fetcher keeps every file it writes; declaring `:none` keeps the call
  identical to today's.
* **The `RELATON_CI_PAT` the workflow passes is dead** — `crawler.rb` comments the read
  out — so no `positional` is declared for it and nothing masks it.
* **Every published designation parses today** (2,617 records at the 2026-12 census), so
  the corpus holds no "reported, never dropped" case.

## Running it

```sh
bundle exec relaton-fetch iana --output /tmp/relaton-data-iana --dry-run
bundle exec relaton-fetch iana --output /tmp/relaton-data-iana
```

`--dry-run` clones nothing, deletes nothing, runs no source and writes nothing.
