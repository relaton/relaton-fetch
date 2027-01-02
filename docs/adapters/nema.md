# NEMA (dataset `nema`)

`Relaton::Fetch::Adapters::Nema` populates `relaton/relaton-data-nema` from the
NEMA Standards Store (`makeitelectric.store`), which serves the National
Electrical Manufacturers Association's catalogue.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Fetch::Fetchers::Nema`
does the whole crawl and writes `data/` plus `index-v2.yaml` itself.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"nema"` | `relaton-data-nema` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"nema-store"` | **checked, not decorative**: the fetcher raises `ArgumentError` for anything else |
| `pubid_flavor` | `:Nema` | `Pubid::Nema::Identifier` |
| `item_class` | `Relaton::Nema::Item` | the model a record round-trips through |
| `source_url` | `https://commerce.makeitelectric.store/store/products` | the storefront's commerce API |
| `default_prefix` | `"NEMA"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Fetch::Fetchers::Nema.fetch "nema-store", prune: true   # what crawler.rb does today
```

`GET /store/products`, paged 100 at a time with limit/offset, one request a
second, each request carrying the storefront's **publishable** API key (it ships
in the page code and authorises reads of the public catalogue only). A list entry
carries the designation in its subtitle, the title, the publication date and
status, and the variants' page count, file size and format — so one request per
page describes everything, and the whole 927-record corpus is ten requests.

## No legacy index

`relaton-data-nema` was created after the pubid migration: no released relaton
line reads an `index-v1` from it, so `derives_v1` stays `false` and the run
publishes only the structured index.

## Quirks

* **A quarter of the store's designations do not parse.** Of 927 records at the
  2026-12 crawl, 253 print something `Pubid::Nema` cannot read — `NTCIP 1201 v03`,
  multi-mark affirmations, a bare `C136.56-2022`, free text. Those records are
  written to `data/`, left out of `index-v2`, listed in `crawl-report.json`, and
  reported as crawl errors; never dropped.
* **The space form is not the printed form.** The store prints `ANSI NEMA …`,
  which is not an exact `Pubid::Nema` parse (pubid renders `ANSI/NEMA …`), and
  NEMA's `defaultprefix` claims it — which is why `relaton/nema` is registered
  before `relaton/ieee` (IEEE's defaultprefix claims `ANSI <text>`). A routing
  concern, but it is what the designation in `data/` looks like.
* **The store key is public** and read-only; there is no secret to declare, so
  this adapter declares no `positional`.
* **Pruning is the fetcher's**: `prune: true`, its own 90% ratio guard,
  `prune_unwritten` off, no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch nema --output /tmp/relaton-data-nema --dry-run
bundle exec relaton-fetch nema --output /tmp/relaton-data-nema
```
