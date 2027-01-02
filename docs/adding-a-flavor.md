# Adding a flavor

Adding a dataset to `relaton-fetch` is five small steps; none of them touches
the pipeline, the CLI or the IndexBuilder. If you find yourself editing
`adapter.rb`, `cli.rb`, `index_builder.rb` or anything under `lib/relaton-fetch/`
that is not `adapters.rb` or a file under `adapters/`, stop: something is
missing from the contract, and the fix belongs in this document's contract
first (see CLAUDE.md, OCP).

## 1. `lib/relaton-fetch/adapters/<flavor>.rb`

The adapter declares its dataset and implements `enumerate` (and usually
`fetch`):

```ruby
# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Cie < Adapter
        dataset "cie"                 # the relaton-data-cie repository
        pubid_flavor :Cie             # the Pubid::Cie::Identifier that parses its ids
        display "CIE"
        source_url "https://cie.co.at/"
        default_prefix "CIE"
        index_name "index-v2"

        def enumerate(ctx)            # -> Enumerable<Record>
          Client.new(ctx.http).rows     # the catalogue walk
        end

        def fetch(record, ctx)        # -> Document
          page = ctx.http.get(record.url)
          Document.new(item: Scraper.parse_page(page.body), fetched_at: Date.today,
                       source_url: record.url)
        end
      end
    end
  end
end
```

### Declarations

| declaration | default | what it says |
|---|---|---|
| `dataset "cen"` | — | the `relaton-data-<slug>` repository. Required. `/\A[a-z0-9-]+\z/` |
| `repo_slug "rawdata-bipm-metrologia"` | `[]` | a repository this adapter populates whose name is **not** `relaton-data-<dataset>`: the shared workflow derives its dataset from the repository name, and that word must resolve to the adapter. Must be dataset-shaped and must not be another adapter's dataset slug |
| `mode :enumerable` | `:enumerable` | `:enumerable`, `:passthrough` or `:index_only` (below) |
| `crawl true` | `true` | `false`: no crawl at all, only `build_index` (and nothing when there is no `index_name`) |
| `pubid_flavor :CenCenelec` | nil | the `Pubid::<Flavor>::Identifier` that parses the ids. Optional — a dataset with no identifiers declares none |
| `pubid_class ::Pubid::Identifier` | the flavor's | the Pubid Identifier class **directly**, for a dataset whose index rows mix flavors and so publish under the base class (niso); override `parse_pubid` to pick the grammar per designation |
| `item_class Relaton::Cen::Item` | `Relaton::<Camelized dataset>::Item` | the model `validate` round-trips through |
| `display "CEN"` | nil | the name `relaton-fetch list` shows |
| `source_url "https://…"` | nil | the upstream the crawler reads |
| `default_prefix "CEN"` | nil | the docidentifier type of a record's primary docidentifier |
| `index_name "index-v2"` | nil | the published index's base name. Optional: nil → no index built |
| `derives_v1 false` | `false` | also build the legacy string-id `index-v1` (never on a repo whose v1 is frozen) |
| `prune :guard` | `:guard` | `:guard` (refuse > 10% deletion without `--force`), `:always`, `:none` |
| `prune_unwritten false` | `false` | passthrough's prune: delete `data/` files this run did not write |
| `skip_unchanged_index false` | `false` | a crawl that changed nothing leaves the committed index as it is — when, and only when, the pipeline can prove that index still covers the corpus (nothing written/pruned/failed, the yaml's files exactly the indexed records, a release manifest that agrees on the row count). Declare it where a flavor fetcher short-circuits an unchanged source (iso's `Last-Modified`) and the rebuild costs minutes. `--force` and `relaton-fetch index <DATASET>` rebuild regardless |
| `tombstones true` | `true` | write a `tombstones.yaml` entry for a pruned document |
| `delay 1.2` | nil | the crawl's default `--delay` in seconds, for a host that throttles the pipeline's 0.5 s |
| `sources "a", "b"` | `[]` | a passthrough dataset's sources; a Hash entry gives one its own output subdirectory. **No sources** is the instance-API shape: the flavor fetcher is driven through several methods on one instance (itu), `enumerate` yields one synthetic record for the whole crawl, and the adapter implements `fetch` itself |
| `positional "TOKEN", secret: true` | — | a positional argv argument, in order; `secret: true` masks it everywhere; `required: true` refuses to start without it; `match:` declares the value's shape — a word that does not match is passed over to the next declared argument (an optional one the workflow may omit), and is never mapped (a `required` one then stays missing); `flag: :force` declares the word a repository's legacy name for a uniform flag (see below) |
| `commit_paths "last_modified.txt"` | `[]` | extra files to list in `.relaton-fetch-stage.txt` |
| `extra_options({ "committee" => "…" })` | `{}` | the adapter's own CLI flags (a description, or `{ type:, desc:, default: }`) |
| `spec_only true` | `false` | hidden from `relaton-fetch list` unless `--all` |

