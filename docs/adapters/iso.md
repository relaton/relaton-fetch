# ISO (dataset `iso`)

`Relaton::Fetch::Adapters::Iso` populates `relaton/relaton-data-iso` from the
ISO Open Data programme's bulk feed (`isopublicstorageprod.blob.core.windows.net/
opendata/_latest/iso_deliverables_metadata/json/iso_deliverables_metadata.jsonl`,
about 80,000 deliverables at the 2026-12 census) plus the repository's hand-kept
`static/` tree.

It is a **wrapped** dataset (`mode :passthrough`):
`Relaton::Iso::DataFetcher.fetch(source)` does the whole crawl and writes `data/`,
`index-v2.yaml` and the `Last-Modified` cursor itself. The adapter declares what
the dataset is, hands the fetcher the source and today's options, and owns the
three things the repository's `crawler.rb` did around that call: a pubid smoke
test before any wipe, a post-fetch designation overlay, and a legacy index that
is only rebuilt when the data was.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"iso"` | `relaton-data-iso` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"iso-open-data"` | the feed; the `SOURCE` positional names its forced renewal |
| `pubid_flavor` | `:Iso` | `Pubid::Iso::Identifier` |
| `item_class` | `Relaton::Iso::Item` | the model a record round-trips through |
| `source_url` | `https://www.iso.org/open-data.html` | the Open Data programme |
| `default_prefix` | `"ISO"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:none` | see below |
| `positional` | `"SOURCE"`, shaped `/\Aiso-open-data(?:-all)?\z/` | see below |
| `positional` | `"GITHUB_TOKEN"`, `secret: true` | see below |
| `commit_paths` | `"last_modified.txt"` | see below |
| `skip_unchanged_index` | `true` | a no-op crawl does not rebuild the index — see below |

## The crawl it wraps

```ruby
source = ARGV.find { |a| a.start_with?("iso-open-data") }
ENV["GITHUB_TOKEN"] = (ARGV - [source]).last
PubidCheck.verify!                       # pubid_check.rb — BEFORE any wipe
rebuilt = Relaton::Iso::DataFetcher.fetch(source)
apply_joint_identifiers                 # after every crawl, skipped or not
system("git", "add", "last_modified.txt")
system(RbConfig.ruby, "build_index_v1.rb") if rebuilt   # pubid-v1 child process
```

The feed has no delta API, so the fetcher either **skips** (a `HEAD` answers the
`Last-Modified` that `last_modified.txt` already holds — nothing is touched) or
does a **full replace**: `data/` and the index are wiped *after* that decision,
and rebuilt from the JSONL. `fetch` answers which of the two happened, and the
adapter keeps that answer: `iso-open-data-all` ignores the short-circuit.

The call is made from the output root because the fetcher writes
`last_modified.txt` and `index-v2.yaml`, and reads `static/`, relative to the
working directory — as the repository's own crawler runs from the repository
root.

## Positional arguments: an optional source, then a secret

The shared crawler workflow runs `<fetch-command> <inputs.args> <secrets.args>`,
and this repository's `args` is `force_refresh && 'iso-open-data-all' || ''` —
**empty on a scheduled run** — with `secrets.args` the `GITHUB_TOKEN` the
fetcher's error reporter opens its "Error fetching documents" issue with. So the
command line is `relaton-fetch iso iso-open-data-all <token>` on a forced
renewal and `relaton-fetch iso <token>` on every other day.

Two declarations make that unambiguous: `SOURCE` carries a **shape**
(`match: /\Aiso-open-data(?:-all)?\z/`), so a word that does not match it is
passed over to the next declared argument — the token alone is never read as
the source, which is what `ARGV.find { iso-open-data* }` did. `GITHUB_TOKEN` is
`secret: true`: it is replaced by `***` in every log line, annotation and report
the context writes, and `crawl-report.json` records that a `GITHUB_TOKEN` was
given, never its value. `prepare` hands it to the fetcher through
`ENV["GITHUB_TOKEN"]` (where `report_errors` reads it) and `after_crawl` puts
the previous value back.

## The pubid smoke test runs first

