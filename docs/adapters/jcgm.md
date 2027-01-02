# JCGM (dataset `jcgm`)

`Relaton::Fetch::Adapters::Jcgm` populates `relaton/relaton-data-jcgm` from the
JCGM meeting proceedings in `metanorma/bipm-data-outcomes`, plus the curated
guide/GUM/VIM records the repository keeps itself.

It is a **wrapped** dataset (`mode :passthrough`) with two record sets and **one**
index — and it is the fleet's dataset whose single index is named `index-v1`.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"jcgm"` | `relaton-data-jcgm` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"bipm-data-outcomes"` | the meeting source the fetcher harvests |
| `pubid_flavor` | `:Jcgm` | `Pubid::Jcgm::Identifier` |
| `item_class` | `Relaton::Jcgm::Item` | the model a record round-trips through |
| `source_url` | `https://github.com/metanorma/bipm-data-outcomes` | the meeting source |
| `default_prefix` | `"JCGM"` | the flavor's prefix |
| `index_name` | `"index-v1"` | see below |
| `derives_v1` | `false` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher; the pipeline deletes nothing itself |

## The crawl it wraps

```ruby
Relaton::Fetch::Fetchers::Jcgm.fetch("bipm-data-outcomes", prune: true)  # the meetings
Dir["static/**/*.{yml,yaml}"].sort.each { |f| fetcher.add_to_index doc["docnumber"], f }
fetcher.index.save
```

`prepare` clones the meeting source into the output root and fails the crawl if the
clone fails: harvesting against a missing checkout writes nothing, the guides become
the whole index, and a corpus one record set short would publish as a complete one.
An existing checkout is left alone — the repository's own `.gitignore` documents a
symlinked one for local development — and a dry run clones nothing. The fetcher
reads its checkout and writes its records relative to the working directory (as the
repository's crawler runs from the repository root), so the call is made from the
output root.

## `index-v1` is the index, not a legacy sibling

This flavor never had a v1/v2 split: `index-v1.yaml` holds the **structured**
`Pubid::Jcgm` rows (`_type: pubid:jcgm:{guide,gum-guide,amendment,corrigendum,meeting}`)
and `Bibliography` downloads `index-v1.zip`. So `index_name "index-v1"` and
`derives_v1 false` — declaring `derives_v1 true` would make the pipeline derive a
legacy index *over its own structured one*.

## The curated static tree

`static/` holds the hand-maintained guide/GUM/VIM records. The repository's own
crawler indexed them through the fetcher's public `add_to_index`, keeping the
"which static files" policy in the data repository while the guides went through
the same guarded, sorted, pubid-backed path the meetings use.

Here that policy is `Adapter#index_paths`: the index is rebuilt from scratch
*after* `after_crawl`, so merging into a pooled index would be undone by the
rebuild — the tree is named where the build reads its paths instead. Both record
sets are keyed the same way (the primary docidentifier, parsed as `Pubid::Jcgm`),
so the index is sorted and serialized exactly as the repository's is.

## Quirks

* **The guides are never staged.** They are committed by hand: the run indexes them
  and writes nothing of theirs, so `.relaton-fetch-stage.txt` names no `static/`
  path.
* **`index-v1.release.json` is the manifest**, because that is the index this
  dataset publishes — the manifest is named after `index_name`, not after "v2".
* **Every published designation parses today** (27 rows: 16 meetings and 11 guides
  at the 2026-12 census), so the corpus holds no "reported, never dropped" case.
* **The repository's `Zip::File` line is gone**, not ported: the pipeline writes the
  zip beside the index. The `rm index-v1.*` before the fetch is gone too — the index
  is rewritten and the zip written from scratch, so no stale archive can raise
  `Zip::EntryExistsError`.

## Running it

```sh
bundle exec relaton-fetch jcgm --output /tmp/relaton-data-jcgm --dry-run
bundle exec relaton-fetch jcgm --output /tmp/relaton-data-jcgm
```

`--dry-run` clones nothing, runs no source and writes nothing. `--limit` bounds
*sources*, and this dataset has one, so it is not a bounded crawl.
