# XSF (dataset `xsf`)

`Relaton::Fetch::Adapters::Xsf` populates `relaton/relaton-data-xsf` from the
XMPP Standards Foundation's XEP index.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Fetch::Fetchers::Xsf`
does the whole crawl (it reads the reference list at `xmpp.org/extensions/refs/`,
fetches each XEP and converts its XML with `Relaton::Bib::Converter::BibXml`, and
writes `data/` plus `index-v2.yaml` itself). Like JIS, it refuses to publish an
empty corpus.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"xsf"` | `relaton-data-xsf` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"xsf"` | the fetcher takes no source name; this is the pipeline's name for the reference list it reads |
| `pubid_flavor` | `:Xsf` | `Pubid::Xsf::Identifier` |
| `item_class` | `Relaton::Xsf::Item` | the model a record round-trips through |
| `source_url` | `https://xmpp.org/extensions/refs/` | what the fetcher reads |
| `default_prefix` | `"XEP"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Fetch::Fetchers::Xsf.fetch(prune: true)          # what crawler.rb does today
rows = IndexV1.write
abort "No documents fetched; …" if rows.nil?          # -> #validate_corpus here
```

One page of links, then one request per XEP. A XEP that will not parse is warned
about and the crawl continues; the index is saved at the end.

## The refusal, and the legacy index

An upstream markup change is enough to make the reference list yield no XEP, and
by the time any index is built the fetcher's own prune has already run — so a run
that carried on would publish the removal of the entire corpus, unattended.
`validate_corpus` raises before anything is written, and `derive_v1_rows` refuses
a corpus that produced no usable id at all. `IndexV1.write` declining was never
protection on its own: it only left the deleted `index-v1.yaml` unwritten, while
the workflow's `git add -u data/` still committed the deletions.

`index-v1.yaml` is rebuilt from `data/`, keyed on the primary docidentifier (or
the first one, when none is marked primary) — the same rule as the fetcher's own
`save_doc`, and trivial for XSF: an XEP identifier is a publisher and a number
with no edition, date or part, so there is nothing to split out.

## Quirks

* **The legacy index holds documents the grammar does not read.** The crawled
  source carries the XMPP repository's `README` and its `xep-xxxx` template,
  which reach the indexer as `XEP README` and `XEP xxxx`. They are rows in
  `index-v1` — a released consumer looks those two up today — and were left out
  of `index-v2` by older pubids, which rejected them; current pubid parses both,
  so v2 carries them too. `index-v1` is deliberately **not** derived from v2
  here: it always holds every document.
* **The cost of that is a restated rule**: `derive_v1_rows` repeats the fetcher's
  id rule in a second place, where it can drift. The repository's own helper
  accepted the same trade, and the shared example's row-for-row assertion is what
  catches a drift.
* **Pruning is the fetcher's**: `prune: true`, its own 90% ratio guard,
  `prune_unwritten` off, no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch xsf --output /tmp/relaton-data-xsf --dry-run
bundle exec relaton-fetch xsf --output /tmp/relaton-data-xsf
```
