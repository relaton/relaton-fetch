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
prefix `10.4271` and type `standard`.

**No native source exists**, so the Crossref walk stays (checked 2026-12-26 for
the five-native-publisher wave, relaton/relaton#951):

* `https://www.sae.org/robots.txt` disallows `/search/`, and the standards pages
  answer the CAPTCHA above;
* `https://saemobilus.sae.org/standards` is an Angular application whose data
  arrives by XHR behind the same challenge — `https://saemobilus.sae.org/api/standards`
  answers the SPA's own 404 page, and no public JSON endpoint is reachable
  without a session.

The deposit set is also the larger one: **47,788 works of type `standard`**
under `10.4271` against a catalogue that cannot be read at all. The fetcher walks that set with Crossref's
deep-paging cursor (1000 records a request, about 48 requests, one a second),
maps each record with `Relaton::Doi::Parser`, and writes one document per edition
and the pubid `index-v2`.

## The index key it rebuilds

The flavor's fetcher writes `data/` **and** the pubid `index-v2`, and the
pipeline then rebuilds that index over `data/` — so the rebuild has to arrive at
the keys the fetcher wrote. It cannot get there from the printed designations
alone, because **the printed designation is not always the key**: a DOI either
spells an edition date (`10.4271/j3016_202104`) or it does not, and
`DoiCode#reference` — the string the fetcher parses into the key — is the native
code in the first case and `SAE <code>:<year>` in the second, with the record's
**approval year** appended. The printed docidentifier is `DoiCode#printed` in both
cases, so for the second one it says nothing about the year. A rebuild keyed on it
alone drops the year from **36,859 of the 46,878 published rows**.

`#index_pubid` answers the same identifier from the record instead of from the
Crossref work: a second parse, of the printed designation plus the `approved`
date's year (else the `issued` date's). Rebuilding `relaton-data-sae`'s committed
corpus with it reproduces the committed index exactly — 46,878 rows, no row lost,
none added.

Two consequences, both of them the fetcher's own behaviour rather than new ones:

* A designation that cannot take its year (`SAE AE4L-78`, where pubid reads `-78`
  as the number, and 815 others like it) raises, and the IndexBuilder lists the
  record as unindexed and keeps it. The fetcher drops the same row, for the same
  reason: rebuilding the committed corpus reproduces the committed index exactly —
  46,878 rows, none lost, none added — **and its unindexed set exactly**, the same
  816 records.
* Two DOIs that spell one code (`ams-4121j`, `ams4121j`) share a key. The fetcher
  keeps the row of the newest by DOI date, then approval date; the rebuild keeps
  the last one written, in path order. Both answer one row, and today they name
  the same file for every key in the corpus.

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
* **The unparseable-id tolerance is history — for the bare designation.** The
  crawl used to log ~966 designations `Pubid::Sae` could not read (the `CP*`
  collected papers, the one-off codes); current pubid reads every published
  designation bare. What is left is the year: 816 of the 47,694 records carry a
  designation that cannot take its approval year (`AE4L-78`, `AMSHHG101`,
  `ANSIB92.2M`, …). They are written to `data/`, left out of `index-v2`, and
  listed in `crawl-report.json` — reported, never dropped, and omitted from the
  published index too, which is the 46,878 rows the repository carries for
  47,694 files.

## Running it

```sh
bundle exec relaton-fetch sae --output /tmp/relaton-data-sae --dry-run
bundle exec relaton-fetch sae --output /tmp/relaton-data-sae
```
