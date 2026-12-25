# PLATEAU (dataset `plateau`)

`Relaton::Fetch::Adapters::Plateau` populates `relaton/relaton-data-plateau` from the
MLIT PLATEAU libraries (handbooks and technical reports) at `mlit.go.jp/plateau`.

It is a **wrapped** dataset with **two sources and one tree** (`mode :passthrough`): the
two libraries are two JSON documents, and `Relaton::Plateau::DataFetcher` writes both
into the same `data/`. The adapter declares what the dataset is, hands the fetcher
today's options, prunes the tree once after both sources, and owns the legacy index.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"plateau"` | `relaton-data-plateau` |
| `mode` | `:passthrough` | two bulk `DataFetcher.fetch` calls |
| `sources` | `"plateau-handbooks", "plateau-technical-reports"` | the two libraries |
| `pubid_flavor` | `:Plateau` | `Pubid::Plateau::Identifier` |
| `item_class` | `Relaton::Plateau::Item` | the model a record round-trips through |
| `source_url` | `https://www.mlit.go.jp/plateau/libraries/` | the two libraries |
| `default_prefix` | `"PLATEAU"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | the pipeline's own 90% guard |
| `prune_unwritten` | `true` | see below |

## The crawl it wraps

```ruby
fetcher = Relaton::Plateau::DataFetcher.new('data', 'yaml')
fetcher.prune = true
fetcher.fetch 'plateau-handbooks'          # what crawler.rb does today
fetcher.fetch 'plateau-technical-reports'
fetcher.prune_unwritten
```

## One tree, so the prune runs once

The repository drives **one** fetcher instance across both sources and calls
`prune_unwritten` once at the end. That is not a style choice: a fetcher told to prune
*per source* would delete every record the sources after it have not written yet — after
the handbooks, the whole technical-report half of the tree reads as unwritten.

That rule is what `prune_unwritten true` declares here. The pipeline deletes what the run
did not write, once, after the last source, behind the `:guard` policy — and each source
is therefore handed `prune: false` (`Context#fetch_opts`), which is the same call the
repository's `fetcher.fetch source` makes with `prune = true` set but never acted on
until the end.

The prune is skipped after a partial crawl (`--limit`, `--since`) and refused when more
than a tenth of the tree would go, exactly as for an `:enumerable` dataset.

## The legacy index

`index-v1` is **derived from the `index-v2` the same run wrote** — never crawled a second
time, so the two published files cannot drift apart — through the plain-string mapping
the repository's own `legacy_latin` performs:

| canonical (what pubid renders) | legacy (`index-v1`) |
|---|---|
| `PLATEAU Handbook #00 第5.0版 本編` | `PLATEAU Handbook #00 5.0 本編` |
| `PLATEAU Handbook #00 第6.0版 本編＋付録` | `PLATEAU Handbook #00 6.0 本編＋付録` |
| `PLATEAU Handbook #01 第1.0版` | `PLATEAU Handbook #01 1.0` |
| `PLATEAU Technical Report #01` | `PLATEAU Technical Report #01 1.0` |

The optional volume label (本編 = main, 本編＋付録 = main + appendix) is **kept**: MLIT
lists edition 5.0 as both, so dropping it would merge two legacy ids. A technical report
gains the edition its canonical form omits. An id that matches neither shape **raises**
rather than leaking canonical Japanese text into the plain-string index; if the corpus
outgrows these shapes, extend the mapping (or freeze the last good `index-v1.*` as a
static snapshot) instead.

Answering `nil` declines when there is no structured index to derive from — deriving from
nothing would replace a published `index-v1.yaml` with `--- []`.

## Quirks

* **The index key is the parsed designation, volume included.** The printed designation
  already says everything the record says (`第5.0版 本編` carries the edition *and* the
  volume), so `index_pubid` needs no override — the opposite of ecma, where the printed id
  is bare. Stripping the volume for an edition-less reference is the *consumer's* search
  concern (pubid makes `volume` strict), not the producer's.
* **Every published designation parses today** (181 records at the 2026-12 census: 57
  plain handbooks, 3 volume-bearing ones, 121 technical reports), so the corpus holds no
  "reported, never dropped" case — and the mapping's refusal branch is unreachable through
  pubid, since the grammar accepts only the four shapes above.
* **The repository's in-process zip is gone**, not ported: the pipeline writes it.

## Running it

```sh
bundle exec relaton-fetch plateau --output /tmp/relaton-data-plateau --dry-run
bundle exec relaton-fetch plateau --output /tmp/relaton-data-plateau
```

`--limit` bounds *sources*, so `--limit 1` crawls the handbooks only — and prunes
nothing, because a partial crawl deletes nothing.
