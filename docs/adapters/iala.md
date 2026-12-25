# IALA (dataset `iala`)

`Relaton::Fetch::Adapters::Iala` indexes `relaton/relaton-data-iala` — the
International Association of Marine Aids to Navigation and Lighthouse
Authorities's catalogue at iala.int.

## Index-only

The dataset is **index-only** (`mode :index_only`). Its repository's
`crawler.rb` was `IalaFetcher::Indexer.build` over `data/` and nothing else:
the record crawl is the repository's own `exe/iala-fetch` (`IalaFetcher::Scrape`
— the product pages, the Technical Documents Catalogue, the PDF cache and the
cover-page OCR, with its `catalogue`, `--no-catalogue` and `--pdfs` modes) and
its `backfill/*` tools, which stay in the repository for now. This adapter is
the index half, and it crawls nothing by design: `enumerate` yields nothing,
`fetch` is never called, and nothing under `data/` is written, renamed or
deleted. The run owns the index; the crawl tool owns the records.

```sh
bundle exec relaton-fetch iala --output ../relaton-data-iala   # the index build
cd ../relaton-data-iala && bundle exec ruby exe/iala-fetch     # the crawl, as before
```

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"iala"` | `relaton-data-iala` |
| `mode` | `:index_only` | see above |
| `pubid_flavor` | `:Iala` | `Pubid::Iala::Identifier` |
| `item_class` | `Relaton::Iala::Item` | the model each record is read through |
| `source_url` | `https://www.iala.int` | the site the crawl tool reads |
| `default_prefix` | `"IALA"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | `index-v1` is the printed designation |
| `prune` | `:guard` (default) | never reached: an index-only run enumerated nothing |

## The indexes

Both, in one pass over `data/*.yaml`, uniformly for works, instances and their
language variants (a record per file, `IALA M0001 Ed 9.0` beside
`IALA M0001 Ed 9.0 (E)`):

* `index-v1.yaml` — the printed designation, zipped;
* `index-v2.yaml` — the structured `Pubid::Iala` identifier, zipped, with its
  release manifest.

A designation the grammar cannot read is left out of `index-v2` and kept in
`index-v1` — warned about and listed, never dropped. Every designation in the
published corpus parses. The fixture corpus's rows are pinned against the
repository's own published indexes (`spec/fixtures/iala/published-rows.yml`).

## Quirks

* `--dry-run` writes nothing at all; `--no-index` writes the run's own record
  and no index.
* `.relaton-fetch-stage.txt` lists the index artifacts and no record.
