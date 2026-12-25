# OIML (dataset `oiml`)

`Relaton::Fetch::Adapters::Oiml` indexes `relaton/relaton-data-oiml` — the
International Organization of Legal Metrology's publications at oiml.org.

## Index-only

The dataset is **index-only** (`mode :index_only`). Its repository's
`crawler.rb` was `OimlFetcher::Indexer.build` over `data/` and nothing else:
the record crawl is the repository's own tools — `exe/oiml-fetch`,
`exe/spider_caco3_full`, `exe/patch_from_caco3`, `bin/apply-caco3.rb`,
`bin/reconcile-caco3.rb`, `bin/extract_portfolio.py` and the `backfill/*`
scripts (the portfolio, bulletin, CaCO3 and translation fetchers) — which stay
in the repository for now. This adapter is the index half, and it crawls
nothing by design: `enumerate` yields nothing, `fetch` is never called, and
nothing under `data/` is written, renamed or deleted. The run owns the index;
the crawl tools own the records.

```sh
bundle exec relaton-fetch oiml --output ../relaton-data-oiml   # the index build
cd ../relaton-data-oiml && bundle exec ruby exe/oiml-fetch     # the crawl, as before
```

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"oiml"` | `relaton-data-oiml` |
| `mode` | `:index_only` | see above |
| `pubid_flavor` | `:Oiml` | `Pubid::Oiml::Identifier` |
| `item_class` | `Relaton::Oiml::Item` | the model each record is read through |
| `source_url` | `https://www.oiml.org` | the site the crawl tools read |
| `default_prefix` | `"OIML"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | `index-v1` is the printed designation |
| `prune` | `:guard` (default) | never reached: an index-only run enumerated nothing |

## The indexes

Both, in one pass over `data/*.yaml`, uniformly for works, instances and
translations (a record per file, the English and French variants of a document
each under their own):

* `index-v1.yaml` — the printed designation, zipped;
* `index-v2.yaml` — the structured `Pubid::Oiml` identifier, zipped, with its
  release manifest.

The repository's `Indexer` read each record through the generic
`Relaton::Bib::Item`; this adapter reads them through the flavor model (the
`item_class` default), which reads the whole published corpus (5,646 records at
the time of the port), and indexes the same docidentifier either way — the
fixture corpus pins the rows against the repository's own published indexes
(`spec/fixtures/oiml/published-rows.yml`).

A designation the grammar cannot read is left out of `index-v2` and kept in
`index-v1` — warned about and listed, never dropped. Every designation in the
published corpus parses.

## Quirks

* `--dry-run` writes nothing at all; `--no-index` writes the run's own record
  and no index.
* `.relaton-fetch-stage.txt` lists the index artifacts and no record.
