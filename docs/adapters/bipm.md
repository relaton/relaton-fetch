# BIPM (dataset `bipm`)

`Relaton::Fetch::Adapters::Bipm` populates `relaton/relaton-data-bipm` from three
sibling checkouts of the BIPM's publications: the committee documents and meetings
of the CGPM, the CIPM, the consultative committees and the JCRB
(`metanorma/bipm-data-outcomes`), the SI Brochure (`metanorma/bipm-si-brochure`)
and the Metrologia journal's raw JATS data (`relaton/rawdata-bipm-metrologia`,
**private**). About 7,920 records at the 2026-12 census, plus one curated record
under `static/`.

It is a **wrapped** dataset with **three sources and one tree**: ONE
`Relaton::Bipm::DataFetcher` instance writes all three into one **nested** `data/`
(`data/<committee>/meeting/[<type>/]…`, `data/metrologia-*.yaml`,
`data/si-brochure.yaml`), which is kept between crawls. The adapter therefore
declares **no `sources`** — the pipeline's instance-API shape — and its `fetch`
runs the three fetches on one instance.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"bipm"` | `relaton-data-bipm` |
| `mode` | `:passthrough` | one bulk unit: three `fetch(source)` calls on one instance |
| `sources` | *(none)* | the instance-API shape (itu's) — see above |
| `pubid_flavor` | `:Bipm` | `Pubid::Bipm::Identifier` |
| `item_class` | `Relaton::Bipm::Item` | the model a record round-trips through |
| `default_prefix` | `"BIPM"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | the legacy bespoke index, see below |
| `prune` | `:guard` | the repository's own 90% ratio guard |
| `prune_unwritten` | `true` | one tree, pruned once after all three sources |
| `positional` | `RELATON_CI_PAT`, `secret: true`, shaped as a GitHub PAT | the private clone |
| `commit_paths` | *(none)* | the crawler writes no cursor: the checkouts are gitignored inputs |

## The crawl it wraps

```ruby
pat = ARGV.shift                                     # RELATON_CI_PAT
git clone https://github.com/metanorma/bipm-data-outcomes bipm-data-outcomes
git clone https://github.com/metanorma/bipm-si-brochure bipm-si-brochure
git clone -b 2023-04-23 https://#{pat}@github.com/relaton/rawdata-bipm-metrologia rawdata-bipm-metrologia
# rewrite bipm-si-brochure/metanorma.yml (inline the collection entries)
# bundle update ; bundle exec ruby build_rxl_only.rb      # in the clone, RXL only
fetcher = Relaton::Bipm::DataFetcher.new('data', 'yaml')
fetcher.fetch 'bipm-data-outcomes'
fetcher.fetch 'bipm-si-brochure'
fetcher.fetch 'rawdata-bipm-metrologia'
BipmIndexBuilder.add_static_to_index_v2 fetcher
fetcher.index.save
fetcher.prune_unwritten
BipmIndexBuilder.build_index_v1
```

The `rm index-*` before the fetch is **not** kept: a bare `index*` glob deleted
the `index_builder.rb` source out from under the next run (a bug the repository
itself hit), and the pipeline rewrites the index files it publishes from
scratch.

## `prepare`: clones, then the brochure build

