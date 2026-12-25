# IEC (dataset `iec`)

`Relaton::Fetch::Adapters::Iec` populates `relaton/relaton-data-iec` from the
IEC Harmonized API: the webstore catalogue (`/harmonized/publications`, about
33,000 records at the 2026-12 census) under `data/`, the in-development projects
(`/harmonized/projects`) under `data/projects`, and the repository's hand-kept
`static/` tree.

It is a **wrapped** dataset (`mode :passthrough`) with **two fetchers and one
tree**: `Relaton::Iec::DataFetcher` writes the publications and indexes them;
`Relaton::Iec::ProjectFetcher` — its subclass — writes the projects into
`data/projects` *without* indexing them (the publications tree and its machine
index stay publications-only; the API ingest picks the subtree up by glob). The
adapter declares what the dataset is, hands each fetcher its source and today's
options, and owns the legacy index and the two cursors.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"iec"` | `relaton-data-iec` |
| `mode` | `:passthrough` | two bulk `fetch` calls |
| `sources` | `"iec-harmonised-latest"`, `{ "iec-projects-latest" => "data/projects" }` | publications first — see below; the `MODE` positional replaces `latest` |
| `pubid_flavor` | `:Iec` | `Pubid::Iec::Identifier` |
| `item_class` | `Relaton::Iec::Item` | the model a record round-trips through |
| `source_url` | `https://api.iec.ch/harmonized/publications` | the Harmonized API |
| `default_prefix` | `"IEC"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:none` | see below |
| `positional` | `"MODE"` | `latest` (default) or `all` |
| `positional` | `"HAPI_KEY"`, `secret: true, required: true` | the OAuth client key (`IEC_HAPI_PROJ_PUBS_KEY`) |
| `positional` | `"HAPI_SECRET"`, `secret: true, required: true` | the OAuth client secret (`IEC_HAPI_PROJ_PUBS_SECRET`) |
| `commit_paths` | `"last_change.txt"`, `"last_change_projects.txt"` | see below |

## The crawl it wraps

```ruby
mode = ARGV.shift || "latest"
ENV["IEC_HAPI_PROJ_PUBS_KEY"]    = ARGV.shift
ENV["IEC_HAPI_PROJ_PUBS_SECRET"] = ARGV.shift
FileUtils.rm Dir.glob("index-v2*") unless mode == "latest"
Relaton::Iec::DataFetcher.fetch("iec-harmonised-#{mode}")
Relaton::Iec::ProjectFetcher.fetch("iec-projects-#{mode}", output: "data/projects")
Dir["static/*.yaml"].each { |f| index.add_or_update Pubid::Iec::Identifier.parse(…), f }
index.save
BUNDLE_GEMFILE=Gemfile.legacy bundle install --quiet
BUNDLE_GEMFILE=Gemfile.legacy bundle exec ruby crawler_legacy.rb      # index-v1
system("git", "add", "last_change.txt", "last_change_projects.txt")
```

The two fetchers share one OAuth client credential, one pagination and one
`lastChangeTimestampFrom` cursor each; a `latest` run queries from its cursor and
only adds, an `all` run rebuilds. Both write their cursor and the publications
fetcher its index relative to the working directory, as the repository's own
crawler runs from the repository root — so both calls are made from the output
root.

