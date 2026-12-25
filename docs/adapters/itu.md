# ITU (dataset `itu`)

`Relaton::Fetch::Adapters::Itu` populates `relaton/relaton-data-itu` with both
ITU sectors in one flat `data/`, split only by filename prefix, and one
`pubid:itu` `index-v2` for both (about 21,800 records at the 2026-12 census):

* `data/itu-r-*`, `data/report-itu-r-*`, `data/resolution-itu-r-*` — ITU-R
  Recommendations, Reports, Questions, Resolutions and Handbooks, crawled from
  the `/pub` + `/rec` pages ITU still renders server-side;
* `data/itu-t-*` — ITU-T Recommendations, harvested from the `searchRecs` index.

It is a **wrapped** dataset with **no `fetch(source)` to wrap**: the flavor's
`DataFetcher` is driven through its **instance API** — `index_files` (a top-up
only), `fetch_publications`, `fetch_recommendations` on one instance, then
`index.save` and `report_errors`. So the adapter declares **no `sources`**: the
run is one bulk unit, and `fetch` runs the whole sequence. This is the dataset
that made the pipeline need that shape (`Adapter.sources`).

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"itu"` | `relaton-data-itu` |
| `mode` | `:passthrough` | one bulk unit, one fetcher instance |
| `sources` | *(none)* | the instance-API shape: `enumerate` yields one synthetic record for the whole harvest, and `fetch` drives the sequence |
| `pubid_flavor` | `:Itu` | `Pubid::Itu::Identifier` |
| `item_class` | `Relaton::Itu::Item` | the model a record round-trips through |
| `source_url` | `https://www.itu.int/` | the `/pub` + `/rec` pages and the `searchRecs` API |
| `default_prefix` | `"ITU"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | one combined index; there is no `index-v1` |
| `derives_v1` | `false` | see above |
| `prune` | `:none` | see below |
| `positional` | `"MODE"` | `full` or `top_up`; default `full` |

## The crawl it wraps

```ruby
ENV["RELATON_ITU_MODE"] = ARGV[0]          # full | top_up; anything else aborts
guard_report_seed ; guard_resolution_seed  # BEFORE anything is touched
FileUtils.rm_f "index-v2.yaml"
FileUtils.rm_f Dir[DATA_T_GLOB] if full?   # on full, both sectors' files
FileUtils.rm_f Dir[DATA_R_GLOB] if full?
fetcher = Relaton::Itu::DataFetcher.new("data", "yaml")
fetcher.index_files(DATA_R_GLOB)           # top-up only: re-derive the rows of
fetcher.index_files(DATA_T_GLOB)           #   every record the run will skip
fetcher.fetch_publications                 # ITU-R: /pub + /rec
fetcher.fetch_recommendations              # ITU-T: searchRecs
fetcher.index.save
fetcher.report_errors
write_zip ; guard_itut_harvest ; guard_itur_harvest ; guard_enrichment ; stage
```

The two harvests are called directly rather than through `DataFetcher#fetch`,
which is harvest + `index.save` + `report_errors`: called twice it would save the
index twice and report twice (the second report repeating the first's ITU-R
ids). One save and one report at the end also means an id that cannot be
indexed is *named* once, for the whole run. The zip and the staging are the
pipeline's.

Both sectors go through the same pubid guard into the same index, and
`parse_pubid` applies the fetcher's own acceptance test (a parse **and** a
lossless `to_hash` round-trip, the index loader's rule), so the index the
pipeline rebuilds and the one the fetcher writes agree on every record.

## Two modes, one vocabulary

