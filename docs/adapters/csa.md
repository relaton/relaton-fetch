# CSA (dataset `csa`)

`Relaton::Fetch::Adapters::Csa` owns the index half of a dataset whose records
no source can yet produce: **CSA Group publishes no catalogue a crawler can
read**.

An **`index_only`** dataset (`mode :index_only`): the run is the index build
over `data/`, and the records arrive from a separate tool.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"csa"` | the dataset's slug |
| `mode` | `:index_only` | the crawl is a separate tool |
| `pubid_flavor` | `:Csa` | `Pubid::Csa::Identifier` |
| `item_class` | `Relaton::Csa::Item` | the model a record round-trips through |
| `source_url` | `https://store.csastandards.org/` | the store that answers 403 |
| `default_prefix` | `"CSA"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:none` | an index-only run enumerates nothing, so nothing is an orphan |

## Why there is no producer

Probed 2026-12-27, and the challenge was not bypassed:

* `www.csagroup.org` redirects to `store.csastandards.org`, and the store
  answers every request — the root, the store search, a document page — with
  **`403`** and a Cloudflare JS bot challenge.
* CSA Group has no Crossref member prefix carrying standards, so there is no
  Crossref fallback.

No `relaton-data-csa` repository exists yet, because nothing has written a
record into it. The flavor (`Relaton::Csa`) and its `Bibliography` are in the
`relaton` gem, so a record written by any source is readable at once.
