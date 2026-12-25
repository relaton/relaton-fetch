# GOST (dataset `gost`)

`Relaton::Fetch::Adapters::Gost` indexes `relaton/relaton-data-gost` — Russia's
national standards catalogue on gost.ru.

## Index-only

The dataset is **index-only** (`mode :index_only`). Its repository's
`crawler.rb` was `GostFetcher::Indexer.build` over `data/` and nothing else:
the record crawl is the repository's own `exe/gost-fetch`
(`GostFetcher::Scrape` — the KSM catalogue, the document page, the cover-page
OCR), which stays in the repository for now. This adapter is the index half,
and it crawls nothing by design: `enumerate` yields nothing, `fetch` is never
called, and nothing under `data/` is written, renamed or deleted. The run owns
the index; the crawl tool owns the records.

```sh
bundle exec relaton-fetch gost --output ../relaton-data-gost   # the index build
cd ../relaton-data-gost && bundle exec ruby exe/gost-fetch     # the crawl, as before
```

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"gost"` | `relaton-data-gost` |
| `mode` | `:index_only` | see above |
| `pubid_flavor` | `:Gost` | `Pubid::Gost::Identifier` |
| `item_class` | `Relaton::Gost::Item` | the model each record is read through |
| `source_url` | `https://www.gost.ru/portal/gost/home/standarts/catalognational` | the catalogue the crawl tool reads |
| `default_prefix` | `"GOST"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | `index-v1` is the printed designation |
| `prune` | `:guard` (default) | never reached: an index-only run enumerated nothing |

## The indexes

Both, in one pass over `data/*.yaml`:

* `index-v1.yaml` — the printed designation (`GOST 1.0-2015`), zipped;
* `index-v2.yaml` — the structured `Pubid::Gost` identifier, zipped, with its
  release manifest.

A designation the grammar cannot read is left out of `index-v2` and kept in
`index-v1` — warned about and listed, never dropped. Every designation in the
published corpus parses.

## The rows the repository's indexer lost

One deliberate difference from the repository's `Indexer`, which parsed
`item.id` — the dash-joined form, `GOST-R-34.12-2015` — back into a designation
with a regex (`-` → space, then the year dash re-inserted). The transform fails
on a part number: `GOST-10222-3-2009` became `GOST 10222 3 2009`, which the
grammar rejects, so the published `index-v2` lacks about a tenth of the corpus
(4,604 of 42,112 rows at the time of the port) while `index-v1` has them.

This adapter parses the record's **printed designation** (`GOST 10222-3-2009`),
which is exactly what the transform was reconstructing: every row the published
index has is reproduced identically (the fixture corpus pins them against
`spec/fixtures/gost/published-rows.yml`), and the rows it lost come back. The
spec names the part-numbered case.

## Quirks

* `--dry-run` writes nothing at all; `--no-index` writes the run's own record
  and no index.
* `.relaton-fetch-stage.txt` lists the index artifacts and no record.
