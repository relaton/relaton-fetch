# ids (dataset `ids`)

`Relaton::Fetch::Adapters::Ids` populates `relaton/relaton-data-ids` with the
Internet-Drafts — the IETF flavor's drafts dataset, split out of `relaton-data-ietf`
because of its size (174,260 records at the 2026-12 census, from the same
`bibxml-ids` mirror).

It is a **wrapped** dataset over one source (`mode :passthrough`), and the fleet's
clearest case of a **frozen legacy index**.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"ids"` | `relaton-data-ids` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"ietf-internet-drafts"` | the drafts source |
| `pubid_flavor` | `:Ietf` | `Pubid::Ietf::Identifier` (the flavor is IETF) |
| `item_class` | `Relaton::Ietf::Item` | the model a record round-trips through |
| `source_url` | `https://rsync.ietf.org/bibxml-ids/` | the drafts mirror |
| `default_prefix` | `"IETF"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | see below |
| `prune` | `:none` | the crawl is a snapshot; `prepare` empties `data/` |
| `extra_options` | `skip_rsync` | see below |

## The crawl it wraps

```ruby
system("rsync -avcizxL rsync.ietf.org::bibxml-ids ./bibxml-ids")
FileUtils.rm Dir.glob("index*") ; FileUtils.rm_rf "data"
Relaton::Ietf::DataFetcher.fetch "ietf-internet-drafts"
```

`prepare` syncs the drafts mirror and empties `data/` — and **fails the crawl when the
sync fails**: without the mirror the drafts fetch reads an empty directory and silently
produces no drafts. The sync is the same `Adapters::Ietf::BibxmlMirror` the `ietf`
dataset uses (it is the flavor's mirror, not one dataset's). The fetcher globs
`bibxml-ids/` relative to the working directory, so the fetch is made from the output
root.

`--skip-rsync` (the repository's own flag on the `ietf` dataset, declared here too)
reuses a mirror already in the output root: it is ~167k files, so a local re-run — and
every spec — must be able to start from one in place.

## The frozen legacy index

`index-v1.yaml` is committed and **frozen**: 171,632 rows against a corpus of 174,260,
last written in 2026-11, and a released consumer pins that file. So `derives_v1` stays
false and the pipeline leaves it alone.

The repository's `crawler.rb` wipes `index*` before the fetch, which deleted that
committed file out of the working tree every run; it never reached git because the shared
workflow's shell glob stages only the files that exist. The wipe is not ported: only the
index the adapter declares is rewritten.

## Quirks

* **The dataset slug is not the flavor.** `ids` is the IETF flavor's drafts dataset;
  `pubid_flavor` and `item_class` are the IETF flavor's, and the dataset slug is `ids`
  because that is the repository's name.
* **Every published designation parses today**, so the corpus holds no "reported, never
  dropped" case. The record's printed designation can differ from its file name by a
  dash (`draft--pale-email-00` in `data/draft-pale-email-00.yaml`): the fetch writes the
  name, not the designation.

## Running it

```sh
bundle exec relaton-fetch ids --output /tmp/relaton-data-ids --dry-run
bundle exec relaton-fetch ids --output /tmp/relaton-data-ids --skip-rsync
```

`--limit` bounds *sources*, and this dataset has one, so it is not a bounded crawl.