**Publications first, then projects**: an `all`-mode publications fetch wipes
`data/` wholesale (the fetcher's legacy no-prune path), and the projects fetch
writes into a subdirectory of it. That order is the `sources` declaration.

The `MODE` positional names the mode; the adapter refuses a word that is not
`latest` or `all` before anything is touched. The index wipe is the
repository's own, and only for `all`: the fetcher rebuilds its index from the
files it finds, and an `all` run has just emptied the tree they named.

## Positional arguments: a mode, then two secrets in one string

The shared crawler workflow runs `<fetch-command> <inputs.args> <secrets.args>`,
and this repository passes **two** secrets as one string:
`secrets.args: "${{ secrets.IEC_HAPI_PROJ_PUBS_KEY }} ${{
secrets.IEC_HAPI_PROJ_PUBS_SECRET }}"`, with `args` defaulting to `latest`. The
CLI splits each trailing word on whitespace and deals the words out to the
declared positionals in order, so

```sh
bundle exec relaton-fetch iec latest KEY SECRET
bundle exec relaton-fetch iec "latest KEY SECRET"     # the same crawl
```

are the same crawl. Both secrets are `secret: true` — replaced by `***` in every
log line, annotation and report; `crawl-report.json` records that `HAPI_KEY` and
`HAPI_SECRET` were given, never their values — and both are `required: true`:
the fetcher reads them with `ENV.fetch`, so a crawl started without them would
fail on the first page rather than look like a crawl that found nothing.

`prepare` applies them to the environment the fetcher reads (`prepare` and
`after_crawl` bracket the crawl; the previous values go back afterwards).

## The index covers publications and `static/`, never the projects

`index_paths` names `data/*.yaml` — the publications, non-recursive — then
`static/*.yaml`: the fetcher's own `rebuild_index` order, and exactly the trees
its index covers. `data/projects/` is deliberately left out, as the repository's
own index left it out: the projects are an API-ingest subtree, not part of the
machine index a released consumer downloads. (The pipeline's default would have
been recursive.)

## The legacy index is a pubid-v1 child process

`index-v1.yaml` is the index the released `relaton-iec` line reads, and its rows
are the flat hash pubid **v1** renders (`{publisher: "IEC", number: "60034",
part: "1", year: 2022}`). pubid v1 and the pubid v2 this gem runs on both define
`Pubid::Iec::Identifier`, so the repository's `crawler_legacy.rb` runs under its
own `Gemfile.legacy`, in a child process — the two commands `crawler.rb` issues:
the legacy bundle installed (it is not the bundle the crawl runs in), then the
script under `bundle exec`. `Context#run_subprocess` sets `BUNDLE_GEMFILE` and
unrolls the parent's bundle for both. The child reads only each record's primary
docidentifier string, over `data/*.yaml` and `static/*.yaml` — the same two
trees `index_paths` names.

A child that produced no row makes the derivation **decline**: nothing is written
and a published `index-v1.yaml` stays published, rather than being replaced by an
empty index. A child that *fails* fails the index build. The rows are handed to
the pipeline, which writes the file again from them — one writer for the index's
shape, and a rewrite that is byte-identical to the child's (pinned by the spec).

## A consolidated publication owns two index rows

Every publication whose designation wraps a **consolidated** edition — a VAP over
one (`CISPR 11:2015+AMD1:2016+AMD2:2019 CSV`), or a corrigendum over that VAP
(`IEC 60335-1:2001+AMD1:2004 CSV/COR1:2005`, where the edge sits one level
deeper) — 1,897 records at the 2026-12 census, is indexed **twice**, and always
has been:

```yaml
- :id:                                     # the legacy alias row
    _type: pubid:iec:vap-identifier
    base:
      _type: pubid:iec:consolidated-identifier
      identifiers: [… InternationalStandard, Amendment, Amendment]
    vap: [CSV]
  :file: data/cispr-11-2015+amd1-2016+amd2-2019-csv.yaml
- :id:                                     # what the designation parses to today
    _type: pubid:iec:vap-identifier
    base:
      _type: pubid:iec:consolidated-identifier
      relations: […]                       # `consolidates`, off the +AMD chain
      identifiers: […]
    vap: [CSV]
  :file: data/cispr-11-2015+amd1-2016+amd2-2019-csv.yaml
```

The second shape is what the designation parses to since pubid derived the
document graph's `consolidates` edge from the `+AMD` chain (pubid#806); the
first is what the same designation parsed to before that key existed. The
repository's indexer wrote a row per crawl and never removed the older one —
`Relaton::Index` files a row under its raw hash, which the derived edge changes,
and a `latest` run keeps the index it adds to — so a consumer reading either form
resolves the designation to the consolidated file.

A rebuild that keys **one row per record** keeps the second and drops the first:
the first `relaton-fetch` crawl (relaton-data-iec `fc2dae86`) took `index-v2`
from 35,046 rows to 33,149, the same 33,149 unique files. `index_aliases(item)`
puts them back: the alias is the parsed identifier with the derived edge removed,
which is exactly what a stored row that predates the graph key round-trips as
(pubid never re-derives a row read back off the wire, so the alias survives the
index's own materialization). A VAP over a **single** document (`IEC CA 01:2020
CSV`) never had a second row, and gets none. Row order is otherwise untouched:
an alias row is written straight after its record's own row.

## The cursors

`last_change.txt` and `last_change_projects.txt` are the change cursors both
fetchers read and write (`DataFetcher#save_last_change`). `crawler.rb` staged
them itself because the shared workflow stages only `data/` and `index*.yaml`;
`commit_paths` puts them in `.relaton-fetch-stage.txt`. Without them every run
would re-query from the same committed cursor.

## Quirks

* **Two gem lines, one repository.** The records and `index-v2` are pubid v2's;
  `index-v1` is pubid v1's, built by the repository's own script.
* **A consolidated publication is two `index-v2` rows**, not one — see above. The
  alias row is the designation's own pre-pubid#806 shape, and the row count of a
  complete index (35,046 at the 2026-12 census) is 1,897 more than its record
  count.
* **Nothing is pruned by the pipeline.** An `all` run wipes `data/` itself (the
  fetcher's no-prune legacy path); a `latest` run only adds.
* **The fetcher's own index key** falls back to a non-primary `IEC`-typed
  docidentifier where a record has no primary one; the pipeline's rebuild keys on
  the first docidentifier instead. Every published record carries a primary one
  today, so the two agree on the corpus.
* **Every published designation parses today**, so the corpus holds no
  "reported, never dropped" case.

## Running it

```sh
bundle exec relaton-fetch iec latest KEY SECRET --output /tmp/relaton-data-iec --dry-run
bundle exec relaton-fetch iec latest KEY SECRET --output /tmp/relaton-data-iec
bundle exec relaton-fetch iec all KEY SECRET --output /tmp/relaton-data-iec
```

`--dry-run` prints both sources, the prune state and the two output directories,
writes nothing, and therefore spawns no child. The two secrets are required
even for a dry run: the CLI refuses a crawl without them, before anything runs.
