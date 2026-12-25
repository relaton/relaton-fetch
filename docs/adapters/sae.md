# SAE (dataset `sae`)

`Relaton::Fetch::Adapters::Sae` populates `relaton/relaton-data-sae` from SAE
International's Crossref deposits.

It is a **wrapped** dataset (`mode :passthrough`):
`Relaton::Sae::DataFetcher` does the whole crawl and writes `data/` plus the
pubid `index-v2` itself.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"sae"` | `relaton-data-sae` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"sae-crossref"` | **checked, not decorative**: the fetcher raises `ArgumentError` for anything else |
| `pubid_flavor` | `:Sae` | `Pubid::Sae::Identifier` |
| `item_class` | `Relaton::Sae::Item` | the model a record round-trips through |
| `source_url` | `https://api.crossref.org/prefixes/10.4271/works` | the deposit set the fetcher walks |
| `default_prefix` | `"SAE"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Sae::DataFetcher.fetch "sae-crossref", prune: true   # what crawler.rb does today
```

sae.org answers a script with a CAPTCHA, and Crossref's text search does not find
a standard by its identifier, but SAE deposits each edition with a DOI under
prefix `10.4271` and type `standard`. The fetcher walks that set with Crossref's
deep-paging cursor (1000 records a request, about 48 requests, one a second),
maps each record with `Relaton::Doi::Parser`, and writes one document per edition
and the pubid `index-v2`.

## The fleet's only data repository on a released relaton

Every other `relaton-data-*` repository pins `relaton` to git `main`;
`relaton-data-sae` pins the **released** gem (`~> 3.1`, with `pubid ~> 2.0,
>= 2.0.9`). The adapter therefore uses only the API that release has — the class
method `fetch(source, prune:, output:, format:)` and the `SOURCES` check behind
it — and nothing from a main-only change. `--force` and `--limit` stop at the
pipeline: no flavor fetcher takes either, and in this mode `--limit` bounds the
*sources*.

## No legacy index

`relaton-data-sae` publishes **no `index-v1`**: the repository postdates the
pubid migration, so no released relaton line reads one from it and `derives_v1`
stays `false`.

## Quirks

* **The index wipe is gone.** `crawler.rb` removes `index-v*.{yaml,zip}` before a
  crawl (its glob is narrow on purpose: `index*` also matched a Ruby source
  beside it). The pipeline rebuilds `index-v2.yaml` from `data/`, so there is no
  stale index to delete.
* **`data/` is kept, not removed.** `prune: true` deletes the files this run did
  not write (withdrawn editions), but only when the run wrote at least 90% of the
  existing corpus — so a crawl that stops early leaves `data/` as it was, where an
  `rm -rf data` would commit and publish a mass deletion.
* **The unparseable-id tolerance is history.** The crawl used to log ~966
  designations `Pubid::Sae` could not read (the `CP*` collected papers, the
  one-off codes); current pubid reads every published designation, so the
  47,694-record corpus indexes completely. Should a designation stop parsing
  again, it is written to `data/`, left out of `index-v2`, and listed in
  `crawl-report.json` — reported, never dropped.

## Running it

```sh
bundle exec relaton-fetch sae --output /tmp/relaton-data-sae --dry-run
bundle exec relaton-fetch sae --output /tmp/relaton-data-sae
```
