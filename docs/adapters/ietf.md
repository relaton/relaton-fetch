# IETF (dataset `ietf`)

`Relaton::Fetch::Adapters::Ietf` populates `relaton/relaton-data-ietf` from the
authoritative IETF sources: the RFC Editor's index (the RFCs and the BCP/FYI/STD
sub-series) and the `rsync.ietf.org::bibxml-ids` drafts mirror.

It is a **wrapped** dataset over **three sources** with a curated `static/` tree, and it
carries the fleet's strictest retention guards — because it **empties `data/` before it
crawls**, so a crawl that reaches the network and comes back short would publish a
partial corpus as the whole one (184,515 records + 1 static at the 2026-12 census).

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"ietf"` | `relaton-data-ietf` |
| `mode` | `:passthrough` | three bulk `DataFetcher.fetch` calls |
| `sources` | `"ietf-rfc-entries", "ietf-rfcsubseries", "ietf-internet-drafts"` | the three sources, in the repository's order |
| `pubid_flavor` | `:Ietf` | `Pubid::Ietf::Identifier` |
| `item_class` | `Relaton::Ietf::Item` | the model a record round-trips through |
| `source_url` | `https://www.rfc-editor.org/rfc-index.xml` | the RFC Editor's index |
| `default_prefix` | `"IETF"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:none` | the crawl is a snapshot; `prepare` empties `data/` |
| `extra_options` | `skip_rsync`, `allow_shrink` | the repository's own two flags |

## The crawl it wraps

```ruby
previous = committed_record_count              # git ls-files, before the wipe
sync_drafts                                    # rsync, abort on failure
reset_outputs                                  # rm -rf data, rm index*
SOURCES.each { |s| Relaton::Ietf::DataFetcher.fetch(s) }
index_static_v2 ; write_index_v1
check_yield(previous) ; check_index            # both at 99%
```

`prepare` reads the committed record count, syncs the drafts mirror and empties `data/`.
The count is read from `git ls-files -- data/*.yaml` as the repository's own crawler
reads it — the tree is already empty by the time the guard runs, and only counts are
compared (the committed names are the old upper-cased ones, the produced names
lower-cased, so they must never be matched pairwise). A directory that is not a git
repository (a local run, a spec) answers nothing and the records on disk before the wipe
stand in.

The sync **fails the crawl** when it fails: without the mirror the drafts fetch reads an
empty directory and silently produces no drafts. `--skip-rsync` reuses the mirror already
in the output root (it is ~167k files, so a re-run while debugging should not re-transfer
it) — the `internet-drafts` source globs `bibxml-ids/` relative to the working directory,
so the fetches are made from the output root.

## The two 99% guards

* **`validate_corpus` (the yield guard).** A crawl that produced less than 99% of the
  committed corpus is refused, naming the baseline (`--allow-shrink` lets a real
  withdrawal through; a first crawl into an empty repository has no baseline). An **empty
  corpus is refused whatever the baseline** — the repository's `check_yield` passes a zero
  baseline, and here an empty crawl would replace the published corpus with one.
* **`validate_index` (the index guard).** `check_yield` counts `data/` and nothing else,
  so a crawl whose records all landed but whose index did not would pass it. That
  happened on 2026-09-27: pubid could not load its parser, the fetch logged
  `Not indexing` for every record, and an empty `index-v2` was committed beside a full
  corpus. The run's `records_unindexed` count is refused above 1% of the records, and
  `--allow-shrink` never overrides it — a shrinking corpus can be real, an index that
  does not cover the corpus never is.

## The static tree, and which record wins

`static/` holds hand-written records for documents no upstream source carries any more.
The index is built over `Adapter#index_paths` = **the static records, then the crawled
ones**: the index replaces the row of an equal key, so indexing the static records first
is what makes a crawled record win over its hand-written copy — the rule the
repository's own `index_static_v2` enforces by searching before it adds. `index-v1`
carries the same rule (a static row whose id a crawled record already has is left out).

A static record with **no docidentifier at all raises**: a hand-written record with a bad
id is a mistake to fix now, not upstream drift to tolerate.

The repository's "this static record is now crawled — delete it" warning is not carried:
it needs a search per static record against the freshly built index, which re-reads the
whole 184k-row file.

## The legacy index

`index-v1` is the flat string index keyed on each record's primary docidentifier, built
from `data/` plus `static/`. It needs no pubid — which is the point: it still covers the
corpus when pubid cannot parse. Only the top-level `docidentifier:` block of each record
is read, never the whole record: ~5x faster over 180k files, and a record's free text can
hold a character Psych rejects (a few draft abstracts carry a form feed) while its
identifiers are always plain.

## Running it

```sh
bundle exec relaton-fetch ietf --output /tmp/relaton-data-ietf --dry-run
bundle exec relaton-fetch ietf --output /tmp/relaton-data-ietf --skip-rsync
bundle exec relaton-fetch ietf --output /tmp/relaton-data-ietf --allow-shrink
```

`--dry-run` syncs nothing, empties nothing and writes nothing. `--limit` bounds *sources*:
`--limit 1` crawls the RFC entries only, and the yield guard will refuse the resulting
corpus unless `--allow-shrink` is given too.
