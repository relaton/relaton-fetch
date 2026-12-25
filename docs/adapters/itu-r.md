# ITU-R (dataset `itu-r`)

`Relaton::Fetch::Adapters::ItuR` populates `relaton/relaton-data-itu-r` — the
Radiocommunication Sector's Recommendations, Reports and Resolutions — from the
pages ITU renders server-side at `itu.int`.

It is a **wrapped** dataset (`mode :passthrough`), and the fleet's case of a
dataset whose slug is not its flavor name: `Relaton::Itu::DataFetcher` is the ITU
flavor's fetcher and it serves both sectors, so both the model and the pubid
grammar are declared here rather than derived from `itu-r`.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"itu-r"` | `relaton-data-itu-r` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"itu-r"` | **load-bearing**: the fetcher reads it, and `"itu-t"` would harvest the other sector |
| `pubid_flavor` | `:Itu` | `Pubid::Itu::Identifier` (`Relaton::ItuR` does not exist) |
| `item_class` | `Relaton::Itu::Item` | declared for the same reason |
| `source_url` | `https://www.itu.int` | the `/pub` + `/rec` trees it walks |
| `default_prefix` | `"ITU-R"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` — **frozen** | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Itu::DataFetcher.fetch(prune: true)   # what crawler.rb does today
```

ITU decommissioned the RunSearch bulk-enumeration endpoint, so enumeration walks
the `/pub` and `/rec` pages ITU still renders server-side. A full crawl is ~7k
requests and ~4 hours; `RELATON_ITU_MODE=top_up` deep-fetches only the editions
the dataset does not already hold, which is a small fraction of that on a day with
no new publications. The source string is what selects the sector
(`source == "itu-t" ? fetch_recommendations : fetch_publications`), so a typo
here silently crawls ITU-T instead: `sources "itu-r"` is checked by the shared
examples, not decorative.

## The frozen legacy index

`index-v1.yaml` is **frozen**, and this repository is the one case where the
committed v1 is not merely unread but *upstream of* the v2: `gen_index.rb` derives
`index-v2` from it offline, so a re-derivation here would publish a second
writer's idea of a file the released consumers pin. The adapter declares
`derives_v1 false` and the IndexBuilder touches only the index it names.

## Politeness

The pipeline's pacer and governor see none of this crawl — the fetcher paces its
own requests, with the flavor's own `Governor` subclass for the WAF's 503s — which
is the trade a wrapped dataset makes. ITU's WAF trips below a 1 s gap: 0.4 s
produced a 503 on `/rec` mid-run, 1 s did not.

## Quirks

* **`itu-r` and `itu` share a fetcher and nothing else.** `relaton-data-itu` is
  the ITU-T dataset (a `SPECIAL` adapter: an instance API with `full`/`top_up`
  modes, not a `fetch(source)` call), so the two adapters wrap different entry
  points of the same class.
* **A Recommendation, a Report, a Resolution and a Question are different
  identifier types** (`pubid:itu:recommendation`, `…:question`, …) in one index —
  the corpus holds `ITU-R 136/6:` beside `ITU-R P.581-2`.
* **Every published designation parses**, so this corpus has no "reported, never
  dropped" case.
* **Pruning is the fetcher's**: `prune: true`, its own 90% ratio guard,
  `prune_unwritten` off, no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch itu-r --output /tmp/relaton-data-itu-r --dry-run
bundle exec relaton-fetch itu-r --output /tmp/relaton-data-itu-r
```
