# JIS (dataset `jis`)

`Relaton::Fetch::Adapters::Jis` populates `relaton/relaton-data-jis` — the JIS
catalogue plus the WES standards Webdesk sells beside it (relaton-jis#18) — from
the Japanese Standards Association's Webdesk site.

It is a **wrapped** dataset (`mode :passthrough`): `Relaton::Jis::DataFetcher`
does the whole crawl and writes `data/` and `index-v2.yaml` itself. It is the
fleet's example of a crawl that must **refuse to publish an empty corpus**.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"jis"` | `relaton-data-jis` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"jis"` | the fetcher takes no source name; this is the pipeline's name for the session it holds |
| `pubid_flavor` | `:Jis` | `Pubid::Jis::Identifier` |
| `item_class` | `Relaton::Jis::Item` | the model a record round-trips through |
| `source_url` | `https://webdesk.jsa.or.jp/books/` | what the fetcher reads |
| `default_prefix` | `"JIS"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Jis::DataFetcher.fetch(prune: true)
rows = IndexV1.write
abort "… refusing to publish an empty corpus" if rows.nil?    # -> #validate_corpus
```

Two lists, read one after the other because Webdesk keeps **one open list in the
session** (the list page and its `getAddList` paging read whichever list was
opened last, and `getAddList` ignores its `search_type`): the JIS search, then the
JWES group list. A ten-minute session refresh re-opens the current list.
Documents are queued to a five-thread pool; a document that will not fetch after
five tries is recorded as failed, and the fetcher's own `prune_unwritten` then
deletes **nothing** for that run.

## The refusal, and the legacy index

`validate_corpus` raises `Errors::ValidationError` when the run fetched nothing,
before any index is built. The reason is ordering: by the time the legacy index is
derived, the fetcher has already pruned, so a crawl that carried on would publish
the removal of the whole corpus and an empty index over it — unattended, with no
operator action. The fetcher already raises when one of Webdesk's lists does not
open (a failed initial POST to `webdesk.jsa.or.jp` makes `fetch` return early);
this catches the run that opened them and came back empty.

`index-v1.yaml` is then rebuilt from the `data/` the fetch just wrote, keyed on
each record's primary docidentifier — the same string the fetcher parsed into the
v2 row. That rebuild is exact: on the 2026-09-10 data all 21,496 v1 row ids are
the primary docidentifier of their document. A corpus with **no** usable id at all
is a broken read rather than a broken crawl, and it fails the same way.

## Politeness

The pipeline's pacer and governor see none of this crawl — the fetcher paces its
own session — which is the trade a wrapped dataset makes.

## Quirks

* **WES records ride the same dataset.** Webdesk sells the Japan Welding
  Engineering Society's standards next to JIS, so `Relaton::Jis` routes `WES`,
  crawls it and indexes it in this same `index-v2`. A WES page names no drafting
  body, so the scraper makes JWES the author and publisher, and the docidentifier
  type is `WES`.
* **The JIS grammar has no WES doctype**, so a WES record takes the JIS value of
  its form.
* **Merge order matters historically:** this data repository resolves `relaton`
  from `main` on every run, so the v1 rebuild had to land before the gem stopped
  writing v1. Both sides are settled now.
* **Pruning is the fetcher's**, with one addition of its own: `prune_unwritten`
  deletes nothing when any document failed to fetch, which is stricter than the
  shared ratio guard.

## Running it

```sh
bundle exec relaton-fetch jis --output /tmp/relaton-data-jis --dry-run
bundle exec relaton-fetch jis --output /tmp/relaton-data-jis
```
