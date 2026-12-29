# The CLI

`bin/relaton-fetch` is a Thor command line over `Relaton::Fetch::CLI`.

```
relaton-fetch list [--all]
relaton-fetch <DATASET> [POSITIONAL_ARGUMENTS] [FLAGS]     # == relaton-fetch crawl <DATASET> …
relaton-fetch crawl <DATASET> [POSITIONAL_ARGUMENTS] [FLAGS]
relaton-fetch index <DATASET> [--output DIR] [--index-name NAME]
relaton-fetch check <DATASET> [--output DIR] [--glob GLOB]
relaton-fetch version
relaton-fetch help [COMMAND]
```

A dataset named in the first position implies `crawl`, which is the form a
data repository's workflow uses: `bundle exec relaton-fetch cen`.

A parse/validation failure is a non-zero exit (so a crawl that cannot start
never looks like a green workflow run). An unknown dataset exits 1 and prints
the list of datasets that do exist.

A crawl also exits 1 when more than half of its records failed, or more than
half of its sources in `:passthrough` mode. The command writes the records, the
index and `crawl-report.json` first. The shared crawler workflow then stops
before its commit step, so it does not publish that run. When half or fewer
failed, the crawl exits 0 and reports each failure as a warning.

`<DATASET>` may also be a **repository slug** an adapter declares with
`repo_slug`. The shared crawler workflow derives its dataset from the repository
name, which for a repository named any other way than `relaton-data-*` is the
whole repository name — so `relaton/rawdata-bipm-metrologia`'s crawl named a
dataset that did not exist and died. `Adapters::BipmMetrologia` declares
`repo_slug "rawdata-bipm-metrologia"`, and both words now reach it:

```sh
bundle exec relaton-fetch bipm-metrologia            # the dataset
bundle exec relaton-fetch rawdata-bipm-metrologia    # the repository the workflow names
```

A repo slug must be shaped like a dataset slug and must not be another adapter's
dataset (`Registry.validate!` refuses both); a dataset slug always wins the
lookup. `list` and the unknown-dataset error show the alias beside its dataset.

The closing line reports the units the mode counts: records written, skipped,
failed and unindexed for an `:enumerable` dataset, and the files its sources
wrote for a `:passthrough` one (`crawled ogc: 1295 files written by 1 of 1
source(s), 0 failed, 0 unindexed`).

## `list`

Prints the datasets this gem can populate — dataset slug, display name, source,
index name, prune policy. Spec-only adapters (the reference fixture adapter) are
hidden unless `--all` is given. An adapter that also answers to a repository slug
shows it beside its dataset (`bipm-metrologia (rawdata-bipm-metrologia)`).

## `crawl <DATASET>`

Runs the pipeline for the dataset and writes the output repository (the current
directory unless `--output` says otherwise).

### Uniform flags

| flag | default | what it does |
|---|---|---|
| `--output DIR` | `.` | the output repository root; records go to `DIR/data`, the index to `DIR/` |
| `--limit N` | — | crawl at most N records. A partial crawl prunes nothing. In `:passthrough` mode N bounds the *sources*, and no flavor fetcher has a limit of its own |
| `--resume` | off | skip records already fetched today (restart an interrupted crawl) |
| `--skip-existing` | off | skip any record whose data file exists |
| `--force` | off | rewrite records already on disk, let the prune guard delete, and rebuild the index whatever the crawl wrote (see **A crawl that changed nothing** below) |
| `--[no-]prune` | the adapter's `prune` policy | delete records a complete crawl did not see. `--no-prune` never deletes — neither the records the crawl saw nor the ones it did not (`prune_unwritten`). Unset, the flag *is* the adapter's declaration (`prune :none` deletes nothing), which is what its repository's own crawler did. In `:passthrough` mode this reaches the flavor's fetcher, which owns the deletion |
| `--workers N` | 4 | concurrent fetch workers |
| `--delay SECONDS` | the adapter's `delay`, else 0.5 | minimum seconds between request *starts*, shared by every worker |
| `--rows-file PATH` | — | cache the enumerated rows at PATH, or read them back |
| `--since DATE` | — | crawl only records updated on or after DATE (`YYYY-MM-DD`) |
| `--index-name NAME` | the adapter's | publish the index under this base name |
| `--[no-]index` | on | build the index after the crawl; `--no-index` writes records only |
| `--dry-run` | off | write nothing at all; report what the crawl would do. In `:passthrough` mode no source runs, and each one is logged with its prune state and output directory. In `:enumerable` mode the crawl still enumerates and fetches — only the writes are skipped, because a per-record `fetch` has no dry-run of its own |

### Adapter flags

