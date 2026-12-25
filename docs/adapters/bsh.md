# BSH (dataset `bsh`)

`Relaton::Fetch::Adapters::Bsh` populates `relaton/relaton-data-bsh` from the
Bundesamt für Seeschifffahrt und Hydrographie's nautical publications: **ten
hand-curated files** under `data/` — nine edition records
(`data/<bsh-nr>-<slug>.yaml`, keyed `BSH <bsh-nr>`) and the BSH-Nr. series
inventory (`data/series.yaml`) — and one `index-v2`.

There is **no crawl**: the records were authored by hand from public bsh.de
catalogue pages, the repository carries no `crawler.rb` and no fetch tool, and
it has no Cimas crawler mapping. The adapter declares `crawl false` — neither
`prepare` nor `enumerate` nor `after_crawl` runs — and the run is the
`index-v2` build over what `data/` already holds.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"bsh"` | `relaton-data-bsh` |
| `mode` | `:index_only` | no record crawl |
| `crawl` | `false` | no crawl at all: the run is the index build |
| `pubid_flavor` | `:Bsh` | `Pubid::Bsh::Identifier` (`BSH 20001` → `{_type: pubid:bsh:publication, number: "20001"}`) |
| `item_class` | `Relaton::Bsh::Item` | the model a record round-trips through |
| `default_prefix` | `"BSH"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the pubid index (`Relaton::Bsh::INDEXFILE`) |
| `derives_v1` | `false` | the repository publishes no legacy `index-v1` |
| `prune` | `:none` | nothing is ever deleted |

## The index

`index-v2.yaml` is rebuilt from scratch over the record files: one row per
edition, keyed on the parsed printed designation (`pubid:bsh:publication`,
number = the BSH-Nr.), exactly the rows the repository published
(`spec/fixtures/bsh/published-index-v2.yml`, pinned verbatim).

**The series inventory is not a record.** `data/series.yaml` is a plain YAML
inventory of the BSH-Nr. scheme (`series: [{bsh_nr:, title:, …}]`) — not a
Relaton record of any model, and the published index has never carried a row
for it. `Adapter#index_paths` names the records the index is built over: every
file under `data/` except `series.yaml`. It is therefore neither indexed nor
listed in the report's `unindexed` list, and the run leaves it untouched.

## Quirks

* **The records carry a BSH extension** (`bsh_nr`, `ext`, `provenance`), which
  `Relaton::Bsh::Item` round-trips; the records are YAML the repository
  committed, and the run never rewrites them (an index-only run writes nothing
  under `data/`).
* **No `index-v1`:** the dataset postdates the pubid migration, and nothing
  reads a legacy index.
* **The pipeline replaces no workflow.** With no crawler and no Cimas mapping,
  the adapter is what the repository can switch its index step to; until it
  does, nothing changes in the repository.

## Running it

```sh
bundle exec relaton-fetch bsh --output /tmp/relaton-data-bsh
```
