# EU (dataset `eu`)

`Relaton::Fetch::Adapters::Eu` populates `relaton/relaton-data-eu` from the EU
Publications Office's CELLAR SPARQL endpoint (`publications.europa.eu/webapi/rdf/
sparql`, CELEX sector 3: regulations, directives and decisions — about 185,000
records at the 2026-12 census).

It is a **wrapped** dataset (`mode :passthrough`) whose **source is chosen per
run**: `Relaton::Eu::DataFetcher.fetch("eu-cellar", prune: true)` is the full
crawl and the only run that prunes; `fetch("eu-cellar-updates")` is the daily
run over the works CELLAR changed since the last one, and it *refuses*
`prune: true`. The adapter declares what the dataset is, decides which of the
two this run is, and keeps the cursor the next run reads.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"eu"` | `relaton-data-eu` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` per run |
| `sources` | `"eu-cellar"` | the full crawl; `eu-cellar-updates` is named by `#source_for` for an update run |
| `pubid_flavor` | `:Eu` | `Pubid::Eu::Identifier` |
| `item_class` | `Relaton::Bib::Item` | EU items are plain `Relaton::Bib::ItemData` — the flavor has no Item of its own, and its processor reads a record through `Relaton::Bib::Item` |
| `source_url` | the SPARQL endpoint | no key |
| `default_prefix` | `"EU"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index; there is no `index-v1` |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | `prune: true` reaches the fetcher on a full run, behind its own 90% guard |
| `positional` | `"MODE"` | `full`, `updates`, or nothing (the rule below) |
| `commit_paths` | `"cellar-since.txt"` | see below |

## The crawl it wraps

```ruby
mode = case ARGV.first
       when "full" then :full
       when "updates" then :updates
       when nil, ""
         !File.exist?("cellar-since.txt") || Time.now.utc.day == 1 ? :full : :updates
       else abort "Unknown argument `#{ARGV.first}`, expected `full` or `updates`"
       end
FileUtils.rm Dir.glob("index-v*.{yaml,zip}") if mode == :full
mode == :full ? fetch("eu-cellar", prune: true) : fetch("eu-cellar-updates")
system "git", "add", "--", "cellar-since.txt"
```

* **Full (`eu-cellar`)** — every year from 1952, 247 pages for about 213,400
  works, 1.5 to more than 4 hours (each document carries a title in up to 24
  languages). `data/` is **kept**: `prune: true` deletes the files this run did
  not write (repealed or re-keyed acts), but only when the run wrote at least
  90% of the existing corpus, and a page that keeps failing raises before the
  index and the cursor are written — so a failed crawl leaves `data/` as it was.
  The index files are removed first (an update run adds to the index; a full run
  replaces it).
* **Updates (`eu-cellar-updates`)** — the works CELLAR changed since seven days
  before the last finished run, 1 to about 12 pages. It cannot see a work CELLAR
  deleted, which is why the full crawl still runs monthly. It is handed
  `prune: false` whatever `--prune` says: the fetcher raises `ArgumentError`
  otherwise, because pruning would delete every other act.

Both write `cellar-since.txt`, the start time of the run. The fetcher writes the
index and the cursor relative to the working directory, as the repository's own
crawler runs from the repository root — so the call is made from the output
root, whatever directory the crawl was started in.

## Which run this is

The `MODE` positional says — `full` or `updates`; anything else is refused, as
`crawler.rb` aborts. With **no argument**, which is what the daily cron passes,
the dataset decides:

* a **full** crawl when `cellar-since.txt` is missing (a new repository), or on
  the first day of the month (UTC);
* an **update** run on every other day.

So the daily cron gives a monthly full crawl with daily updates between, and
needs no per-repository workflow template: the `data-eu` caller's `full`
checkbox becomes a plain `args: full`, which the rule makes redundant on a
schedule. The decision is made once per run (`prepare` remembers it), because
the fetch itself writes the cursor the rule reads.

`complete?` is **false on an update run**: it saw the works CELLAR changed, not
the catalogue, so nothing in the pipeline may delete on its account.

## The index wipe is narrower than the repository's

`crawler.rb` removed `index-v*.{yaml,zip}` — already narrower than `index*`,
which also matches a Ruby source named `index*.rb` next to the crawler
(relaton-data-bipm hit that bug). The adapter removes only the index this
dataset publishes (`index-v2.{yaml,zip}`): the pipeline never deletes a
committed `index-v1`, whatever a repository's glob would have matched. This one
commits none, so the two agree on the repository today.

## The cursor file

`cellar-since.txt` is read by the next update run (and by the rule above). The
shared workflow stages `data/` and `index*.yaml` and nothing else, so
`crawler.rb` ran `git add` itself; `commit_paths` puts it in
`.relaton-fetch-stage.txt`.

## The index row carries the ELI type subtype

CELLAR gives sector-3 works an ELI whose type segment names a **subtype** —
`reg_impl`, `reg_del`, `reg_financ`, `dir_impl`, `dec_del` — and `Pubid::Eu`
reads it off the ELI (`subtype`, pubid >= 2.0.46). The flavor's parser keys a
record on **that** parse (`Relaton::Eu::DataFetcher#parse_row` indexes
`parser.pubid`, which came from `@row["eli"]`), so a published row reads:

```yaml
- :id:
    _type: pubid:eu:directive
    number: '1'
    year: '2012'
    subtype: impl
  :file: data/eu-directive-2012-1.yaml
```

The subtype is **not identity** — an implementing act is numbered with its act
type and the Official Journal cites it as "Commission Implementing Regulation
(EU) 2016/1356" — so it never reaches the printed designation (`EU Directive
2012/1`) and pubid's `==` ignores it. A rebuild that keys each record on its
printed designation alone therefore files all of those acts under a subtype-less
row: at the first `relaton-fetch` crawl (relaton-data-eu `3c2ab595`) **19,393 of
184,775 rows lost their `subtype`**, every other key of every row byte-identical.

`index_pubid(pubid, item)` puts it back. The record still states the subtype —
`Relaton::Eu::Parser#docidentifier` writes the ELI it parsed as a `type: ELI`
docidentifier beside the printed one — so the adapter reads it back **off that
ELI, with pubid** (the reader that wrote it) and copies it onto the printed
parse. Nothing else is taken from the ELI parse: the print order
(`number_first`) is the act title's, and it stays the printed designation's own.

An act with no `ELI` docidentifier, and one whose ELI pubid cannot read (a
subtype it does not know — which the crawl reports as an error of its own), are
indexed on the printed designation alone, exactly as before.

## Quirks

* **No `Relaton::Eu::Item`.** Records are plain `Relaton::Bib::ItemData`; the
  adapter declares `Relaton::Bib::Item` as the model a record round-trips
  through, which is what the flavor's own processor uses.
* **A data file carries no `fetched:`** — `Bibliography#fetch_doc` sets it on
  read.
* **Every published designation parses today**, so the corpus holds no
  "reported, never dropped" case.

## Running it

```sh
bundle exec relaton-fetch eu --output /tmp/relaton-data-eu --dry-run   # the rule picks the source
bundle exec relaton-fetch eu full --output /tmp/relaton-data-eu        # ~4 h
bundle exec relaton-fetch eu updates --output /tmp/relaton-data-eu     # needs cellar-since.txt
```

`--dry-run` runs no source and writes nothing: it prints the source the run
would crawl, the prune state and the output directory.
