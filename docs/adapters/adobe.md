# Adobe (dataset `adobe`)

`Relaton::Fetch::Adapters::Adobe` populates `relaton/relaton-data-adobe` from
Adobe's technical notes, specifications and character collections, published
across the Adobe Type Tools organisation's repositories and the PDF Association's
normative-references archive.

It is a **ported** dataset (`mode :enumerable`): the repository's own
`AdobeFetcher` tree (its `Docid`, `SourceEntry`, nine `Sources`, the
`PublicationFetcher`, the PDF downloader and the cover-page OCR/parser) is this
adapter now. Before the port, `crawler.rb` built only the two indexes; the crawl
itself was `exe/adobe-fetch`. Both halves are one adapter.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"adobe"` | `relaton-data-adobe` |
| `mode` | `:enumerable` | record at a time: one per publication |
| `pubid_flavor` | `:Adobe` | `Pubid::Adobe::Identifier` |
| `item_class` | `Relaton::Adobe::Item` | the model a record round-trips through |
| `source_url` | `https://github.com/adobe-type-tools/font-tech-notes` | the repository most records come from |
| `default_prefix` | `"ADOBE"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `true` | `index-v1` is the string docidentifier; released relaton v2 consumers still read it |
| `prune` | `:none` | see below |
| `extra_options` | `--source`, `--pdfs`/`--no-pdfs` (default on), `--pdfs-dir`, `--clone-dir` | see below |

## Enumeration

Nine sources, each a `Sources::<Name> < Sources::Base` subclass; adding a source
is adding one file and one entry in the adapter's registry.

| source | what it enumerates |
|---|---|
| `tech-notes` | the `font-tech-notes` git repository's `pdfs/` tree (`<number>.<Slug>.pdf`) |
| `pdf-standards` | the PDF Reference editions in `dc-acrobat-sdk-docs` |
| `norm-refs` | the notes and specifications ISO 32000-2 cites normatively — **curated**, so no network |
| `character-collections` | the Adobe-Japan1/KR/GB1/CNS1/Manga1 repositories |
| `character-sets` | the Latin, Cyrillic, Greek and Arabic script character sets |
| `xmp-specifications` | the three XMP Specification parts |
| `font-specifications` | the Glyph List and OpenType Feature File specifications (version and date read from the document) |
| `opentype-proposals` | the OpenType/Open Font Format proposal drafts |
| `pdf-library-sdk` | the PDF Library SDK documents under `docs/pdflsdk/` |

Everything but `tech-notes` is enumerated from the GitHub trees API through
`ctx.http`; `tech-notes` reads a clone.

`--source` restricts the crawl to named sources, comma-separated
(`--source norm-refs,pdf-standards`) — the repository's own repeatable
`--source`, spelled as one word because a CLI flag is one word.

## `fetch`

An entry's `Docid` (built from its number, its filename or its slug) is the
publication's identity; the record is built from the entry's metadata and the
Adobe flavor model. **By default** the PDF's first page is downloaded and
read (`pdftotext`, then the GLM-OCR fallback for scans) to refine the title, the
date, the edition and the copyright the curated metadata carries; the PDFs and
the OCR cache live under `<output>/pdfs` unless `--pdfs-dir` says otherwise.
`--no-pdfs` builds from the curated metadata alone — a partial record, kept
only for a crawl that is known not to rewrite what the cover pages state: the
committed corpus carries the cover-page fields (the legacy crawler never
re-fetched them, which is how a `--limit 20` cutover run thinned 16 records).
A dry run reads no PDF, whatever the flag says: the cache is a write.

## File names

The identifier's short code plus its version — `atn5014`, `adobe-arabic-1`,
`pdf-reference-1.7` — which is the published corpus's own naming.

## Quirks

* **The crawl never deletes.** The corpus is cumulative (the character
  collections and the normative references are curated), and a source that goes
  quiet is not a deletion. `prune :none` says the same.
* **`tech-notes` clones a repository.** Its `--clone-dir` defaults to a directory
  under the system temporary directory — an **input** cache, not output, and the
  one place a crawl touches outside the output repository. A directory that
  already holds a `pdfs/` tree is read as it stands, so enumerating the notes
  never has to reach the network; a `.git` checkout is refreshed with
  `git pull --ff-only`.
* **The GitHub API is quota'd.** The trees API is unauthenticated and small; when
  `GITHUB_TOKEN` is in the environment (it is in an Actions run) the adapter
  rides it, exactly as the repository's own fetcher did.
* **A curated entry is always well-formed.** Every entry carries either a
  tech-note number or a publication slug, and both identifiers parse, so the
  corpus holds neither a failing nor an unparseable record.
* **`--since` filters nothing**: the citation dates are publication dates, not
  modification dates.

## Running it

A dry run writes nothing, but it still makes every request the crawl makes: an
`:enumerable` adapter has no dry-run below `fetch`, unlike a passthrough dataset,
whose `--dry-run` runs no source at all. Bound a pre-flight with `--limit` where
the upstream is large.

```sh
bundle exec relaton-fetch adobe --output /tmp/relaton-data-adobe --dry-run
bundle exec relaton-fetch adobe --output /tmp/relaton-data-adobe --source norm-refs
bundle exec relaton-fetch adobe --output /tmp/relaton-data-adobe            # cover pages read
bundle exec relaton-fetch adobe --output /tmp/relaton-data-adobe --no-pdfs    # curated metadata only
```