### Steps to override

| step | default |
|---|---|
| `prepare(ctx)` | nothing — open a session, clone an input repo, read a rows cache |
| `enumerate(ctx)` | `:enumerable`: raise `NotImplementedError`; `:passthrough`: one synthetic Record per `sources` entry — or ONE for the whole bulk crawl when it declares none; `:index_only`: `[]` |
| `fetch(record, ctx)` | `:enumerable`: wrap `record.raw[:item]`; `:passthrough`: you implement it (call the flavor's `DataFetcher.fetch(source, **ctx.fetch_opts)`). Answering **`nil`** in `:enumerable` skips the record — counted as skipped, never as a failure, nothing written (evs's non-publication pages) |
| `validate(doc, ctx)` | round-trip through `item_class`, check the row's designation is among the docidentifiers, parse the primary docidentifier with `pubid_flavor` (a parse miss is warned, not rejected) |
| `validate_corpus(ctx)` | nothing — passthrough's whole-corpus check (abort on an empty/shrunken corpus; jis and xsf refuse to publish an empty one, ietf refuses a corpus below 99% of the committed count and refuses an empty one whatever the baseline) |
| `validate_index(ctx)` | nothing — the index the run just built, against the corpus. Runs after `build_index` when one was built, and refuses to publish an index that does not cover the records: ietf refuses when the run's own `records_unindexed` count is over 1% of the corpus (the 2026-09-27 failure: an empty `index-v2` committed beside a full one). Not overridable by `--allow-shrink` — a shrinking corpus can be real, an index that covers nothing never is |
| `complete?(ctx)` | `ctx.complete?` — false under `--limit`/`--since`. Whether the run's enumeration saw the whole catalogue: the precondition for pruning and for `prune_unwritten`. Override it where the adapter's **own** option bounds the crawl (cen's `--committee`, gb's `--types`), or where the run's own mode sees only part of the catalogue (eu's `updates`), so a restricted run never reaches the prune step — the guard would otherwise refuse it with a message that invites `--force`, which for a restricted crawl deletes most of the corpus |
| `parse_pubid(printed)` | the declared pubid class's own `parse` — override it where a dataset's designations span grammars (niso), or where a parse into **another** flavor's identifier must be refused for the structured index (bsi's co-published ISO/IEC/CEN rows: raise, and the callers report it — the record stays, `index-v1` keeps it) |
| `written_paths(ctx)` | nil — the file system's answer for `prune_unwritten` (a record older than the run is stale). Override it where the flavor fetcher **skips a byte-identical write** and keeps the old file (the core `DataFetcher#force_write`; bipm answers the fetcher's own ledger of processed paths): otherwise every unchanged record reads as stale, the guard refuses, and a crawl that retired one document never prunes it. Answer absolute paths inside the output root |
| `file_name_for(doc)` | slug of the printed id, CEN-style (`en-285-2015-plus-a1-2021`) |
| `before_write(doc, ctx)` | the document unchanged |
| `after_crawl(ctx)` | nothing — close a session, merge a static tree, stage a cursor file |
| `index_paths(ctx)` | `ctx.store.paths` — the records the index is built over, in the order they are indexed. Override it where the dataset publishes a **curated static tree** beside its crawled records (jcgm's `static/**`, nist's two dataset-level records, ietf's records for documents no source carries): the index is rebuilt from scratch *after* `after_crawl`, so merging such a tree into a pooled index would be undone by the rebuild. Order is load-bearing where a static and a crawled record can name one document — `add_or_update` replaces the row of an equal key, so the record that must win is indexed last |
| `index_pubid(pubid, item)` | `pubid` unchanged — **the index key of a record whose printed id omits a component the record carries.** The default is right while the printed designation says everything the record says; override it where it does not, and rebuild the key the flavor's own fetcher builds: ecma copies the `edition` field and the `volume` locality's `reference_from` onto the parsed identifier, sae re-parses the designation with the approval year appended (`SAE <code>:<year>`, as `DoiCode#reference` does), eu copies the ELI type subtype (`subtype`) off the record's own `type: ELI` docidentifier — the flavor's parser keys on the ELI parse, and the subtype is not identity, so the printed designation never carries it. A `:passthrough` dataset's flavor fetcher writes its own index — mirror *that* key exactly, or the pipeline's rebuild files several records under one row and publishes the corpus short of itself |
| `index_aliases(item)` | `[]` — the extra identifier keys a stored record is indexed under. Declare it where a record answers to more than one spelling (wmo indexes a GAW report under its `WMO/TD-No.` alias too), or where the published index carries a **second shape of one designation** (iec: the row a consolidated edition parsed to before pubid derived the `consolidates` edge; evs: the row an implicitly adopted IEC standard parsed to before pubid derived `implicit_adoption`; omg: the catalog's own spelling of a version, read off the record's `This Document:` link). Each alias is an already-parsed Pubid identifier, and one that will not parse is dropped by the adapter, never by the build. An alias row is **appended** to the file beside its record's own row, never added through the index: `Relaton::Index` keys a row on the designation's rendered string, so an alias that renders the same designation as its primary — which is what a second shape of one id is — would replace it. A `:passthrough` dataset whose flavor fetcher computes alias rows of its own (iana: a record-less registry filed onto the record-bearing document's file) snapshots the fetcher's index in `after_crawl` and answers them here — the rebuild from `data/` cannot derive them, because an alias is not a record |
| `legacy_row_id_for(printed)` | the printed designation itself — the `index-v1` row id a record derives to. Override it where the dataset's legacy rows **decompose** the reference (w3c), so a spec reads the published file back through the adapter instead of re-deriving its shape |
| `derive_v1_rows(ctx)` | `[primary docid, file]` of each record in `data/` (no pubid dependency; a record the YAML parser rejects is **skipped and listed**, never fatal); **`nil` declines** — no `index-v1` is written and a committed one is left untouched, which is what a dataset that derives v1 from something the run may not have produced wants (ecma) |

### The three modes

* **`:enumerable`** — record at a time. `enumerate` yields `Record`s,
  `fetch` returns a `Document`; the pipeline validates, names and stores each.
* **`:passthrough`** — bulk. Declare `sources "a", "b"`; `enumerate` yields one
  synthetic `Record` per source (raw: `{"source" => "a", "output_subdir" => nil}`);
  `fetch` calls the flavor's bulk fetcher:

  ```ruby
  class Cie < Adapter
    dataset "cie"
    mode :passthrough
    sources "cie"
    pubid_flavor :Cie
    item_class Relaton::Cie::Item
    index_name "index-v2"

    def fetch(record, ctx)
      # relaton lazy-loads a flavor's fetcher: its processor requires the file
      # inside `fetch_data`. Requiring it here keeps `relaton-fetch list` from
      # loading ten crawlers to read ten declarations.
      require "relaton/cie/data_fetcher"

      Relaton::Fetch::Fetchers::Cie.fetch(record.raw["source"], **ctx.fetch_opts)
    end

    def validate_corpus(ctx)
      raise Errors::ValidationError.new("empty corpus", field: :corpus) if ctx.store.paths.empty?
    end
  end
  ```
  The fetcher writes `data/` itself; the pipeline counts what landed from the
  filesystem (a `data/` snapshot before and after each source), so one source
  may write thousands of files or one.

  `ctx.fetch_opts` is what `Relaton::Fetch::Fetchers::Core.fetch` actually takes —
  `{ prune:, output:, format: "yaml" }`, with `output:` the **`data/`
  directory** (the fetcher writes `<output>/<file>.yaml`) — plus the adapter's
  `extra_options` for a flavor fetcher that takes more of its own. A source that
  declares its own subdirectory passes it: `ctx.fetch_opts(record.raw["output_subdir"])`.
  `--force` and `--limit` are deliberately not in there: no flavor fetcher takes
  either (an unknown keyword raises), and `--limit` bounds the *sources* in this
  mode — a bounded crawl must never be faked by truncating `data/`.

  Two consequences worth knowing before you wrap a flavor:

  * **`--dry-run` runs no source.** A passthrough source writes its whole tree
    itself and no flavor fetcher has a dry-run of its own, so the pipeline logs
    the source, the prune state and the output directory and stops. That log
    line is the pre-flight a data repository's workflow verification reads.
  * **Pruning belongs to whoever deletes.** `prune: true` makes the flavor's
    fetcher delete what the run did not write (behind its own ratio guard).
    Leave `prune_unwritten` off unless the fetcher does *not* prune, or the same
    file is deleted twice.
  * **A dataset whose sources share one tree prunes once, after the last source.**
    Declare `prune_unwritten true` for it (plateau): the pipeline then deletes what
    the run did not write, once, after every source has run, and hands each source
    `prune: false` — a fetcher told to prune *per source* would delete every record
    the sources after it have not written yet. The repository's own crawler says the
    same thing by driving one fetcher instance and calling `prune_unwritten` at the
    end. A repository whose `crawler.rb` calls `fetch(source)`
    with **no** `prune:` declares `prune :none` — that is what makes the context
    default `--no-prune`, so the fetcher is handed the call it gets today
    (3gpp: a no-op crawl writes nothing, and a fetcher asked to prune would
    delete the whole corpus behind its own guard).
  A path a source writes that the shared workflow must stage beyond `data/`
  goes in `commit_paths`, or `ctx.stage(path)` in `after_crawl`.
  A passthrough dataset whose flavor fetcher exposes **no `fetch(source)`**
  declares **no `sources`** and drives one fetcher instance through its harvest
  instead (itu):

  ```ruby
  class Itu < Adapter
    dataset "itu"
    mode :passthrough          # no sources: one bulk unit, the whole harvest
    positional "MODE", desc: "full or top_up"

    def fetch(_record, ctx)
      require "relaton/itu/data_fetcher"

      Dir.chdir(ctx.output_dir) do
        fetcher = Relaton::Itu::DataFetcher.new("data", "yaml")
        fetcher.index_files("data/itu-r-*.yaml") unless full?
        fetcher.fetch_publications
        fetcher.fetch_recommendations
        fetcher.index.save
        fetcher.report_errors
      end
    end
  end
  ```

  `enumerate` yields one synthetic record named after the dataset, the pipeline
  logs it and counts what the sequence wrote from the `data/` snapshot around
  it, and the adapter's spec includes `include_context "an instance-API source"`
  (the harvest methods are stood in at the fetcher instance's boundary, the
  `new` is real). `Registry.validate!` requires such an adapter to implement
  `fetch` itself — a passthrough adapter with no sources and the default
  `fetch` is a declaration that forgot them.

* **`:index_only`** — no crawl: the run is the index build over `data/`
  (EASC, GOST, IALA, OIML — the crawl is a separate tool). `crawl false` goes
  one step further: neither `prepare`, `enumerate` nor `after_crawl` runs at
  all (IHO's tri-index, BSH's ten hand-curated records).

  A **raw-data** source is not a Relaton dataset at all — no `pubid_flavor`,
  no `item_class` (there is no `Relaton::<Flavor>` to ask), no `index_name`:
  `mode :passthrough` with **no sources**, one bulk unit in `fetch`
  (`bipm-metrologia`). Its shared groups are chosen by those declarations —
  `it_behaves_like "a relaton-fetch adapter"` and `"a relaton-fetch crawl
  pipeline"` dispatch to the raw-data contract, which asserts the three
  declarations are absent and that the run writes the extracted files under
  `data/` and no index artifact.

  A legacy index a **child process** writes in a shape this process cannot
  deserialize (iho's pubid-v1 `index-v2`) is published with
  `IndexBuilder#publish(yaml_path, count:)`, which writes its zip and release
  manifest in the same shape as the adapter's own index.

### Porting a repository's own fetcher

A dataset whose repository carries a self-contained fetcher (`adobe`, `omg`,
`wmo`, `evs`, `gb`, `cen`, `bsi`) becomes an `:enumerable` adapter: the fetcher's modules move
under `Relaton::Fetch::Adapters::<Name>`, its catalogue walk becomes `enumerate`,
its per-document build becomes `fetch`, and the store, the pacing, the pruning
and both indexes become the pipeline's. Two rules keep a port a port:

* **The adapter file is still one file plus one `autoload` line.** A ported
  fetcher's own modules live in a directory beside it
  (`lib/relaton-fetch/adapters/adobe/docid.rb`) and are loaded from `autoload`
  lines *inside the adapter's file* — the immediate parent namespace's file, as
  everywhere else in this gem. `spec/relaton-fetch/registry_spec.rb` checks the
  adapter files (the `*.rb` beside the directory), not the ported modules.
* **A catalogue entry that is not a document is skipped, not failed.** `fetch`
  answers `nil` for it (evs: a newsletter issue or a committee registration the
  shop lists beside its publications); the pipeline counts it as skipped and
  writes nothing. A record that *should* have been a document and could not be
  read is a failure instead — `UpstreamChanged` for a page whose shape is gone.
* **Behaviour is preserved, not reinvented.** The file names the published
  corpus is keyed on (`file_name_for`), the index key of a record
  (`index_pubid`), the legacy-index rows (`derive_v1_rows`,
  `legacy_row_id_for`), the alias rows (`index_aliases`), and whether the crawl
  deletes at all (`prune :none` for a repository whose producer never does) all
  come from the repository's own code. Where the pipeline cannot express one of
  them, the seam is added to the contract in the same change — never worked
  around in the adapter.

### Deriving the legacy index

`derives_v1 true` makes the run publish `index-v1.yaml` beside the structured
index, from the rows {Adapter#derive_v1_rows} answers. Three shapes cover the
fleet, and the base class carries the shared halves:

```ruby
# 1. rebuilt from data/ — one row per record's own printed designation
def derive_v1_rows(ctx)
  complete_v1_rows(ctx)      # refuses a record whose id cannot be read
end

# 2. cross-checked against the index the run just wrote (oasis: two designations
#    can collide on one file name, and the data/ walk cannot see the loss)
def derive_v1_rows(ctx)
  rows = super
  shadowed = structured_index_rows(ctx).map { |row| row[:id].to_s } - rows.map(&:first)
  raise Errors::IndexBuildError, "…" unless shadowed.empty?
  rows
end

# 3. derived from the structured index itself (ecma), declining when there is none
def derive_v1_rows(ctx)
  rows = structured_index_rows(ctx)
  return nil if rows.empty?

  rows.map { |row| [legacy_row_id(row[:id]), row[:file]] }
end
```

* `complete_v1_rows(ctx)` is the `data/` walk with the completeness guard: a
  record whose primary docidentifier cannot be read raises instead of dropping
  out of the index, because a legacy index quietly one record short is the
  divergence behind metanorma/metanorma-pdfa#95.
* The **default** `derive_v1_rows` skips a record it cannot read — a YAML file
  the parser rejects (a raw control character in a title) — with a warning and
  an `unindexed` entry in the report, and derives the rest: one unreadable
  record must not turn a finished crawl into a fatal index build
  (relaton-data-evs, run 51732703156). `complete_v1_rows` keeps the refusal
  above for the datasets that want it.
* `structured_index_rows(ctx)` reads back the `index-v2` the run just wrote,
  through `Relaton::Index`, and closes the pool entry again.
* A dataset whose published index is **named** `index-v1` (jcgm — a flavor that
  never had a v1/v2 split) declares `index_name "index-v1"` and leaves
  `derives_v1 false`: the file holds structured pubid rows, every run rewrites it,
  and there is no legacy sibling. Declaring `derives_v1 true` there would derive a
  legacy index over the dataset's own structured one.
* Answering `nil` **declines**: nothing is written and a committed `index-v1.yaml`
  is left untouched. A dataset that must fail instead refuses the corpus in
  `validate_corpus` (jis) or raises here (ogc, etsi).

### Secrets and positionals

Four datasets read positional argv (ieee and bipm take a PAT, iso a source
name then a token, iec a mode then two secrets). Declare them, in order:

```ruby
positional "MODE", desc: "latest (query from the change cursor) or all (rebuild)"
positional "HAPI_KEY", desc: "…", secret: true, required: true
positional "HAPI_SECRET", desc: "…", secret: true, required: true
```

`ctx.positional("MODE")` reads the value. A `secret: true` value is replaced
by `***` in every log line, annotation and report the context writes
(`ctx.mask`); it never appears in `crawl-report.json`. A `required: true`
argument the crawl was started without fails the command before anything runs.

The shared workflow passes `secrets.args` as **one** space-separated string, so
the CLI splits each trailing word on whitespace before dealing it to the
declared positionals in order: `relaton-fetch iec "latest KEY SECRET"` and
`relaton-fetch iec latest KEY SECRET` are the same crawl.

`match:` declares the **shape** of a value, and the words are dealt out in
order to the first declared argument that accepts one:

```ruby
positional "SOURCE", match: /\Aiso-open-data(?:-all)?\z/   # optional: the workflow omits it
positional "GITHUB_TOKEN", secret: true
```

A word that does not match a shaped argument is passed over to the next one, so
iso's scheduled run — `args` empty, the token the only word — never reads the
token as its source name. A word that matches nobody is never mapped, so a
`required` shaped argument stays missing: ieee's `abort unless
token.match?(TOKEN)` is a declaration, not an adapter's `ARGV` soup. Give a
mode you validate yourself (itu's `full|top_up`, eu's `full|updates`) **no**
shape — a typo must be refused by name, not silently dropped into a default.

Where the flavor's fetcher reads a secret from the environment (iec's OAuth
credential, iso's error-reporting token), the adapter applies it in `prepare`
and puts the previous value back in `after_crawl`.

#### A legacy word for a uniform flag: `flag:`

A repository whose workflow passes its own word as an **argument** (`args: force`,
which its `crawler.rb` read off `ARGV`) has that flag under its old spelling.
Declare the word *and* the flag it stands for:

```ruby
positional "force", desc: "the renewal: the legacy name of --force",
           match: /\Aforce\z/, flag: :force
```

The CLI maps it onto the uniform flag — `ctx.options.force` is true, the report
records the flag, and nothing downstream has to know the word. Give it a
`match:` too: a word that merely looks like the argument must never trigger what
the flag does (3gpp's `--force` wipes the tree and rebuilds it).

### A pubid-v1 derivation

A dataset whose legacy `index-v1` rows need **pubid v1** cannot load it
in-process (its constants collide with the v2 ones already loaded):

```ruby
def derive_v1_rows(ctx)
  ctx.run_subprocess("bundle exec ruby derive_v1.rb", gemfile: "Gemfile.legacy")
  YAML.safe_load_file(ctx.stage_path("index-v1-rows.yaml"))
end
```

`run_subprocess` runs under `Bundler.with_unbundled_env` with `BUNDLE_GEMFILE`
pointing at the child Gemfile (iho carries a second Gemfile for exactly this).

The child that carries the pubid-v1 dependency set stays in the **data
repository**, and the adapter declares its name — this gem must never load pubid
v1, not even in a spec. Two consequences a spec has to plan for:

* the child is stood in for by a **real process** the spec writes into the output
  root, reproducing what the repository's script publishes for the fixture corpus
  (`ccsds` copies the pinned `spec/fixtures/ccsds/index-v1.yaml` into place), so the
  subprocess path, the working directory and the read-back all run for real;
* the legacy row ids **cannot be derived in-process**, so the shared example's
  `expected_legacy_row_ids` is answered from the pinned published rows instead of
  through `#legacy_row_id_for` (override the helper inside the
  `it_behaves_like "a relaton-fetch crawl pipeline"` block, after the group is
  included, and say why).

## 2. One `autoload` line in `lib/relaton-fetch/adapters.rb`

```ruby
module Adapters
  autoload :Reference, "relaton-fetch/adapters/reference"
  autoload :Cie, "relaton-fetch/adapters/cie"       # <- the one line
end
```

The Registry reads these constants: an adapter is registered because its line
is here. `spec/relaton-fetch/registry_spec.rb` fails if a file under
`adapters/` has no line.

**An adapter whose flavor the installed `relaton` gem does not carry does not
stop the other datasets.** The adapter file requires `relaton/<flavor>` and names
the flavor's model at load time, so on a relaton release that predates the
flavor, loading it raises `LoadError`. A crawl loads only the adapter of its own
dataset, so only the crawl of that dataset fails, with that error. `list` reads
every adapter: the Registry warns
(`adapter <Name> unavailable: cannot load such file -- relaton/<flavor> —
skipped; it needs a relaton release that carries its flavor (this relaton is
<version>)`) and leaves that adapter out of the list. Declare the adapter as
always, and raise the `relaton` floor in `relaton-fetch.gemspec` to the first
release that carries its flavor.

## 3. A spec with the shared examples

`spec/adapters/<flavor>_spec.rb`. Both groups decide their own contents from the
adapter's mode, so an `:enumerable` adapter and a `:passthrough` one include the
same two lines and get the contract that applies to each.

An `:enumerable` adapter:

```ruby
RSpec.describe Relaton::Fetch::Adapters::Cen do
  it_behaves_like "a relaton-fetch adapter" do
    let(:adapter_class) { described_class }
    let(:ctx) { build_context(adapter, extra: { fixture: fixture_path }) }
    let(:fetchable_records) { adapter.enumerate(ctx).select { ... } }
  end

  it_behaves_like "a relaton-fetch crawl pipeline" do
    let(:crawl_options) { { extra: { fixture: fixture_path } } }
    let(:written_ids) { [ ... ] }
    let(:failing_id) { ... }
    let(:unparseable_id) { ... }
    let(:since_date) { Date.new(2020, 1, 1) }
    let(:ids_since) { [ ... ] }
  end
end
```

A `:passthrough` adapter has no per-record `fetch` to round-trip and no file
name of its own, so its half of the contract is the call it makes and what lands
in the repository. It names the flavor fetcher it wraps, and the corpus is the
published corpus's own records under `spec/fixtures/<dataset>/records/`:

```ruby
require "relaton/cie/data_fetcher"        # the fetcher, loaded the way #fetch loads it

RSpec.describe Relaton::Fetch::Adapters::Cie do
  include_context "a passthrough source"  # for the spec's own examples

  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Cie::DataFetcher }
  let(:written_ids) { %w[CIE 210:2014 ...] }   # every fixture record's printed id
  let(:unparseable_id) { "CIE PO05 Pages 224-229" }  # or nil, when the corpus has none
  let(:refuses_empty_corpus) { false }     # true when validate_corpus aborts
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"
end
```

An `:index_only` adapter includes the same two lines and seeds `data/` from
the published corpus before the run (the group does that itself):

```ruby
RSpec.describe Relaton::Fetch::Adapters::Easc do
  let(:fixture_dir)    { File.expand_path("../fixtures/easc/records", __dir__) }
  let(:written_ids)    { %w[ПМГ 02-2008 …] }   # every fixture record's printed id
  let(:unparseable_id) { nil }                   # or the one the grammar cannot read

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"
end
```

The index-only half asserts that `data/` is left exactly as the crawl tool left
it, that the run writes the index (and its legacy sibling) with its zip and
manifest, provenance and the report, stages no record, prunes nothing whatever
the policy, and — when `spec/fixtures/<dataset>/published-rows.yml` is present —
that the rows written for the fixture records are the rows the repository's own
indexer published.

A dataset that declares `skip_unchanged_index true` gets a third group from the
same two lines: `a relaton-fetch crawl that skips an unchanged index` crawls
twice — the fixture corpus, then the same source answering nothing — and holds
the run to skipping the rebuild (and to writing its report and stage list
anyway), to rebuilding when the corpus no longer matches the committed index or
the manifest disagrees with it, and to rebuilding under `--force`.

The `a passthrough source` context stands in for the upstream **at the flavor
fetcher's boundary**: it answers `Relaton::<Flavor>::DataFetcher.fetch` from the
fixture corpus and writes real records into the directory the call names, and it
records the calls — which source string reached the fetcher, with which options.
Nothing of this gem's is doubled; the adapter, the context, the store and the
index builder all run for real. A flavor's crawl itself is not reachable from a
spec (CIE drives a browser at a Cloudflare-fronted host), and the call is what a
wrapped adapter *is*.

A raw-data adapter declares no identifiers, model or index, and the same two
`it_behaves_like` lines dispatch to the raw-data contract instead (it asserts
the absence of `pubid_flavor`, `item_class` and `index_name`, one synthetic
record for the bulk unit, the extracted files under `data/`, and no index
artifact). Its spec declares `let(:written_files)` and `let(:written_count)`.

The shared examples are the contract; in both modes they assert the
declarations and, for the pipeline, every output file — the records, the index
with its zip and manifest, provenance, the report, the stage list — `--dry-run`,
`--no-index`, the frozen-or-derived `index-v1`, and that nothing is written
outside the output directory. The `:enumerable` half adds `--limit`, `--resume`,
`--skip-existing`, `--force`, `--since`, the prune guard and tombstones; the
`:passthrough` half adds what reaches the fetcher (`--no-prune`) and the
empty-corpus refusal. Run `bundle exec rspec` with `LANG=C.UTF-8`.

## 4. `docs/adapters/<flavor>.md`

One page per real adapter: the upstream, how enumeration partitions it, its
declarations and options, its known quirks (see `docs/adapters/reference.md`).

## 5. The data repository and relaton/support

* Create `relaton/relaton-data-<flavor>` (relaton/support's
  `docs/new-repo-checklist.md` for the team grants), with `data/` and the
  Cimas-synced workflows. The crawl step is the shared `crawler.yml` whose
  fetch command is `bundle exec relaton-fetch <flavor>`; the gem, not the
  workflow, owns provenance, tombstones, the report, the index zip and the
  release manifest (docs/data-repo-contract.md).
* Add the row to relaton/support `data-index/configs.yml` (`repo`, `display`,
  `branch`, `pubid_flavor`) so the Pages site brands the repo, and the cimas
  entry so the workflow is synced.

## Checklist

- [ ] `lib/relaton-fetch/adapters/<flavor>.rb` with `dataset` + `enumerate` (+ `fetch`)
- [ ] one `autoload` line in `lib/relaton-fetch/adapters.rb`
- [ ] `positional …, secret: true` for every secret the crawl reads
- [ ] `index_name` and `pubid_flavor` declared (or deliberately absent)
- [ ] `derives_v1` left false where a committed `index-v1` is frozen
- [ ] `skip_unchanged_index true` where the fetcher short-circuits an unchanged source and the rebuild is expensive
- [ ] `spec/adapters/<flavor>_spec.rb` with both shared examples + fixture corpus
- [ ] `docs/adapters/<flavor>.md`
- [ ] `relaton-data-<flavor>` repo, `relaton/support` `configs.yml` row and cimas entry
- [ ] `bundle exec rspec` and `bundle exec relaton-fetch check <flavor>` green

## Worked example: CEN

CEN/CENELEC's catalogue is an Oracle APEX portal
(`standards.cencenelec.eu`, application 205 page 105). Its shape dictates the
adapter:

* **Enumeration is a search form.** A search returns at most 1000 rows and
  says so when it truncates (`"Your search returned more than 1000 rows. Only
  the first 1000 are displayed."`). A truncating scope is split with another
  facet of the same search form and re-queried:

  1. the committee — `TC_CODE_LIST`, one query per committee option;
  2. the deliverable type — `HEAD_LIST` (CWA, EN, HD, TR, TS) — for the
     committees whose whole result truncates;
  3. the printed-reference prefix — `STAND_REF` is a SQL **LIKE** pattern:
     the family token before the number (`"EN "`, `"EN IEC "`, `"prEN "`)
     followed by the first digit (`"EN 6%"`), narrowed a digit at a time
     (`"EN 60%"`, …) while a part still truncates.

  Rows are de-duplicated by printed code: partitions overlap (the search is a
  substring match) and that is harmless.
* **Politeness.** The portal answers HTTP 500 to eight concurrent detail-page
  requests; four workers with a 0.5 s gap is the settled shape
  (`--workers 4 --delay 0.5`). Every request goes through `ctx.http`, so the
  shared pacer, the per-host gate and the governor apply: `delay` is the
  *gap between request starts*, shared by every worker.
* **`--rows-file`.** Enumeration costs ~50 minutes; the enumerated rows are
  cached as JSON in `prepare`/`after_crawl` and read back on a restart.
* **A partial crawl by the adapter's own flag.** `--committee` restricts the
  walk to one committee, so `complete?(ctx)` answers false for it and the run
  prunes nothing, whatever `--force` says about the guard.
* **`extra_options`.** `--committee ID` (restrict to one `TC_CODE_LIST`
  value) besides the uniform flags; `--limit` and `--committee` make a crawl
  partial, and a partial crawl prunes nothing.
* **`pubid_flavor :CenCenelec`.** A designation `Pubid::CenCenelec` cannot
  parse (a draft such as `prEN 13306 rev`) is written to `data/` and left out
  of `index-v2` — warned and listed in the report, never dropped.
* **The adapter, in outline:**

  ```ruby
  class Cen < Adapter
    dataset "cen"
    pubid_flavor :CenCenelec
    display "CEN"
    source_url "https://standards.cencenelec.eu"
    default_prefix "CEN"
    index_name "index-v2"
    extra_options({
      "committee" => { type: :string, desc: "restrict to one TC_CODE_LIST value" },
      "rows_file" => { type: :string, desc: "cache the enumerated rows at PATH" },
    })

    def prepare(ctx)
      @rows = load_rows(ctx.options.rows_file)
    end

    def enumerate(ctx)
      @rows ||= Search.new(ctx.http).rows(committees: committees(ctx))
      @rows
    end

    def fetch(record, ctx)
      page = ctx.http.get(record.url)
      Document.new(item: Relaton::Cen::Scraper.parse_page(page), fetched_at: Date.today,
                   source_url: record.url)
    end

    def after_crawl(ctx)
      save_rows(ctx.options.rows_file, @rows) if @rows && ctx.options.rows_file
    end

    def complete?(ctx)
      super && committees(ctx).nil?
    end
  end
  ```

  (`Relaton::Cen::Scraper` owns every per-page parse — an adapter does not
  re-implement a flavor's parser; this scaffold predates the porting wave.)
