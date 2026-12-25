# The data-repo contract

What a `relaton-data-*` repository looks like after a `relaton-fetch` run, and
who owns what. This is the producer half of
`relaton/relaton`'s `docs/data-repository-format.adoc` (the consumer half).

## Layout

```
relaton-data-<dataset>/
├── data/
│   ├── <slug>.yaml              one Relaton record per file
│   └── <sub>/…                  when a source writes a subdirectory (iec: data/projects)
├── index-vN.yaml                the machine index (structured pubid rows)
├── index-vN.zip                 the artifact consumers download
├── index-vN.release.json        the release manifest
├── index-v1.yaml / .zip         the legacy string-id index, only when `derives_v1`
├── provenance.json              which revision produced the corpus, when, by which run
├── crawl-report.json            the run's counts, timings, failures, unindexed ids
├── tombstones.yaml              the documents a prune removed
├── .relaton-fetch-stage.txt     every path the run produced
└── .github/workflows/…          Cimas-managed (crawler, deploy, keep-alive, check-index)
```

## Who owns what

The gem owns the run's artifacts. The shared crawler workflow
(`relaton/support/.github/workflows/crawler.yml`) keeps **only** three things:

| owner | files / steps |
|---|---|
| **the gem** (`relaton-fetch`) | `data/*`, `index-vN.yaml`, `index-vN.zip`, `index-vN.release.json`, `index-v1.*` (when derived), `provenance.json`, `tombstones.yaml`, `crawl-report.json`, `.relaton-fetch-stage.txt` |
| the shared workflow | `skip_commit`, the "branch moved" guard, `git push` |

There must be exactly **one** writer of `tombstones.yaml`: the workflow derives
tombstones from deleted paths at `HEAD`, the gem from its prune ledger — two
writers of the same file is a conflict, not a redundancy. The gem's ledger
wins; the workflow's provenance/tombstone/manifest/zip steps are retired in
the migration wave (this scaffold is the gem side; the workflow change is a
later wave).

`.relaton-fetch-stage.txt` is how the workflow stages what the gem produced
without knowing the dataset: one repo-relative path per line — the changed
records, the index artifacts, provenance, the report, tombstones, and whatever
the adapter declared in `commit_paths` (or staged itself in `after_crawl`).
The workflow can `xargs git add < .relaton-fetch-stage.txt`. It exists because
`echo data/* | xargs git add` cannot see a dotfile (the digest ledger
`data/.digests.yaml`) and knows nothing about `last_modified.txt`,
`cellar-since.txt` or `current.yaml`.

## Index naming

The index base name (`index-v2`, `index-v3`, …) is the adapter's `index_name`
declaration; `--index-name` overrides it for one run. Rules:

* The version number encodes the index **structure**, not the data
  (`v1` = plain string ids, `v2` = structured pubid hashes).
* The zip's single entry is the yaml at its bare basename
  (`index-v2.zip` → `index-v2.yaml`) — the layout the relaton consumer reads.
* A row is `{ id: <pubid hash>, file: data/<slug>.yaml }`, exactly two keys.
  `file` is relative to the repository root.
* An id the pubid class cannot parse is **warned about and listed**, never
  fatal: the record stays in `data/`, unindexed, and appears in
  `crawl-report.json` (`lists.unindexed`). No index at all (a missing
  `index_name`) is an `IndexBuildError`.
* `derives_v1 true` also builds `index-v1.yaml`/`.zip` from the records'
  primary docidentifiers. **Leave it false on a dataset whose `index-v1.yaml`
  is committed and frozen** (cie, itu-r, nist, ids): the IndexBuilder never
  deletes or rewrites a committed `index-v1` it was not asked to derive.

## Index row order

A row's **set** is the corpus; a row's **order** is the producer's, and a
rebuild must not reshuffle it. Consumers read it: a lookup can answer several
rows of one document (every edition of PLATEAU handbook `#00` shares the number
`0`, `CCSDS 100.0-G-1` shares `100` with its `-S` supplement), and a consumer
that takes the first match reads whichever the file lists first.

The contract, in one line each:

* **Rows are ordered by the narrowing key** — the base document's number, the
  expression `Relaton::Index` sorts and binary-searches on. The file stays in
  that order, so a consumer's search narrows instead of scanning.
* **Rows that share a key keep the order the index already carries.** That order
  is the producer's: the rows a flavor fetcher wrote itself (3gpp, ccsds,
  plateau, iana, ecma, w3c write `index-v2` before the pipeline rebuilds it),
  or — for a dataset whose index this builder alone writes — the last build's,
  which came from the same place. `relaton-data-plateau` therefore keeps a
  handbook's editions **newest first** (6.0 ahead of 1.0) and
  `relaton-data-ccsds` keeps a document **ahead of its supplement**, exactly as
  both repositories published them before the cutover.