* Each checkout is cloned only when the output root does not already hold it
  (the crawler's `unless Dir.exist?`, which is why a local rerun works). A
  checkout already there is used as it is — built included.
* The **Metrologia** clone is the private one: the `RELATON_CI_PAT` positional
  travels in the clone URL and is `secret: true`, so `ctx.mask` replaces it with
  `***` in every log line, annotation and report — git's own output included
  (the crawler's `label:`). It is branch-pinned to `2023-04-23`. The positional
  is **not** `required:` (a checkout already present needs no token); a missing
  or non-PAT word fails the private clone by name before anything is cloned.
* The **SI Brochure** site build runs only for a clone this run made: the
  `metanorma.yml` collection entries are expanded to their child `.adoc` files
  (the collection render path bypasses the RXL-only patch and needs the
  presentation XML an RXL-only build does not write), the workaround script is
  written and `bundle update` + `build_rxl_only.rb` run in the clone through
  `Context#run_subprocess` (unbundled — the clone carries its own Gemfile, with
  the metanorma PDF toolchain this gem must never resolve). Only RXL is
  consumed downstream (`SiBrochureParser` reads `_site/documents/**/*.rxl`); a
  full-format build blows past GitHub Actions' 6h job limit
  (metanorma/metanorma-cli#418).

## `fetch`: one instance, three fetches

```ruby
fetcher = Relaton::Bipm::DataFetcher.new("data", "yaml")   # from the output root
%w[bipm-data-outcomes bipm-si-brochure rawdata-bipm-metrologia].each { fetcher.fetch(_1) }
fetcher.index.save
```

One instance is the point: it tracks every file the three parsers processed,
which is the ledger the prune reads. The explicit `index.save` is the crawler's
last save; the static rows are the pipeline's now (below).

## The prune: the fetcher's ledger, not mtimes

The core fetcher skips a **byte-identical write** and keeps the file
(`force_write`), so on a no-op crawl every unchanged record keeps its old
mtime. The pipeline's default `prune_unwritten` rule — "older than the run is
stale" — would read the whole tree as stale, refuse, and a crawl that really
did retire one document would never prune it.

So the adapter answers `Adapter#written_paths(ctx)` from the fetcher's own
ledger (`fetcher.files`: every path the three parsers processed, a
byte-identical record included), and `prune_unwritten` deletes what is outside
it — behind the `:guard` policy (more than 10% of the tree without `--force`
is refused), with a `tombstones.yaml` entry per deletion, and only after a
complete run. The pipeline prunes once, after all three sources, so no source
sees another's records as unwritten.

## The index: `index-v2`

The key of a record is its **docnumber** whenever `Pubid::Bipm` reads it, and
the parsed primary docidentifier otherwise:

* committee documents and meetings carry the same string as `docnumber` and
  as their first primary docidentifier (`DataOutcomesParser#add_to_index` keys
  on the docnumber);
* Metrologia records carry no `docnumber` at all and are keyed on their
  printed designation (`Metrologia 1 1 1`);
* the SI Brochure is the one record that owns **two** rows: `SiBrochureParser`
  indexes once per language file it reads, so its merged `data/si-brochure.yaml`
  answers to both `BIPM SI Brochure 9e v3.01 (2019/2024, E)` and `BIPM SI
  Brochure sur le SI 9e v3.01 (2019/2024, F)` (`Adapter#index_aliases`).
  Every other record is one row per document: the `fr` and combined "en / fr"
  docidentifiers are deliberately left out, exactly as the crawl leaves them.

The curated tree (`static/**/*.yaml`, one CIPM MRA interpretation document) is
merged by `Adapter#index_paths`, **after** the crawled records — the crawler
appended it after the three fetches so it wins an equal key.

## The legacy index: `index-v1`

The bespoke `{group, type, number, year}` hash index, rebuilt over every record
under `data/` and `static/` with the retained `Relaton::Bipm::Id` parser (in
this process — it is relaton's parser, not pubid v1's, so nothing collides).
The candidates tried per record, in the repository's order: the first
docidentifier, then every BIPM docidentifier and the docnumber, each also
without a leading `BIPM `. The first the grammar accepts keys the row; a record
none of them reads — the curated `CIPM/2005-06(REV)` document — is skipped with
a warning and stays in `data/` and `index-v2` (the repository's own rule).

## Quirks

* **`data/` is nested.** BIPM is the first dataset whose records live in
  subdirectories (`data/cipm/meeting/decision/…`); the store, the index paths
  and the prune all recurse.
* **The three checkouts are the crawler's inputs, not its output.** They are
  gitignored in the repository and nothing stages them.
* **`report_errors` runs once per source** inside the flavor's own `fetch`,
  exactly as the crawler calls it.
* **Nothing is written outside `data/`, the two indexes and the run's own
  artifacts** — the pipeline's promise; the crawler's `si_brochure_to_bipm.rb`
  and friends are local helpers it never runs.

## Running it

```sh
bundle exec relaton-fetch bipm --output /tmp/relaton-data-bipm --dry-run
bundle exec relaton-fetch bipm "ghp_…" --output /tmp/relaton-data-bipm
```

Without the `RELATON_CI_PAT` argument the crawl runs only when
`rawdata-bipm-metrologia/` is already in the output root.
