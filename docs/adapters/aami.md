# AAMI (dataset `aami`)

`Relaton::Fetch::Adapters::Aami` populates `relaton/relaton-data-aami` from the
Association for the Advancement of Medical Instrumentation's Crossref deposits.

An **`enumerable`** dataset: the Crossref walk is the adapter, and the record
mapping is the flavor's (`Relaton::Aami::Designation`, `Relaton::Aami::Parser`).

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"aami"` | `relaton-data-aami` |
| `mode` | `:enumerable` | one record per deposit that carries a designation |
| `pubid_flavor` | `:Aami` **when `Pubid::Aami` is in the installed pubid** | see below |
| `item_class` | `Relaton::Aami::Item` | the model a record round-trips through |
| `source_url` | `https://api.crossref.org/prefixes/10.2345/works` | the deposit set |
| `default_prefix` | `"AAMI"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | deletes what a complete crawl did not see, behind the 10% guard |

## The source: Crossref, not the store

AAMI deposits its publications under prefix `10.2345` typed **`book`** — 358
deposits (2026-12-26), the whole corpus in one cursor page. A deposit's title
states the designation in front of its own title:

```
AAMI TIR97:2019; Principles for medical device security—Postmarket risk …
ANSI/AAMI/IEC TIR80001-2-2:2012; Application of risk management …
ANSI/AAMI/UL 2800-1-3:2022; …
```

**303 of the 358 carry a designation** and are this dataset's documents; the
other **55 are guides and monographs** (`The HTM Succession Planning Guide`),
which state none — `enumerate` skips them (`fetch` answers `nil` for them if one
reaches it), so a non-document is never a failure.

The store is not the source: `store.aami.org` is a Salesforce Experience Cloud
application whose `robots.txt` allows everything but whose sitemap names
**eighteen application routes and no product** — `checkout`, `order-view`,
`searchdirectory`, … — so there is no catalogue behind it to walk.

## The pubid grammar is the other half

`Pubid::Aami` lands separately (relaton/relaton#951). Until it does:

* the adapter **declares no `pubid_flavor`** — the Registry refuses one that
  names no Pubid flavor (`Registry.validate!`), which would take
  `relaton-fetch list` down with it;
* the crawl runs and writes every record, and **none is indexed** (the index
  builder keys a row on the parsed identifier and has none to key on);
* the two shared contract groups do not run, and light up on their own when the
  grammar is in the bundle.

**Drop the guard when the grammar lands**: `pubid_flavor :Aami if
defined?(::Pubid::Aami)` becomes `pubid_flavor :Aami`, and nothing else changes.

## Fixtures

`spec/fixtures/aami/crossref/page-1.json` holds seven real deposits — a TIR, an
ISO adoption, an IEC TIR, a joint ANSI/AAMI/UL code, a consensus report, a
reaffirmed edition — and one of the guides, which is the corpus's skip case.