An adapter's own `extra_options` are declared onto the command for that
dataset: `relaton-fetch cen --help` lists the uniform flags plus CEN's own
(`--committee …`, `--rows-file …`). Their values reach the adapter as
`ctx.options.extra`.

### Positional arguments and secrets

An adapter may declare positional arguments, in order.
`relaton-fetch crawl <DATASET> --help` prints them:

```
Positional arguments (in this order):
  MODE              full or top_up
  TOKEN [secret] (required)  the access token
```

They come after the dataset and before the flags, and are reached through
`ctx.positional("TOKEN")`. `secrets.args` arrives from the shared workflow as
one space-separated string, so each trailing word is split on whitespace before
it is dealt to the declared positionals in order. A `secret` value is masked
(`***`) in every log line, annotation and report; it never appears in
`crawl-report.json` (only its argument's name does).

A missing `required` positional fails the command before anything runs.

A positional may declare the **shape** of its value (`match:`, printed in the
help as `matching …`), and a word that does not match it is passed over to the
next declared argument:

```
Positional arguments (in this order):
  SOURCE (matching ^iso-open-data(-all)?$)  iso-open-data (skip when the feed is unchanged) or iso-open-data-all (rebuild from scratch)
  GITHUB_TOKEN [secret]  the token unparseable ids are reported to GitHub with
```

Two jobs that does: **iso**'s scheduled run passes the token alone (its `args`
is empty), which must not be read as its optional source name; and a word that
claims to be **ieee**'s PAT and is not one is nobody's — the argument stays
missing and a `required` one fails the command, which is the repository's own
`abort unless token.match?(TOKEN)` as a declaration.

## `index <DATASET>`

Rebuilds the dataset's index over `data/` without crawling:
`index-vN.yaml`, its `.zip`, its `.release.json`, and the `index-v1` when the
adapter derives it. Unindexable ids are printed and listed, not fatal.

`index` always rebuilds. A dataset that declares `skip_unchanged_index true`
(iso) leaves the committed index alone after a crawl that changed nothing — but
that decision belongs to a *crawl*, and this command is the operator's own
rebuild: it never consults the skip, so `relaton-fetch index iso` is how a
committed index is refreshed without waiting for the feed to change.

## A crawl that changed nothing

Most scheduled **iso** runs write nothing at all: the feed's `Last-Modified`
short-circuits the fetch (`Done in: 0 sec`), while an index rebuild over 80,000
records costs 15 to 17 minutes. The adapter therefore declares
`skip_unchanged_index true`, and the pipeline skips the build when — and only
when — it can prove the committed index still covers the corpus:

* nothing was written, pruned, refused or failed this run, and
* the committed index names exactly the records the dataset indexes, with a
  release manifest that agrees on the row count.

```text
index not rebuilt: the crawl wrote and pruned nothing, and the committed
index-v2.yaml already covers the corpus (80,412 rows); --force or
`relaton-fetch index iso` rebuilds it
```

Anything else rebuilds as before: a record added, removed or renamed, a missing
or unreadable index, a manifest that disagrees, a failure. `--force` rebuilds
whatever the crawl wrote. What the proof cannot see is a designation that stopped
parsing since the last build (a pubid change over a byte-identical corpus) —
`--force` or `relaton-fetch index <DATASET>` settles that.

## `check <DATASET>`

Round-trips every record under `data/` through the dataset's model
(`Item.from_yaml(yaml).to_yaml == yaml`), reports the file and the field of
every mismatch with a line diff, and exits 1 if any record failed.

`--glob GLOB` narrows the check (default `data/*.{yaml,yml}`).

## `version`

Prints `Relaton::Fetch::VERSION` (`0.0.0` — unreleased).

## Environment

| variable | meaning |
|---|---|
| `GITHUB_RUN_ID`, `GITHUB_RUN_ATTEMPT`, `GITHUB_SHA`, `GITHUB_REPOSITORY`, `GITHUB_WORKFLOW` | the run's identity in `provenance.json` and the report; a local run gets a clock-derived id and `relaton/relaton-data-<dataset>` |
| `GITHUB_ACTIONS` | when set, warnings and errors are also emitted as `::warning` / `::error` annotation lines |
| `RELATON_FETCH_LOG_LEVEL` | `debug`/`info`/`warn`/`error` (default `info`) |
| `RELATON_FETCH_COMMAND` | overrides the `crawler` string provenance records |
| `RELATON_FETCH_THROTTLE_BASE`, `RELATON_FETCH_THROTTLE_MAX`, `RELATON_FETCH_THROTTLE_GIVEUP` | the governor's ladder (defaults 60 s, 900 s, 5 rounds) |
