# API (dataset `api`)

`Relaton::Fetch::Adapters::Api` builds `relaton/relaton-data-api`'s index over
the records the repository holds.

An **`index_only`** dataset — the run is the index build over `data/`, and the
record crawl is a separate tool, as EASC's, GOST's, IALA's and OIML's are.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"api"` | `relaton-data-api` |
| `mode` | `:index_only` | no crawl: API has no readable catalogue |
| `pubid_flavor` | `:Api` | `Pubid::Api::Identifier` |
| `item_class` | `Relaton::Api::Item` | the model a record round-trips through |
| `source_url` | `https://www.apiwebstore.org/` | the storefront the records name |
| `default_prefix` | `"API"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:none` | an index-only run enumerates nothing by design |

## Why there is no crawl

All probes 2026-12-26:

| probe | answer |
|---|---|
| `https://ecommerce-prod-apim.azure-api.net/catalog/standards/0606` | `401 Access denied due to missing subscription key` — the store's product data is Azure APIM behind a subscription key the public site's React bundle carries (`Ocp-Apim-Subscription-Key`); a credential read out of a bundle is not an open endpoint |
| `https://www.apiwebstore.org/standards/0606` | a React application that renders no product data server-side — the fields arrive by XHR |
| `https://www.apiwebstore.org/-/media/project/api/webstore/sitemap/sitemap.xml` | 405 URLs: 261 `/standards/<code>`, 34 `/datasheets/<code>?edition=N`, 100 `/statisticsreports/` — numbered by a **store code** (`0606`), not by a public designation, so a crawl reads no designation, title or date |
| Crossref | no API member or prefix; API deposits no DOIs |
| BSI reseller (relaton-data-bsi `data/`) | ~1.2k unindexed API rows — a second-hand source; seeding `relaton-data-api` from them is a proposal (relaton/relaton#951), not implemented here |

## Where records come from

Records are written by whatever can read them: the BSI reseller seeding above,
or a future API endpoint (an allowlisted APIM key would open the catalogue).
The fixture corpus (`spec/fixtures/api/records`) is four records built with the
flavor's own model, since no producer exists to write them yet: `API SPEC 5L`,
`API RP 14C`, `API TR 1142`, `API STD 650`.
