# ASTM (dataset `astm`)

`Relaton::Fetch::Adapters::Astm` populates `relaton/relaton-data-astm` from ASTM
International's Crossref deposits.

An **`enumerable`** dataset: the Crossref walk is the adapter, and the record
mapping is the flavor's (`Relaton::Astm::Designation`, `Relaton::Astm::Parser`).

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"astm"` | `relaton-data-astm` |
| `mode` | `:enumerable` | one record per deposit |
| `pubid_flavor` | `:Astm` | `Pubid::Astm::Identifier` |
| `item_class` | `Relaton::Astm::Item` | the model a record round-trips through |
| `source_url` | `https://api.crossref.org/prefixes/10.1520/works` | the deposit set |
| `default_prefix` | `"ASTM"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | deletes what a complete crawl did not see, behind the 10% guard |

## The source: Crossref, not the storefront

ASTM deposits every standard with a DOI under prefix `10.1520` — **110,620
works of type `standard`** at the 2026-12-26 count, about 111 cursor pages at
1000 a request, one request a second through the crawl's own agent.

The walk sends Crossref's **polite-pool** User-Agent (`mailto:` in it, see
`Crossref::AGENT`): a live walk without it was throttled with a 429 at cursor 8
of 111 (2026-12-26). With `--delay 1.5` and the polite pool the walk finishes
(the 20-record run below enumerated all 111 pages).

The storefront is **not** the source, deliberately:

* `https://store.astm.org/robots.txt` answers `Crawl-delay: 5` and disallows
  `/catalog/`, `/pkginfo/`, `/report/`;
* its public catalogue is a Magento GraphQL endpoint (`/graphql` answers) behind
  that — the product data needs a GraphQL query per product;
* the Crossref deposit needs no credential and is the form the publisher
  maintains as data.

## What a record is

`Relaton::Astm::Designation` reads the printed designation off the DOI suffix
(`10.1520/f0136-11` → `ASTM F0136-11`; a dual designation's underscore is
restored to its slash: `e2076_e2076m-10` → `ASTM E2076/E2076M-10`). The deposit's
title carries no designation, and `issued` is empty, so the edition year is the
designation's.

`Relaton::Astm::Parser` maps the work through `Relaton::Doi::Parser` and adds the
designation as the primary docidentifier, the document class as `ext/doctype`
(`guide` for a "Guide for …", `technical-report` for a technical or research
report, `standard` otherwise), the stage (`reaffirmed` when the designation
carries an `R<year>` tail), and the publisher with its URI and abbreviation.

## The designations the grammar cannot read yet

Over a 1000-work sample, **384 designations** fail `Pubid::Astm` (pubid 2.0.90):
the reaffirmation (`ASTM D6973-14R24`), letter-suffix (`ASTM C0110-08A`) and
editorial-change (`ASTM D7225-13R19E01`) forms — pubid-native5's residuals
(relaton/relaton#951). A parse miss is **data**: the record is written, its row
is left out of `index-v2`, and the crawl report counts it as
`records_unindexed`. `Designation#year` still dates the record off the printed
form.

## A live run

`bundle exec relaton-fetch crawl astm --output DIR --limit 20 --delay 1.5`:
20 records written, 0 failed, **7 unindexed** (the designation shapes the
grammar cannot read yet — the 38% of the sample), `relaton-fetch check astm`
reports 20 records checked, 0 failed. Note `--limit` bounds the *written*
records, not the walk: the enumeration runs the whole 111-page walk first.

## Fixtures

`spec/fixtures/astm/crossref/page-1.json` holds twelve real deposits covering
the designation shapes (a dual designation, a Guide, two editions of one number,
a reaffirmed one). Twelve is what the prune examples need: one orphan is under
the tenth the guard refuses, two are over it.
