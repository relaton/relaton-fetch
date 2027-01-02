# Architecture

`relaton-fetch` is the producer side of relaton's fetch/client split
(relaton/relaton#873, #861). It populates `relaton-data-*` repositories; it
never reads one.

## Dependency direction

```
relaton-fetch  ──▶  relaton   (models: Relaton::Bib, the flavor Item classes; Relaton::Index)
               ──▶  pubid     (the flavor Identifier grammars)

relaton        ──✗   relaton-fetch      (never — not a dependency, not an optional require)
```

* `relaton-fetch` may depend on `relaton` and `pubid`; `relaton` must **never**
  depend on `relaton-fetch`. A consumer of the data (the `relaton` gem) reads
  the index and the records; it has no business loading a crawler.
* A change that would put anything from this gem into `relaton` is a design
  error, not a convenience.
* Data repositories depend on both.

## Files

```
lib/relaton-fetch.rb            entry point: one autoload line per component
lib/relaton-fetch/
  version.rb                    VERSION = "0.0.0" (unreleased placeholder)
  errors.rb                     Errors::Error and the taxonomy
  adapter.rb                    Adapter: the declaration DSL + the template method #run
  context.rb                    Context: one crawl's state (options, store, http, pacer, …)
  record.rb                     Record: one catalogue row
  document.rb                   Document: a built item + where it came from
  provenance.rb                 Provenance: provenance.json
  store.rb                      Store: atomic YAML store over data/, tombstones
  index_builder.rb              IndexBuilder: index-vN.yaml + .zip + .release.json (+ index-v1)
  checker.rb                    Checker: the check_data round-trip validator
  http.rb                       HTTP: Net::HTTP agent (timeouts, retries, Retry-After, per-host pacing)
  telemetry.rb                  Telemetry: counters, timings, errors by kind, crawl-report.json
  registry.rb                   Registry: dataset slug — or a declared repo slug — => adapter class
                                (reads Adapters' autoloads; nothing is registered by hand)
  cli.rb                        CLI: Thor commands (bin/relaton-fetch)
  adapters.rb                   one autoload line per adapter
  fetchers.rb                   one autoload line per moved flavor fetcher
  fetchers/core.rb              Core: the moved DataFetcher base class
  fetchers/<flavor>.rb          a moved flavor fetcher (Fetchers::<Flavor>)
  fetchers/<flavor>/            its crawl-only support files
  adapters/<flavor>.rb          a dataset
  pacing.rb  pacing/pacer.rb  pacing/governor.rb
  workers.rb workers/pool.rb
```

Nothing in this gem holds **module-level state**: no `@@` variables, no
mutable module constants, no singletons. Everything a crawl needs is a field of
the `Context` the run was given. Two crawls in one process — or two Ractors
with one context each — share nothing:

```ruby
ctx_a = Relaton::Fetch::Context.build(adapter_a, output: "a")
ctx_b = Relaton::Fetch::Context.build(adapter_b, output: "b")
# ctx_a.telemetry, ctx_a.pacer, ctx_a.governor, ctx_a.store, ctx_a.http
# are all distinct objects from ctx_b's.
```

The one deliberate exception lives in the CLI process: `CLI.start` declares an
adapter's own flags onto the Thor command before dispatch (the option set
depends on the dataset on the command line). It is a one-shot process's
class-level state, it touches no crawl state, and it is why the CLI is the only
place allowed to mutate a class.

## Flavor fetchers (`Relaton::Fetch::Fetchers`)

