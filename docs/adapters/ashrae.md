# ASHRAE (dataset `ashrae`)

`Relaton::Fetch::Adapters::Ashrae` owns the index half of a dataset whose
records no source can yet produce: **ASHRAE publishes no catalogue a crawler can
read**.

An **`index_only`** dataset (`mode :index_only`): the run is the index build
over `data/`, and the records arrive from a separate tool.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"ashrae"` | the dataset's slug |
| `mode` | `:index_only` | the crawl is a separate tool |
| `pubid_flavor` | `:Ashrae` | `Pubid::Ashrae::Identifier` |
| `item_class` | `Relaton::Ashrae::Item` | the model a record round-trips through |
| `source_url` | `https://www.ashrae.org/standards-research--technology/standards` | the page that answers 403 |
| `default_prefix` | `"ASHRAE"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:none` | an index-only run enumerates nothing, so nothing is an orphan |

## Why there is no producer

All probed 2026-12-27, and the challenge was not bypassed:

* `www.ashrae.org` answers every request — the standards index, the guidelines
  page, `sitemap.xml`, a document page — with **`403`** and a Cloudflare JS bot
  challenge; `standards.ashrae.org` and `technologyportal.ashrae.org` answer the
  same.
* ASHRAE's Crossref prefix `10.63044` holds journal and conference papers and
  **no** work of type `standard`, so there is no Crossref fallback.

No `relaton-data-ashrae` repository exists yet, because nothing has written a
record into it. The flavor (`Relaton::Ashrae`) and its `Bibliography` are in the
`relaton` gem, so a record written by any source is readable at once.
