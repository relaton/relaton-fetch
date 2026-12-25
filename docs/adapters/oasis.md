# OASIS (dataset `oasis`)

`Relaton::Fetch::Adapters::Oasis` populates `relaton/relaton-data-oasis` from
the OASIS Open standards catalogue.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Oasis::DataFetcher`
does the whole crawl and writes `data/` and `index-v2.yaml` itself. The adapter
declares what the dataset is, hands the fetcher today's options, and derives the
legacy index — with a cross-check that is the reason this adapter is more than a
one-line wrap.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"oasis"` | `relaton-data-oasis` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"oasis"` | the fetcher takes no source name; this is the pipeline's name for the catalogue it crawls |
| `pubid_flavor` | `:Oasis` | `Pubid::Oasis::Identifier` keeps a spec's slug verbatim in `original` |
| `item_class` | `Relaton::Oasis::Item` | the model a record round-trips through |
| `source_url` | `https://www.oasis-open.org/standards/` | what the fetcher reads |
| `default_prefix` | `"OASIS"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Oasis::DataFetcher.fetch(prune: true)   # what crawler.rb does today
OasisIndexBuilder.build_index_v1                 # -> #derive_v1_rows here
```

The fetcher drives a browser at the `/standards/` index, parses each `details`
entry, and follows a specification's parts. A transport failure or a browser
error is retried up to four times before it raises.

## The legacy index it derives, and the cross-check

`index-v1.yaml` is rebuilt from the `data/` tree, each row keyed on the
document's primary docidentifier — the string the released client searches for.
Then the `index-v2` the same run wrote is read back and used as the
**authoritative id set**: any indexed designation with no v1 row of its own
fails the crawl.

That is the filename-collision guard. `Core::DataFetcher#output_file` sanitizes a
designation into a path, so two designations can land on one file name, and a
fetcher that overwrites instead of disambiguating leaves the first document gone
from `data/` while the index still promises it. A `data/` walk cannot see that
loss — the file is there, just holding the other document — so the comparison is
what catches it. It names the lost ids and raises `Errors::IndexBuildError`:
publishing a short legacy index over a whole structured one is worse than a red
crawl.

## Politeness

The pipeline's pacer and governor see none of this crawl — the fetcher drives its
own browser — which is the trade a wrapped dataset makes.

## Quirks

* **An OASIS id is a slug, not a number.** `Pubid::Oasis` keeps the specification
  name verbatim (`OASIS csaf-v2.0`, `OASIS XLIFF-2.2-part1`), so every published
  designation parses and this corpus has no "reported, never dropped" case.
* **Five records are a bare spec name with versioned siblings** (`EDXL`, `OData`,
  `OSLC`, `SAML`, `WSS`), which is a consumer-side selection concern and does not
  affect the crawl.
* **Pruning is the fetcher's**, as for every wrapped dataset: `prune: true`, the
  fetcher's own 90% ratio guard, `prune_unwritten` off, no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch oasis --output /tmp/relaton-data-oasis --dry-run
bundle exec relaton-fetch oasis --output /tmp/relaton-data-oasis
```