The flavors' bulk crawlers — the classes the `relaton` gem used to ship as
`Relaton::<Flavor>::DataFetcher` plus `Relaton::Core::DataFetcher` — live here
(relaton/relaton#873 item 4/5, #932). `relaton` is client-only; everything that
crawls is on the producer side.

* `lib/relaton-fetch/fetchers/core.rb` — `Fetchers::Core`, the shared base
  (prune guard, digest ledger, unique output paths, error reporting).
* `lib/relaton-fetch/fetchers/<flavor>.rb` — `Fetchers::<Flavor> < Core`,
  the moved `DataFetcher` class.
* `lib/relaton-fetch/fetchers/<flavor>/` — the crawl-only support files
  (scrapers, parsers) autoloaded from the flavor fetcher class.

Model classes stay in `relaton` (`Relaton::<Flavor>::ItemData`,
`Relaton::Bib::…`), and `Relaton::Core::HttpAgent` stays there too because the
client's online lookups share it. A passthrough adapter calls
`Relaton::Fetch::Fetchers::<Flavor>.fetch(source, **ctx.fetch_opts)`.

## The Context

`Relaton::Fetch::Context` is what the pipeline hands to every step:

| field | what it is |
|---|---|
| `adapter` | the adapter instance running this crawl (its instance handle: a multi-source adapter keeps its session here) |
| `options` | `Context::Options` — the uniform flags, plus `extra` (the adapter's own) and `positionals` |
| `output_dir` | the output repository root (absolute) |
| `store` | `Store` over `<output_dir>/data` and the run's artifacts |
| `http` | `HTTP` agent (pacer + governor wired in) |
| `pacer` | `Pacing::Pacer` — one shared request timeline for the whole pool |
| `governor` | `Pacing::Governor` — one shared cooldown ladder for the whole pool |
| `telemetry` | `Telemetry` — counters, timings, errors by kind, the report |
| `logger` | the crawl's `Logger` |
| `run_id`, `run_attempt`, `repository`, `source_revision`, `workflow`, `command` | the run's identity (from the GitHub Actions environment; a local run gets a clock-derived id) |
| `positionals` | the declared positional arguments, by name; `ctx.positional("TOKEN")` |
| `started_at` | when the context was built (`prune_unwritten` compares mtimes against it) |

Secrets are declared, never inferred: `positional "TOKEN", secret: true` puts
the value in `ctx.secrets`; `ctx.mask(text)` replaces each of them with `***`;
the context installs itself as the telemetry's masker, so every log line,
annotation and report entry is masked.

`ctx.run_subprocess(cmd, env:, gemfile:)` runs a child with
`Bundler.with_unbundled_env` and, when `gemfile:` is given, `BUNDLE_GEMFILE`
pointing at a child Gemfile. It exists for one reason: a dataset whose legacy
`index-v1` rows need **pubid v1** cannot load it in-process (its constants
collide with the v2 ones already loaded), so it spawns a child. The base class
never loads pubid v1.

## Naming a dataset: the slug, and a repository's own

`Relaton::Fetch::Registry` is derived, never written: it reads the constants of
`Adapters` (each an `autoload` line), so an adapter that is loaded *is*
registered and a file with no autoload line is caught by the registry spec.

```ruby
Relaton::Fetch::Registry["cen"]                       # => Adapters::Cen
Relaton::Fetch::Registry["rawdata-bipm-metrologia"]   # => Adapters::BipmMetrologia
```

The second lookup is a **repo slug** (`Adapter.repo_slug`). The shared crawler
workflow derives its dataset from the repository name — `${GITHUB_REPOSITORY#*/}`,
with the `relaton-data-` prefix stripped — which for
`relaton/rawdata-bipm-metrologia` is the whole repository name, so its crawl named
a dataset that did not exist and died. Declaring the repository's own slug makes
that word resolve to the adapter. A repo slug must be shaped like a dataset slug
and must not be one (`validate!` refuses both); the dataset slug always wins.
`list` and the unknown-dataset error show the alias beside its dataset.

A lookup loads only the adapter it needs. The Registry loads the constant that is
named after the slug (`itu-r` → `ItuR`). If there is none (`3gpp` → `ThreeGpp`, a
repo slug), it searches every adapter that loads. A lookup checks the declarations
of the adapter it returns; `validate!` with no argument checks every adapter that
loads.

## The pipeline

`Adapter#run(ctx)` is a template method. **Subclasses never override it** —
they override steps:

```
prepare(ctx)                     open sessions, clone an input repo, read a cache
  ↓
enumerate(ctx)                   -> Enumerable<Record>          (the catalogue walk)
  ↓  --since filter, --limit cut
fetch(record, ctx)               -> Document      (Workers::Pool, --workers; :enumerable)
  ↓  validate(doc, ctx)          default: round-trip + row identity + pubid parse
  ↓  before_write(doc, ctx)      last look at a document
store                            atomic write under data/ (resume / skip-existing / force)
  ↓
prune                            guard policy, tombstones (complete crawls only:
                                 Adapter#complete?, which an adapter whose own
                                 option bounds the crawl overrides)
  ↓
after_crawl(ctx)                 close sessions, merge a static tree, stage a cursor file
  ↓
IndexBuilder                     index-vN.yaml, .zip, .release.json (+ index-v1 when declared,
                                 each row keyed by Adapter#index_pubid,
                                 + the alias rows Adapter#index_aliases names);
                                 skipped when Adapter#unchanged_index? proves the
                                 committed index already covers the corpus
  ↓
provenance.json, crawl-report.json, .relaton-fetch-stage.txt
```

`--dry-run` writes nothing at all: no record, no index, no report.

### Modes

| mode | `enumerate` | `fetch` | how the pipeline counts |
|---|---|---|---|
| `:enumerable` (default) | the adapter's catalogue rows | builds one `Document` | per record: validate, store write, prune by name |
| `:passthrough` | one synthetic `Record` per declared `sources` entry — or ONE for the whole bulk crawl when it declares none (the instance-API shape, itu) | calls the flavor's `DataFetcher.fetch(source, **ctx.fetch_opts)`; the fetcher writes `data/` itself — or, with no sources, drives one fetcher instance through its harvest from `fetch` | from the filesystem: the `data/` snapshot before and after each source (or around the one bulk unit); `validate_corpus(ctx)` afterwards |
| `:index_only` | nothing, by design | never called | the index build over what `data/` already holds; `data/` is never touched, and the prune step never runs |
| raw-data (`:passthrough`, no `sources`, no pubid / model / index) | ONE synthetic record for the bulk crawl | the adapter's own bulk unit; it writes `data/` itself | `files_written` is the adapter's own count (`validate_corpus` refuses an empty extraction); no index artifact is built |

`ctx.fetch_opts` is exactly what `Relaton::Fetch::Fetchers::Core.fetch` takes —
`{ prune:, output:, format: "yaml" }`, with `output:` the `data/` directory —
plus the adapter's own `extra_options`. `--force` and `--limit` stop at the
pipeline: no flavor fetcher takes them, and in this mode `--limit` bounds the
*sources*.

An `:index_only` run never prunes, whatever the adapter's policy: it enumerated
nothing by design, so every record under `data/` would read as an orphan — the
records are the repository's separate crawl tool's, and the index is what the run
owns (docs/data-repo-contract.md, "Index-only datasets").

`crawl false` goes further: neither `prepare`, `enumerate` nor `after_crawl`
runs — the run is only an index build (or nothing at all when the adapter also
declares no `index_name`).

`IndexBuilder#publish(yaml_path, count:)` writes the `.zip` and the release
manifest for an index file the run produced some other way — a legacy index a
child process wrote in a shape this process cannot deserialize (iho's pubid-v1
`index-v2`) — in the same shape {IndexBuilder#build} publishes the adapter's
own index.

A passthrough source that raises is counted and listed; the next source still
runs. `prune_unwritten true` deletes the `data/` files this run did not write,
under the same guard policy as pruning — leave it off when the flavor's fetcher
prunes itself, or the same file is deleted twice. "Did not write" is the file
system's answer by default (mtime older than `ctx.started_at`) unless the adapter
overrides `Adapter#written_paths(ctx)` with the paths its fetcher processed: the
core fetcher skips a byte-identical write and keeps the old mtime, so a dataset
whose fetcher does that (bipm) names its ledger instead.

`--dry-run` runs no passthrough source at all: it writes its whole tree itself
and no flavor fetcher has a dry-run of its own, so the pipeline logs each source
with its prune state and output directory, counts it, and stops.

### Pruning

`prune :guard` (the default) deletes the records a *complete* crawl did not
see, but refuses to delete more than 10% of the existing corpus without
`--force`. A crawl with `--limit` or `--since` is partial and prunes nothing,
and so is one whose enumeration an adapter's **own** option bounded (`cen`'s
`--committee`): `Adapter#complete?` is the hook, and a partial run never
reaches the prune step rather than being refused there with advice — `--force` —
that would delete most of the corpus.
Every deletion writes a `tombstones.yaml` entry (unless `tombstones false`).
`prune :none` deletes nothing whatever the crawl saw — a dataset whose own
producer never deletes (adobe, omg, wmo) declares it, because a source that went
quiet is not a deletion.

### Name collisions

`file_name_for(doc)` must be deterministic and unique for the corpus. The
default slugs the printed id the CEN way (`"EN 285:2015+A1:2021"` →
`en-285-2015-plus-a1-2021`). If two different designations slug to the same
name, the first keeps the bare name and the second takes a digest of its own
id (`<name>-<sha256(id)[0,8]>`), counted as `collisions`. A corpus whose
designations collide should override `file_name_for` to be injective.

### The index key of a record

The IndexBuilder keys each row on the record's primary docidentifier, parsed
through `Adapter#parse_pubid`, and then hands the parsed identifier to
`Adapter#index_pubid(pubid, item)` — which answers it unchanged for every dataset
whose printed designation says everything the record says.

That is not every dataset. **Where the printed id omits a component the record
carries, the parse is only half the key** and the adapter rebuilds the rest from
the record. Two of the fleet's datasets do: ECMA prints a bare `ECMA-100` on
every edition of a standard and a bare `ECMA-269` on every volume of it, keeping
the edition in the record's `edition` field and the volume in an `extent`
locality — keying on the bare parse files every edition of one number under a
single row, and a crawl republished 809 rows as 423 with `data/` intact. SAE
prints a designation that names no year and keys the row on the record's approval
year instead. In `:passthrough` the flavor's own fetcher writes the index too, so
the hook's job is to arrive at the key that fetcher builds — by copying the
components on, or by a second parse of the designation plus what the record adds.
EU copies the ELI type subtype off the record's own `type: ELI` docidentifier:
the flavor's parser keys on the ELI parse, and the subtype is not identity, so
the printed designation never prints it.

### The rows a record is indexed under, and when the index is not rebuilt

Most records are one row. `Adapter#index_aliases(item)` names the extra keys a
record answers to (wmo's series spellings, iana's record-less registries, iec's
pre-pubid#806 shape of a consolidated edition, evs's pre-derivation shape of an
implicitly adopted IEC standard, omg's catalog spelling of a version) — and an alias row is **appended
to the file** beside its record's own row, never added through
`Relaton::Index#add_or_update`: the index keys a row on the designation's
rendered string, so an alias that renders the same designation as its primary
would replace it.

A dataset that declares `skip_unchanged_index true` (iso) may not reach the
IndexBuilder at all. `Adapter#unchanged_index?` skips the build when the crawl
wrote, pruned and failed nothing **and** the committed index provably covers the
corpus — its yaml a readable row list naming exactly the records `index_paths`
names, its release manifest agreeing on the row count. `--force` rebuilds
whatever the crawl did, and `relaton-fetch index <DATASET>` builds straight
through the IndexBuilder and never consults the skip. What the proof cannot see
is a designation that stopped parsing since the last build; the log line that
announces the skip names both remedies.

## The error taxonomy

Every error is a `Relaton::Fetch::Errors::Error`.

| class | means | the pipeline's reaction |
|---|---|---|
| `UpstreamError` | a transport failure or a 4xx/5xx (`status`, `url`) | retried when 408/5xx; then the record is counted as failed and the crawl continues |
| `Throttled < UpstreamError` | 429, with `retry_after` | opens the shared governor cooldown; retried after the hint; the crawl stops once the governor gives up |
| `UpstreamChanged` | the page or API shape changed | never retried; a record failure |
| `ValidationError` | the document does not round-trip, is not the row's document, or has no docidentifier (`field`) | a record failure |
| `IndexBuildError` | no index could be produced at all | fatal — there is nothing to publish |
| `UnknownDataset` | `relaton-fetch <slug>` named no adapter | the CLI prints the dataset list and exits non-zero |

**One bad record never stops a crawl.** `fetch`, `validate` and
`before_write` are wrapped per record: a raise is counted
(`records_failed`), listed in the report and warned — never propagated. An
error in the pipeline itself (an `IndexBuildError`, a broken enumeration, a
governor give-up) is not swallowed.

**A crawl that mostly failed is a failed crawl.** The run always finishes and
writes its report. Then `relaton-fetch crawl` exits non-zero when
`Telemetry#mostly_failed?` is true: more than half of `records_seen` failed. In
`:passthrough` mode the unit is the source, so a dataset with one source fails
when that source fails.

**A skipped record is not a failure.** `fetch` may answer `nil` for a catalogue
entry that is not a document at all (evs's non-publication pages): the pipeline
counts it as `records_skipped`, writes nothing, and still counts it as seen so
an existing record is not pruned away for not having been fetched.

## Politeness

* `Pacing::Pacer` — the whole pool starts at most one request per `--delay`
  seconds, by reserving a slot on a shared timeline (a host's latency counts
  toward the gap, it is not added on top). Idle time never banks up slots.
* `Pacing::Governor` — one shared cooldown: 60 s, 120 s, 240 s, 480 s, capped
  at 15 min; a server `Retry-After` raises the floor; after 5 consecutive
  rounds with no success the crawl latches "given up" and stops.
* `HTTP` — Net::HTTP with open/read timeouts, retries honouring `Retry-After`,
  a per-host gate that serializes same-host request starts (responses are
  awaited concurrently, so workers hide latency but never raise the rate), and
  an identifying User-Agent (`relaton-fetch/<version> (+…)`).
  `HTTP#paced(url) { … }` applies the same gate, pace, cooldown and retries to
  a request that a flavor's own agent sends (omg).

## The output contract

Everything a run writes stays inside the output directory. The Store builds
every path from its root and rejects a name that would escape it. See
[data-repo-contract.md](data-repo-contract.md).