* **A row the index did not carry keeps the order the adapter declared**
  (`index_paths`: `data/`, plus a curated static tree), and lands after the
  published rows of its own key. A first build over an empty repository is all
  declared order.
* **Order is not a publication decision.** The pipeline never drops or adds a
  row for the sake of order, and `add_or_update` still replaces the row of an
  equal key — the record that must win is the one the adapter indexes last.

Sorting by pubid alone cannot keep this: Ruby's `sort_by` is not stable, so rows
of one number come out in whatever order the sort leaves, and the `data/` walk
that feeds it is alphabetical — `plateau-handbook-00-10.yaml` sorts ahead of
`plateau-handbook-00-60-with-appendix.yaml`, and `ccsds-100-0-g-1-s.yaml` ahead
of `ccsds-100-0-g-1.yaml`. That is the reshuffle the W4 cutover found (plateau
`#00` answered 6.0, then 1.0), and why `IndexBuilder` writes the file itself
instead of `Relaton::Index::Type#save`.

`index-v1` is written in the order the adapter derives its rows, and a pubid-less
save keeps it — which is what makes a derived `index-v1.yaml` byte-identical to
the one the repository's own builder writes (ccsds pins that).

## `index-vN.release.json`

Written beside the zip; mirrors the manifest step of relaton/support's shared
crawler workflow, so a gem-produced repository and a workflow-produced one
carry the same record beside the same artifact.

```json
{
  "version": 1,
  "index": "index-v2",
  "sha256": "41fe71ce…",
  "bytes": 748,
  "count": 52,
  "generated": "2026-11-23T09:06:55Z",
  "source_revision": "3e97517b…",
  "run_id": "45143933260",
  "repository": "relaton/relaton-data-adobe"
}
```

`index` is the base name (fetch `"#{index}.zip"`); `sha256` + `bytes` are the
content address and size of the zip; `count` is the rows written.

## `provenance.json`

```json
{
  "repository": "relaton/relaton-data-adobe",
  "workflow": "Crawl",
  "run_id": "45143933260",
  "run_attempt": "1",
  "source_revision": "3e97517b…",
  "crawler": "bundle exec relaton-fetch adobe",
  "crawled_at": "2026-11-23T09:06:55Z"
}
```

## `crawl-report.json`

```json
{
  "version": 1,
  "dataset": "cen",
  "repository": "relaton/relaton-data-cen",
  "run_id": "45143933260",
  "source_revision": "3e97517b…",
  "started_at": "…", "finished_at": "…", "duration_seconds": 312.4,
  "counts": {
    "records_seen": 1200, "records_enumerated": 1200, "records_skipped": 0,
    "records_fetched": 1198, "records_unchanged": 0, "records_written": 1198,
    "records_failed": 2, "records_unindexed": 1, "records_pruned": 0,
    "prune_refused": 0, "collisions": 0, "sources_fetched": 0,
    "files_written": 0
  },
  "timings": { "total": 312.4 },
  "upstream_errors": { "UpstreamChanged": 1, "UpstreamError": 1 },
  "lists": { "failed": [ … ], "unindexed": [ … ], "pruned": [ … ], "collisions": [ … ] },
  "lists_truncated": [],
  "options": { "output": ".", "limit": null, "…": "…", "positionals": ["TOKEN"] },
  "http": { "requests": 4321, "retries": 7, "throttled": 0 },
  "pacing": { "gap": 0.5, "requests": 4321, "slept": 120.5, "throttle_rounds": 0,
              "throttled": 0, "gave_up": false }
}
```

`lists` are capped at 500 entries each and `lists_truncated` names the ones
that were cut. A `secret: true` positional appears **by name only** in
`options.positionals` — never its value (the context masks it out of every
line the report could carry).

## `tombstones.yaml`

```yaml
- id: en-13306-2017
  file: data/en-13306-2017.yaml
  tombstoned_at: '2026-12-25'
  run_id: '45143933260'
```

One entry per deleted file; publishing the same path again clears its entry.
A document that returns under a new file name keeps its marker (the
conservative direction).

## Rules

1. **Nothing is written outside the output directory.** The Store builds every
   path from its root and raises `ArgumentError` for a name or path that would
   escape it. A crawl is a guest in the data repository.
2. **A reader never sees a half-written file.** Every write goes to a
   temporary file in the same directory and is renamed into place.
3. **A partial crawl deletes nothing.** Only a complete crawl prunes;
   `:guard` refuses more than 10% deletion without `--force`.
4. **An unparseable id is reported, never dropped** — the record stays, the
   index skips it, the report lists it.
5. **`--dry-run` writes nothing at all.**

## Index-only datasets

Some repositories' `crawler.rb` never crawls: it rebuilds the indexes over
`data/` and nothing else, because the record crawl is a separate tool the
repository keeps (`exe/easc-fetch`, `exe/gost-fetch`, `exe/iala-fetch`,
`exe/oiml-fetch` and its `bin/*`, `backfill/*`). Their adapters declare
`mode :index_only`:

| adapter | the crawl tool that stays in the repository |
|---|---|
| `Adapters::Easc` | `exe/easc-fetch` (the MGS portal search, document page, cover-page OCR) |
| `Adapters::Gost` | `exe/gost-fetch` (the KSM catalogue, document page, cover-page OCR) |
| `Adapters::Iala` | `exe/iala-fetch` (product pages, the Technical Documents Catalogue, `--pdfs`), `backfill/*` |
| `Adapters::Oiml` | `exe/oiml-fetch`, `exe/spider_caco3_full`, `exe/patch_from_caco3`, `bin/*`, `backfill/*` |

Two index-only repositories have **no crawl at all** — `crawl false`, so
neither `prepare`, `enumerate` nor `after_crawl` runs and the run is only the
index build:

| adapter | what the run owns |
|---|---|
| `Adapters::Iho` | the tri-index: pubid v2 `index-v3` built in-process (the record's edition on its component's edition slot), and the legacy string `index-v1` plus pubid-v1-hash `index-v2` written by the repository's `crawler_legacy.rb` child under `Gemfile.legacy` (the pipeline rewrites `index-v1` from its rows and publishes `index-v2`'s zip and manifest with `IndexBuilder#publish`) |
| `Adapters::Bsh` | one `index-v2` over ten hand-curated records; `data/series.yaml` is an identifier-scheme inventory, not a record, and `index_paths` keeps it out of the index |

What the run owns, and what it promises:

* `enumerate` yields nothing **by design** and `fetch` is never called; the run
  is `prepare` → the index build → provenance, the report and the stage file →
  `after_crawl`. `--dry-run` writes nothing at all; `--no-index` writes the
  run's own record and no index.
* **Nothing under `data/` is written, renamed or deleted**, whatever the prune
  policy says: an index-only run enumerated nothing, so every record on disk
  would read as an orphan. `prune_documents` returns before looking. The index
  mirrors `data/` exactly — a record the crawl tool removed drops out of the
  index on the next run, which is the repository's own `remove_all`-then-rebuild
  behaviour.
* Both indexes are the pipeline's: `index-v2` (`derives_v1` beside it, since
  each of the four repositories publishes an `index-v1` and rebuilds it on
  every run — none is frozen). A designation the pubid grammar cannot read is
  left out of `index-v2` and kept in `index-v1`: reported, never dropped.
* `.relaton-fetch-stage.txt` lists the index artifacts and **no record**: the
  shared workflow stages `data/` its own way after the crawl tool ran. The
  order in a repository's workflow is therefore the crawl tool first, then
  `bundle exec relaton-fetch <dataset>`.

Folding the crawl tools into their adapters (so one command does both, and the
 crawl runs under the shared pacing, store and index) is a later wave: each
 tool is a self-contained fetcher (`<Flavor>Fetcher::Scrape` with its own
 sources, PDF cache and cover-page OCR) and ports the way `adobe`, `cen` and
 `bsi` did.

## Raw-data sources

One source is **not a Relaton dataset**: `relaton/rawdata-bipm-metrologia`
(private) publishes raw JATS XML, not records — no pubid flavor, no flavor
model, no index. Its adapter, `Adapters::BipmMetrologia` (dataset
`bipm-metrologia`), is `:passthrough` with no `sources` (one bulk unit: the
download, the MD5 check, the wipe of `data/` and the nested-zip extraction) and
declares `prune :none`; the run still writes provenance, the report and the
stage file, and counts the extracted files as `files_written`.

The repository does **not** follow the `relaton-data-<slug>` pattern the shared
crawler workflow derives its dataset from, so its adapter also declares
`repo_slug "rawdata-bipm-metrologia"`: the repository's own name resolves to the
adapter, and a caller may still pass the dataset (`bipm-metrologia`;
relaton/support#128). `NIST-Tech-Pubs` is the other oddly named repo — and it is
not hosted here at all (below).

## Not hosted here

* **`rfcs` and `rfcsubseries` are FROZEN — no adapter, and no
  `relaton-fetch` line in their Gemfiles.** Their `Relaton::Ietf::DataFetcher`
  is the legacy split gem's (branch `lutaml-integration`), which writes
  `index-v1`; the monorepo constant of the same name writes `index-v2`. One
  gem cannot carry both, and both repos are already `ingest: false`
  (superseded by `relaton-data-ietf`) while every released relaton still reads
  their `index-v1` — so migrating them is a behaviour change, not a port.
  Freeze and retire per the note in relaton/support's `configs.yml`.
* **`NIST-Tech-Pubs` is not hosted here.** It uploads an artifact to
  `nist-pages` from its own workflow rather than committing; it is not on the
  shared pipeline and has no adapter.
* **`relaton-data-sdo`** is an organizations/logo manifest, not a document
  index; no adapter.
