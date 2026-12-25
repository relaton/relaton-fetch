# EASC (dataset `easc`)

`Relaton::Fetch::Adapters::Easc` indexes `relaton/relaton-data-easc` — the
Euro-Asian Council for Standardization, Metrology and Certification's register
at mgscatalog.by.

## Index-only

The dataset is **index-only** (`mode :index_only`). Its repository's
`crawler.rb` was `EascFetcher::Indexer.build` over `data/` and nothing else:
the record crawl is the repository's own `exe/easc-fetch`
(`EascFetcher::Scrape` — the MGS portal search, the document page, the
cover-page OCR), which stays in the repository for now. This adapter is the
index half, and it crawls nothing by design: `enumerate` yields nothing, `fetch`
is never called, and nothing under `data/` is written, renamed or deleted.
The run owns the index; the crawl tool owns the records.

```sh
bundle exec relaton-fetch easc --output ../relaton-data-easc   # the index build
cd ../relaton-data-easc && bundle exec ruby exe/easc-fetch     # the crawl, as before
```

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"easc"` | `relaton-data-easc` |
| `mode` | `:index_only` | see above |
| `pubid_flavor` | `:Easc` | `Pubid::Easc::Identifier` |
| `item_class` | `Relaton::Easc::Item` | the model each record is read through |
| `source_url` | `https://mgscatalog.by` | the register the crawl tool reads |
| `default_prefix` | `"EASC"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | `index-v1` is the printed designation |
| `prune` | `:guard` (default) | never reached: an index-only run enumerated nothing |

## The indexes

Both, exactly as the repository's `Indexer` built them, in one pass over
`data/*.yaml`:

* `index-v1.yaml` — the printed designation (`ПМГ 02-2008`, the Cyrillic
  canonical form), zipped;
* `index-v2.yaml` — the structured `Pubid::Easc` identifier the designation
  parses to, zipped, with its release manifest.

A designation the grammar cannot read is left out of `index-v2` and kept in
`index-v1` — warned about and listed in `crawl-report.json`, never dropped.
Every designation in the published corpus parses.

The fixture corpus's rows are pinned against the repository's own published
indexes (`spec/fixtures/easc/published-rows.yml`): the build writes the rows
the repository's indexer wrote.

## Quirks

* `--dry-run` writes nothing at all; `--no-index` writes the run's own record
  (provenance, report) and no index.
* `.relaton-fetch-stage.txt` lists the index artifacts and no record: the
  shared workflow stages `data/` its own way after the crawl tool ran.
