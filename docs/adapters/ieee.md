# IEEE (dataset `ieee`)

`Relaton::Fetch::Adapters::Ieee` populates `relaton/relaton-data-ieee` (about
12,800 records at the 2026-12 census) from the **private**
`ietf-tools/ieee-rawbib` repository: one raw XML — or a zip of them — per
document, which `Relaton::Ieee::DataFetcher` converts into `data/`.

It is a **wrapped** dataset (`mode :passthrough`) over a private clone: the
adapter obtains the checkout with the token the workflow passes, the fetcher
reads it and writes `data/`, and the pipeline builds the pubid `index-v2` (the
flavor's own `build_index` did that in the repository). The adapter owns the two
guards the repository's `crawler.rb` wraps the fetch in.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"ieee"` | `relaton-data-ieee` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"ieee-rawbib"` | the fetcher ignores its source argument (it reads the checkout); this is the one bulk source's name, and the checkout's |
| `pubid_flavor` | `:Ieee` | `Pubid::Ieee::Identifier` |
| `item_class` | `Relaton::Ieee::Item` | the model a record round-trips through |
| `source_url` | `https://github.com/ietf-tools/ieee-rawbib` | the private dataset |
| `default_prefix` | `"IEEE"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index; `index-v1` is not built — the v2 reader reads `index-v2` from this branch |
| `derives_v1` | `false` | see above |
| `prune` | `:none` | see below |
| `positional` | `"TOKEN"`, `secret: true`, shaped `/\A(?:gh[pousr]_\|github_pat_)\w+\z/` | see below |

## The crawl it wraps

```ruby
token = ARGV.last.to_s
abort "…" unless token.match?(TOKEN)                  # a GitHub PAT, or nothing
output, status = Open3.capture2e("git", "clone", "--depth", "1", "--quiet",
                                 "https://oauth2:#{token}@github.com/ietf-tools/ieee-rawbib.git",
                                 "ieee-rawbib")
$stderr.print output.gsub(token, "***")               # git prints the URL it failed on
FileUtils.rm_rf("data")                               # only once the source is present
Relaton::Ieee::DataFetcher.fetch
abort "…" if Dir["data/*.yaml"].empty?
Relaton::Ieee::DataFetcher.build_index(dir: "data", index_file: "index-v2.yaml")
ensure FileUtils.rm_rf("ieee-rawbib") if cloned
```

The clone (`prepare`) → the wipe → the fetch → the empty-corpus abort
(`validate_corpus`) → the checkout removed (the fetch's `ensure`) → the index
(the pipeline's).

## The token: a shaped secret

The Crawler workflow passes a PAT that can read the private dataset
(`secrets: args: IEEE_RAWBIB_TOKEN`) as the last argument. It is the `TOKEN`
positional, `secret: true` — replaced by `***` in every log line, annotation and
report the context writes — and **shaped**: a word that is not a PAT is nobody's,
so a dispatch whose `args` carries something else never starts a clone with it
(the repository's `abort unless token.match?(TOKEN)`, as a declaration), and
`prepare` refuses the crawl by name when a clone is needed and no token arrived.

The token travels in the clone URL, which git prints when it fails. So the
command is logged with the **public** URL, and git's own output goes through
`ctx.mask` before it reaches the log; the crawl-report and provenance record
that a `TOKEN` was given, never its value.

## A checkout that is already there is used as it is

A local run reads a private dataset from a clone or a symlink already in the
output root: nothing is cloned, nothing is deleted of it, and no token is
needed. Only a checkout **this run** made is removed — as soon as the fetch has
read it, in the fetch's own `ensure`, so an aborted crawl (an empty `data/`)
leaves none behind either. A clone the crawl made must not survive in the
working tree of a public repository.

## The two guards

* **The wipe comes after the clone.** A failed clone fails the crawl before
  `data/` is touched — otherwise the shared workflow would commit the deletion
  of every document. The bare `rm index*` the repository ran beside the wipe is
  gone by design: it would have deleted any `index*.rb` next to the crawler
  (relaton-data-bipm hit that bug), and the pipeline rewrites the index files it
  publishes from scratch.
* **An empty `data/` fails the job** (`validate_corpus`), for the same reason: a
  source with no usable file must not publish an empty corpus as the dataset.

## The index key is the flavor's own

`parse_pubid` applies the acceptance test the flavor's `build_index` does: a
designation is indexed only if it parses **and** its structured id round-trips
through the index's own serialization — an id that would break the all-pubid
index the consumer deserializes and number-sorts is skipped and listed instead.
At the 2026-12 census every one of the 12,831 published designations passes, so
the rebuild and the flavor's own index agree on the whole corpus.

## Running it

```sh
bundle exec relaton-fetch ieee --output /tmp/relaton-data-ieee --dry-run
bundle exec relaton-fetch ieee <token> --output /tmp/relaton-data-ieee
```

`--dry-run` clones nothing, deletes nothing and writes nothing. Without a token,
a checkout already in the output root is used; otherwise the crawl refuses to
start.