`prepare` parses three known designations — a plain standard, a joint one and an
amendment (`pubid_check.rb`'s SAMPLES) — and refuses the crawl unless each parses
to itself. The order is the point: the fetcher does a full replace, so when pubid
is broken (relaton-data-iso#42: a missing parser made every parse raise) every id
comes out "unparseable", the index is written empty, the records lose their
parsed designations, and `last_modified.txt` is saved so the next run skips the
repair. Three parses first turn that into a red run that touches nothing.

## The joint-identifier overlay is applied after every crawl

`joint-identifiers.yaml` (committed in the repository root) names eleven ISO/CIE
standards whose CIE designation the feed does not carry. `after_crawl` — the
step between the fetch and the index build, which is where `crawler.rb` applies
it — appends the designation as a primary one to each record it names, marks an
existing one primary, and stages the amended file. It runs after a **skipped**
crawl too, so an ISO Open Data rebuild can never drop the CIE designations; a
record the crawl did not produce is left alone (the overlay names files, never
documents). The index is built afterwards, so the rebuilt `index-v2` keys the
records as amended.

A record the overlay leaves **byte-identical** is neither rewritten nor staged,
and it is not counted as a written file; one it does change is both. That count
is what the index skip below reads: the overlay may add a designation on a crawl
that wrote nothing, and that has to reach the index.

## A no-op crawl does not rebuild the index

The feed's `Last-Modified` short-circuit means most scheduled runs write nothing
at all (`Done in: 0 sec`) — and an index rebuild over 80,000 records costs 15 to
17 minutes of the run, over a corpus the crawl did not touch. So the adapter
declares `skip_unchanged_index true`, and the pipeline leaves the committed index
alone when it can **prove** the committed one still covers the corpus
(`Adapter#unchanged_index?`):

* the crawl changed nothing — no record written by a source or by the pipeline,
  nothing pruned or refused, no failure (a failed source may have emptied the
  tree it was rebuilding);
* the committed `index-v2.yaml` is a readable row list whose files are exactly
  the records `index_paths` names, and `index-v2.release.json` agrees with it on
  the row count.

Anything else rebuilds: a record added, removed or renamed, a missing or
truncated index, a manifest that disagrees. `--force` rebuilds whatever the crawl
did, and `relaton-fetch index iso` always rebuilds — it never consults the skip.
What the proof cannot see is a designation that stopped parsing since the last
build (a pubid change over a byte-identical corpus); the log line that announces
the skip names both remedies.

## The static tree

`static/` holds the ISO/IEC Directives supplements the feed does not carry. The
fetcher indexes them itself (`merge_static_files`, after the crawled records),
so `index_paths` names the same two trees in the same order — the index is
rebuilt from scratch after `after_crawl`, so a static record wins where it and a
crawled one name the same document, exactly as in the fetcher's own index.

## The legacy index is rebuilt only when the data was

`index-v1.yaml` is the index the released `relaton-iso` line reads, and its rows
are the hash pubid **v1** renders (`{publisher: "ISO", number: "9001", year:
2015}`). pubid v1 and the pubid v2 this gem runs on both define
`Pubid::Iso::Identifier`, so the repository's `build_index_v1.rb` runs standalone
with its own `bundler/inline` dependency set, spawned through
`Context#run_subprocess` from the output root — exactly as `crawler.rb` spawns
it. It reads only each record's primary docidentifier *string*, over `data/**`
and `static/**`, immune to data-model drift between the two gem lines.

`crawler.rb` runs it `if rebuilt`, and so does the adapter: a **skipped** crawl
declines (`derive_v1_rows` answers `nil`), nothing is written, and the committed
`index-v1.yaml` stays as it is. A child that produced no row declines for the
same reason a failed crawl must not replace a published index with `--- []`;
a child that *fails* fails the index build. The rows are handed to the pipeline,
which writes the file again from them — one writer for the index's shape, and a
rewrite that is byte-identical to the child's (pinned by the spec).

## The cursor file

`last_modified.txt` is the feed's `Last-Modified`, which is how a no-op crawl is
recognised at all. The shared workflow stages `data/` and `index*.yaml` and
nothing else, so `crawler.rb` ran `git add last_modified.txt` itself;
`commit_paths` puts it in `.relaton-fetch-stage.txt` instead.

## Quirks

* **Two gem lines, one repository.** The records and `index-v2` are pubid v2's;
  `index-v1` is pubid v1's, built by the repository's own script.
* **Nothing is pruned by the pipeline.** The fetcher's full replace is the
  deletion, behind its own short-circuit; a fetcher asked to prune on top of
  that would be asked to delete what a skipped run did not write.
* **Every published designation parses today**, so the corpus holds no
  "reported, never dropped" case; the path is covered by the framework's own
  specs and by the wrapped datasets that have one.

## Running it

```sh
bundle exec relaton-fetch iso --output /tmp/relaton-data-iso --dry-run
bundle exec relaton-fetch iso --output /tmp/relaton-data-iso            # scheduled run's shape, minus the token
bundle exec relaton-fetch iso iso-open-data-all <token> --output /tmp/relaton-data-iso
```

`--dry-run` runs no source, writes nothing, and therefore spawns no child — it
prints the source, the prune state and the output directory (the pubid smoke
test still runs: it writes nothing and is the one check worth having before a
scheduled run).
