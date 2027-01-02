# ECMA (dataset `ecma`)

`Relaton::Fetch::Adapters::Ecma` populates `relaton/relaton-data-ecma` from ECMA
International's publications index.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Fetch::Fetchers::Ecma`
does the whole crawl and writes `data/` and `index-v2.yaml` itself. This is the
fleet's worked example of a legacy index **derived from the structured one**
rather than from `data/`.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"ecma"` | `relaton-data-ecma` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"ecma"` | the fetcher takes no source name; its own `SOURCES` (standards, technical reports, mementos) are three sections of one crawl |
| `pubid_flavor` | `:Ecma` | `Pubid::Ecma::Identifier` |
| `item_class` | `Relaton::Ecma::Item` | the model a record round-trips through |
| `source_url` | `https://www.ecma-international.org/publications-and-standards/` | what the fetcher reads |
| `default_prefix` | `"ECMA"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Fetch::Fetchers::Ecma.fetch(prune: true)   # what crawler.rb does today
IndexV1.write                                   # derive_index_v1.rb
```

Three sections of the one site, read with a rotating user agent. A flavor's
`SOURCES` list is its own business — `fetch` takes no source name — so this
dataset declares one bulk source.

## The index key it rebuilds

The flavor's fetcher writes `data/` **and** an `index-v2.yaml`, and the pipeline
then rebuilds that index over `data/` — so the rebuild has to arrive at the keys
the fetcher wrote, not at shorter ones. It cannot get there from the printed
designations alone: **ECMA prints a bare `ECMA-100` on every edition of a
standard, and a bare `ECMA-269` on every volume of it**, keeping the edition in
the record's `edition` field and the volume in the `reference_from` of the
`extent` locality typed `volume`. A rebuild that keys each row on the parse of
its printed id files every edition of one number under a single row — which is
what the first relaton-fetch crawl did: 809 published rows rewritten to 423, with
`data/` intact at 809 files and the API reporting 423 documents.

`#index_pubid` is the fix, and a mirror of the fetcher's own
`Relaton::Fetch::Fetchers::Ecma#index_id`, field for field:

```ruby
def index_pubid(pubid, item)
  pubid.edition = item.edition.content if item.edition
  volume = volume_locality(item)       # the first extent locality typed "volume"
  pubid.volume = volume.reference_from if volume
  pubid
end
```

The two must stay in step: the fetcher's key is the published contract, and the
pipeline's is what a rebuild writes. This adapter's spec asserts the parity
against the fetcher itself, so a change made to one and not the other fails
there, not in a crawl.

## The legacy index it derives — from the structured one

`index-v1.yaml` is **DERIVED, never crawled a second time**: one crawl, one pass,
and the two published files cannot drift apart. The adapter reads the
`index-v2.yaml` the run just wrote back through `Relaton::Index` (so every row
goes through the index's own deserialization checks) and re-keys each row:

```ruby
{ id: pubid.to_s(with_edition: false, with_volume: false),
  ed: pubid.edition, vol: pubid.volume }.compact
```

v1 splits what v2 renders into one string. Both render flags have to be opted out
of — `Pubid::Ecma::Identifier#to_s` includes ` ed<N>`/` vol<N>` **by default**,
because the v2 index keys on a bare `to_s` and needs them to tell edition-bearing
rows apart (without that, 804 rows collapsed to 421 and a crawl silently dropped
383 of them). `.compact` is load-bearing: v1 omits an absent `ed`/`vol` entirely
rather than storing a nil, and without it all 64 memento rows change shape.

**The derivation declines when there is no v2 index to derive from** (an empty
corpus), which is the one case where writing would be destructive rather than
useless: saving an empty index would replace a published `index-v1.yaml` with
`--- []`. The IndexBuilder writes nothing and leaves the committed copy alone.

## Politeness

The pipeline's pacer and governor see none of this crawl — the fetcher uses its
own `Core::HttpAgent` — which is the trade a wrapped dataset makes.

## Quirks

* **The printed pubid is bare, so the key cannot come from it alone**: 745 of the
  809 published rows carry an edition and 4 carry a volume, none of which the
  printed designation says — see *The index key it rebuilds*.
* **Two ids can sanitize to one file name**, and this fetcher disambiguates
  (`unique_output_file`) rather than overwriting, so no cross-check is needed here
  — unlike OASIS.
* **Pruning is the fetcher's**: `prune: true`, its own 90% ratio guard,
  `prune_unwritten` off, no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch ecma --output /tmp/relaton-data-ecma --dry-run
bundle exec relaton-fetch ecma --output /tmp/relaton-data-ecma
```