The mode reaches relaton through the **environment**
(`RELATON_ITU_MODE`, `DataFetcher.mode`'s only reader) and arrives as an
**argument**, because the shared crawler workflow has no env input — which is
what lets one workflow file drive two schedules. `prepare` turns the `MODE`
positional into the variable; the wipe decision and the harvest then read the
same reader and cannot disagree. An explicit argument wins over an inherited
environment value; no argument leaves the environment untouched, so
`RELATON_ITU_MODE=top_up relaton-fetch itu` keeps working and the default stays
defined in one place (relaton's). `after_crawl` puts the previous value back.

Anything else is refused by name: a typo (`topup`, `--top-up`) would otherwise
silently run the ~3.5 h full crawl six days a week.

| mode | what it does | cost |
|---|---|---|
| `full` (default) | wipes both sectors' files and re-derives every record — the only run that prunes (a withdrawn edition, or a record whose primary docid changed, lingers forever otherwise) | ~3.5 h (ITU-R ~2 h, ITU-T ~1.6 h) |
| `top_up` | enumerates the same documents but deep-fetches only what the dataset lacks: ITU-R per edition, ITU-T per recommendation family (a new edition changes its siblings' relations) — decided from the enumeration row alone, with no HTTP, so **neither half may be wiped** | ~0.6 h on a quiet day |

A top-up skips files instead of rewriting them, so the index rows of every
record it skips must come from disk: `fetch` calls `index_files` once per sector
first, or a quiet day publishes ~40 rows beside ~21k files.

## The seed guards run before the harvest

Two states a top-up must refuse, because it decides what to fetch with
`File.exist?` on the **new** names and would write every document again beside
its old-named copy — growth, which no collapse guard catches:

* a pre-relaton#110 dataset: `data/itu-r-*` populated and no
  `data/report-itu-r-*` (Reports were filed under the plain sector name);
* a pre-relaton#402 dataset: `data/itu-r-r-*` populated and no
  `data/resolution-itu-r-*` (Resolutions were filed as series R of the
  Recommendations).

Both are `prepare`'s, before anything is touched: the states they reject take
~3.5 h to discover any other way, and by then the duplicates are written and
indexed. Only a full run retires the old names.

## The three verdicts run after it (`validate_corpus`)

Each aborts the run — a non-zero exit fails the workflow's fetch step, which
stages nothing from a failed step — rather than publish a hole or a thin corpus
as a green run:

* **ITU-T collapse** — `searchRecs` answers `json["Data"] || []`, so an API
  drift that still yields HTTP 200 with no populated "Data" harvests zero rows
  and does not raise; an index save would then persist ITU-R-only rows and the
  commit would stage the deletion of every published ITU-T file. Refused when
  fewer than half of the committed `data/itu-t-*` are there.
* **ITU-R collapse, per family** — ITU throttles by path root (503 on `/rec`, a
  302 to `notfound.aspx` on `/pub`) and the harvester rescues per series and
  per family and only logs, so a WAF block yields a partial corpus on an
  otherwise green run; a healthy Recommendation count would mask a Reports crawl
  that lost every series if the families were counted together. Families are
  told apart by filename (both Resolution spellings are one family, or the
  rename would read as a collapse and abort the run that repairs it).
* **ITU-T enrichment** — enrichment (abstract, ISO co-id, status, edition,
  contributors, relations) is best-effort and rescues any failure, so a block
  part-way through degrades records silently while the file count stays whole;
  the ITU publisher contributor is added whenever it succeeds, so at least 90%
  of `data/itu-t-*` must carry `contributor:`. Weak in top-up mode by design.

Baselines are `git ls-files` at HEAD (empty outside a git work tree: a local run,
a spec — nothing published to protect yet). One deliberate addition to the
repository's own guards: an **empty** harvest is refused whatever the baseline,
because a fresh checkout has nothing to compare against and an empty corpus is
never publishable (the ietf rule).

## Running it

```sh
bundle exec relaton-fetch itu --output /tmp/relaton-data-itu --dry-run   # full
bundle exec relaton-fetch itu top_up --output /tmp/relaton-data-itu
bundle exec relaton-fetch itu full --output /tmp/relaton-data-itu
```

`--dry-run` applies the mode, runs the seed guards, deletes nothing, builds no
fetcher and writes nothing: it prints the unit, the prune state and the output
directory.

## Quirks

* **The crawler's `abort` on a second argument** (`secrets.args` set by
  mistake) is not reproduced: the CLI deals words to the declared positionals
  and drops the ones beyond them silently. A wrong *mode* is still refused by
  name.
* **`RELATON_ITU_DELAY`, `RELATON_ITU_R_CONCURRENCY`, `RELATON_ITU_CONCURRENCY`,
  `RELATON_ITU_PACE`** are relaton's own knobs and are not declared here: they
  are read from the environment by the flavor, as before.
