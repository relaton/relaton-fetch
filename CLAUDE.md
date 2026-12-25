# CLAUDE.md

Guidance for Claude Code (claude.ai/code) when working in this repository.

## What this repo is

`relaton-fetch` is the **producer side** of relaton's fetch/client split
(relaton/relaton#873, #861): the crawl framework, the store, the index builder
and the CLI that populate the `relaton-data-*` repositories. It depends on
`relaton` (models, `Relaton::Index`) and `pubid`; **`relaton` never depends on
`relaton-fetch`** — that direction is a design invariant, not a preference.

This gem is unreleased: `VERSION = "0.0.0"`. The porting wave is under way — the
spec-only `Adapters::Reference`, the W0 pilots (`Cie`, `Ogc`), the W1 pure
wraps (`Oasis`, `Etsi`, `Ecma`, `Jis`, `Xsf`, `ItuR`, `Nema`, `Niso`), the W2
wraps (`Calconnect`, `W3c`, `Sae`), the W2 ports (`Adobe`, `Omg`, `Wmo`,
`Evs`, `Gb`) and the W3 ports (`Cen`, `Bsi`) and index-only adapters (`Easc`, `Gost`, `Iala`,
`Oiml`), and the W4 special wraps (`ThreeGpp`, `Ccsds`, `Jcgm`, `Iana`, `Plateau`, `Nist`, `Ietf`, `Ids`), and the W5 datasets that read positional argv and secrets (`Iso`, `Iec`, `Eu`, `Ieee`, `Itu`), the W6 dataset whose one fetcher instance reads three checkouts — one private, one built by its own metanorma site — into one nested tree pruned from the fetcher's ledger (`Bipm`), and the W6/W7 close-out (`Iho`'s `crawl false` tri-index with a pubid-v1 child and a second Gemfile, `Bsh`'s no-crawl `index-v2`, and the raw-data extractor `BipmMetrologia` — no pubid, no model, no index). The wraps are `:passthrough`; a port is
`:enumerable` and carries its repository's own fetcher under the adapter's namespace. The
rest of the fleet follows in the inventory's wave order.

## Commands

```sh
bundle install
bundle exec rspec            # the whole suite, with LANG=C.UTF-8
bundle exec rake             # the default task == spec
bundle exec relaton-fetch list
bundle exec relaton-fetch crawl reference --fixture spec/fixtures/reference/rows.yml --output /tmp/out
```

Specs run with `LANG=C.UTF-8`: the records carry non-ASCII text and the
round-trip comparisons are byte comparisons.

## Layout

```
lib/relaton-fetch.rb            entry: one autoload line per component
lib/relaton-fetch/
  adapter.rb                    the declaration DSL + the template method #run
  context.rb                    one crawl's state (options, store, http, pacer, …)
  store.rb  index_builder.rb  checker.rb  telemetry.rb  http.rb  registry.rb
  pacing/  workers/  provenance.rb  record.rb  document.rb  errors.rb
  adapters.rb                   one autoload line per adapter
  adapters/<flavor>.rb          a dataset
  adapters/<flavor>/*.rb        a PORTED dataset's own modules, autoloaded from its adapter file
  cli.rb                        Thor commands; bin/relaton-fetch
spec/support/shared_examples/   adapter_contract.rb, crawl_pipeline.rb, passthrough_source.rb, instance_api_*.rb, raw_data_adapter.rb
spec/support/spec_adapters.rb   adapters the specs declare for themselves
spec/fixtures/<flavor>/         the fixture corpus
docs/                           architecture, adding-a-flavor, cli, data-repo-contract, adapters/
```

## Invariants

### Open/Closed: a flavor is an adapter file + an autoload line

**Never edit the pipeline, the CLI or the IndexBuilder for a flavor.** Adding a
dataset is one file under `lib/relaton-fetch/adapters/` plus one `autoload`
line in `adapters.rb`. If a flavor seems to need a change in `adapter.rb`,
`cli.rb`, `index_builder.rb` or `telemetry.rb`, the contract is missing
something: add it to the contract (a declaration, a hook, a mode), document it
in `docs/adding-a-flavor.md`, and then declare it in the flavor's adapter.
`Adapter#run` is a template method: subclasses override steps, never `run`.

### Shared examples are mandatory for every adapter

Every adapter has `spec/adapters/<flavor>_spec.rb` with both
`it_behaves_like "a relaton-fetch adapter"` and
`it_behaves_like "a relaton-fetch crawl pipeline"` over a real fixture corpus
under `spec/fixtures/<flavor>/`. Both groups pick the half of the contract that
matches the adapter's **mode**, so a `:passthrough` or `:index_only` adapter
includes the same two lines as an `:enumerable` one; its fixture corpus is the published corpus's own
records under `spec/fixtures/<dataset>/records/`, and the upstream is stood in
for at the flavor fetcher's boundary (`include_context "a passthrough source"`, or `"an instance-API source"` for a dataset that declares no `sources` and drives one fetcher instance through its harvest).
`Registry.validate!` is called by the registry spec, which also fails when an
adapter file under `adapters/` has no autoload line (the `*.rb` files; a ported
dataset's own modules load from the `autoload` lines inside its adapter file).

### No module-level state

The gem holds **no** mutable module state: no `@@` variables, no mutable
constants, no singletons. Everything a crawl needs is a field of the
`Relaton::Fetch::Context` the run was given, so two crawls in one process — or
in two Ractors — share nothing. Class-level `@settings` on an Adapter is a
frozen Hash replaced (never mutated) at declaration time. The one exception is
the CLI process declaring an adapter's own flags onto the Thor command before
dispatch.

### No side effects outside the output repository

A crawl writes only inside `ctx.output_dir` (records under `data/`, the index
artifacts, `provenance.json`, `crawl-report.json`, `tombstones.yaml`,
`.relaton-fetch-stage.txt`). `Store` builds every path from its root and raises
on a path or name that would escape it. `--dry-run` writes nothing at all.
`safe_write` is temp-file + rename, so a reader never sees a half-written file.

### Dependencies: bounded pins, one-way direction

Every dependency is a bounded pair — `"~> X.Y"`, `">= X.Y.Z"` — never a bare
`>=` (it would admit all future majors). `required_ruby_version` is identical
to the `relaton` gem's floor. Version numbers are the owner's decision: never
bump `VERSION`, never release, never tag. During bootstrap the Gemfile pins
`relaton` to git main; the gem must also work against the released gem named
by the gemspec's floor.

### Ruby hygiene

* **`require_relative`** for same-gem files (never `require` with a path or a
  load-path require of a file in this lib), and an **`autoload` entry in the
  immediate parent namespace's file** for every component constant
  (`lib/relaton-fetch.rb`, `lib/relaton-fetch/adapters.rb`,
  `pacing.rb`, `workers.rb`). Never `require_relative` an internal file from
  another lib file without a matching autoload.
* **Never `send` to call a private method**, never `instance_variable_set` /
  `instance_variable_get`, never `respond_to?` for type checking.
* **Never hand-roll `to_h` / `to_json` / `from_h` / `serialize`** on a model
  class. `Record`, `Document`, `Provenance` are plain Structs (Ruby's own
  `to_h`); the report/provenance JSON is written at the call site.
* Error classes live in `Relaton::Fetch::Errors`; a new failure kind gets a
  class there and an entry in the taxonomy table in `docs/architecture.md`.

### Specs

* Real instances only. **No doubles** — no `double()`, no `allow(...).to
  receive` on the gem's own objects. Library gems use `Struct.new` for plain
  data in a spec; HTTP is exercised through WebMock over a real `HTTP` agent.
  The one boundary a spec may answer for is a **flavor's** `DataFetcher.fetch`
  (`include_context "a passthrough source"`): the class belongs to the `relaton`
  gem, its crawl is not reachable from a spec, and handing it the source and
  today's options is all a `:passthrough` adapter does.
* The suite is hermetic (WebMock blocks the network; a localhost socket is
  allowed for the read-timeout spec).
* Every example writes into its own tmp directory (`spec_helper`'s `around`
  hook); nothing touches the repository tree.

### Docs

`README.adoc` (the front door), `docs/architecture.md`,
`docs/adding-a-flavor.md`, `docs/cli.md`, `docs/data-repo-contract.md`, and
one `docs/adapters/<flavor>.md` per real adapter. This root `CLAUDE.md` holds
the invariants; `docs/` holds the walkthroughs.

## Releasing

Never. `VERSION` is `0.0.0` and the first release number is the owner's
decision. The release workflow (`release.yml`) delegates to relaton/support →
metanorma/ci `rubygems-release.yml` with a `next_version` input; Trusted
Publishing is an owner action and is not configured. Do not push tags, do not
push to main, do not merge to main.
