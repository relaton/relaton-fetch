# 3GPP (dataset `3gpp`)

`Relaton::Fetch::Adapters::ThreeGpp` populates `relaton/relaton-data-3gpp` from
the 3GPP bibliography database, one CSV at
`3gpp.org/ftp/Information/Databases/3GPPBibliography.csv`.

It is a **wrapped** dataset (`mode :passthrough`):
`Relaton::ThreeGpp::DataFetcher` does the whole crawl and writes `data/` and the
pubid `index-v2` itself — 88,464 records at the 2026-12 census, the largest
dataset in the fleet, from a single 20 MB document. The adapter declares what the
dataset is, hands the fetcher today's options, and owns the legacy index and the
artifacts around the fetch.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"3gpp"` | `relaton-data-3gpp` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"status-smg-3GPP"` | the catalogue's status table; `--force` names its renewal form |
| `pubid_flavor` | `:Tgpp` | `Pubid::Tgpp::Identifier` (the gem's namespace is `Relaton::ThreeGpp`; the pubid flavor is `Tgpp`) |
| `item_class` | `Relaton::ThreeGpp::Item` | the model a record round-trips through |
| `source_url` | the CSV above | the whole catalogue in one document |
| `default_prefix` | `"3GPP"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:none` | see below |
| `commit_paths` | `"current.yaml"` | see below |
| `positional` | `"force"`, `flag: :force` | the repository's `args: force` is the uniform `--force` under its legacy name; see below |

## The crawl it wraps

```ruby
Relaton::ThreeGpp::DataFetcher.fetch("status-smg-3GPP#{mode}")   # what crawler.rb does today
ThreeGppIndexBuilder.build_index_v1                              # index_builder.rb
```

One `HEAD` for the CSV's `Last-Modified`, then the download. An unchanged CSV
ends the crawl before anything is written: the fetcher compares the header to
`current.yaml` and returns, which is how the repository skips a no-op run. A
changed one is parsed row by row — each row carries a whole record, so an
unchanged row skips the parse and the write behind the digest ledger.

## `--force` is the repository's own `force` input

The repository takes a boolean `force` input and passes it as the **argument**
`force`, which `crawler.rb` turned into the source suffix `-force`. That is the
**renewal**: the fetcher wipes `data/` and the index and rebuilds every document
from the CSV instead of skipping what it already has.

The word still works, and it is now declared rather than accidental:

```ruby
positional "force", desc: "the renewal: the legacy name of --force",
           match: /\Aforce\z/, flag: :force
```

`flag:` is the contract's way of saying "this word is one of the uniform flags
under its legacy name": the CLI maps it onto `ctx.options.force`, so the
pipeline, the report and `#source_for` all read the flag and nothing has to know
the word. `bundle exec relaton-fetch 3gpp force` and `… 3gpp --force` are the
same crawl, and `crawl-report.json` records `force: true` for either.

| command line | what runs |
|---|---|
| `relaton-fetch 3gpp` | the catalogue, `status-smg-3GPP` |
| `relaton-fetch 3gpp force` | the renewal, `status-smg-3GPP-force` |
| `relaton-fetch 3gpp --force` | the renewal |
| `relaton-fetch 3gpp force-everything` | the catalogue — `match:` declares the word's shape, so nothing that only looks like the argument can trigger a renewal that wipes the tree |

Before the cutover the word was **nobody's**: the adapter declared no positional,
`ARGV` was no longer read, and the word was dropped on the floor — the renewal
the repository's `force` input asks for was unreachable, and every dispatch ran
the plain catalogue.

A `--force` crawl is *not* a partial one, so it changes nothing about
`complete?` — this dataset has no option that narrows the catalogue.

### What the caller cannot dispatch

`relaton-data-3gpp`'s workflow is **hand-owned**, not the shared crawler, and it
interpolates its inputs into the fetch command's *arguments*
(`"${cmd[@]}" ${{ inputs.args }}`). Two consequences:

* only a **bare word** can reach the command line — `force` does; any flag the
  shared crawler would pass (`--dry-run`, `--limit`, `--since`) has to be
  written into the workflow's own command line by hand;
* `--dry-run` is therefore **not dispatchable** from the repository's inputs. A
  dry run has to be run by hand (`bundle exec relaton-fetch 3gpp --dry-run
  --output …`), which is the only way to see the source, the prune state and the
  output directory without downloading a 20 MB CSV.

## The legacy index

`index-v1.yaml` is **rebuilt from `data/`**, one row per record keyed on the
record's own `docnumber` — the v1 id, verbatim (`TR 21.905:REL-99/3.0.0`). It has
**no pubid dependency at all**, which is the point: a record whose id pubid
rejects is absent from `index-v2` and still reaches the legacy index a released
consumer reads. `Adapter#legacy_row_id_for` states the mapping once — the printed
designation without the `3GPP ` publisher token, which pubid renders by default
(the flavor's `Docidentifier` opts the token back in for the printed id).

Rows are ordered by id, as the repository's builder orders them, so a re-run
diffs against the published file instead of reshuffling it.

## Quirks

* **Nothing prunes, ever.** `crawler.rb` calls `fetch(source)` with no `prune:`,
  so the fetcher keeps every file it has ever written; only a `--force` renewal
  wipes the tree, and the fetcher does that itself. `prune :none` keeps that and
  keeps the call identical to today's — `prune: true` would ask the fetcher to
  delete a corpus that a no-op crawl (an unchanged CSV) did not rewrite, which is
  every scheduled run between upstream publications.
* **`current.yaml` is the cursor, and nothing staged it.** The fetcher rewrites
  the file in the repository root on every run that downloaded the CSV, and the
  shared workflow stages `data/` and `index*.yaml` and nothing else — so the
  tracked file has been going stale with every crawl. `commit_paths` puts it in
  `.relaton-fetch-stage.txt`, which the workflow can `xargs git add`.
* **The published `index-v2.yaml` carries each row twice.** The fetcher adds rows
  incrementally into a pooled index and only a renewal clears it, so the file has
  accumulated a duplicate of nearly every row (178,448 rows for 89,225 records).
  The pipeline rebuilds the index from `data/` and writes one row per record, so
  the first migrated run halves the file; a consumer's lookup is unaffected
  (either row names the same file).
* **Every published designation parses today**, so the corpus holds no "reported,
  never dropped" case; the path is still covered by the framework's own specs and
  by the wrapped datasets that have one.

## Running it

```sh
bundle exec relaton-fetch 3gpp --output /tmp/relaton-data-3gpp --dry-run
bundle exec relaton-fetch 3gpp --output /tmp/relaton-data-3gpp --force
bundle exec relaton-fetch 3gpp --output /tmp/relaton-data-3gpp force   # the same renewal
```

`--dry-run` runs no source and writes nothing — it prints the source, the prune
state and the output directory. `--limit` bounds *sources*, and this dataset has
one, so it is not a bounded crawl: the underlying `DataFetcher.fetch` has no limit
knob, and truncating `data/` afterwards would publish a deletion.
