# GB (dataset `gb`)

`Relaton::Fetch::Adapters::Gb` populates `relaton/relaton-data-gb` from two
sources: China's national standards catalogue on openstd.samr.gov.cn (GB, GB/T
and GB/Z) and, for the engineering-construction national standards (the
GB/GB-T/GB-Z 5xxxx series openstd excludes), the official sources — the
住房和城乡建设部 标准公告 archive (`Adapters::Gb::Mohurd`) reconciled with the
中国建筑标准设计研究院 国标电子书库 catalogue (`Adapters::Gb::Ebook`).

It is a **ported** dataset (`mode :enumerable`): the repository's own
`GbFetcher` (its `Catalog`, `Build`, `YamlStore`, `Mohurd`, `Ebook`, `Official`
and `Indexer`) is this adapter now. All per-page parsing stays in the gem's
`Relaton::Gb::GbScraper`, exactly as it did: the adapter enumerates the
openstd catalogue, fetches each hit's detail page through the crawl's own
agent, and hands the page to `GbScraper.scrapped_data`. The official
engineering-construction records are built from the announcement and
catalogue metadata the enumeration reads (below).

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"gb"` | `relaton-data-gb` |
| `mode` | `:enumerable` | record at a time: one per catalogue hit |
| `pubid_flavor` | `:Gb` | `Pubid::Gb::Identifier` |
| `item_class` | `Relaton::Gb::Item` | the model a record round-trips through |
| `source_url` | `https://openstd.samr.gov.cn/bzgk/std/std_list` | the std_list catalogue |
| `default_prefix` | `"Chinese Standard"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | see below |
| `extra_options` | `--types 1,2,3`, `--page-workers N` | see below |

## Enumeration

The portal's `std_list` page lists every national standard in a `result_list`
table, filtered by type (`p.p1`): 1 mandatory (GB), 2 recommended (GB/T),
3 guidance technical documents (GB/Z). The foreign-language versions (`p.p1=6`)
are translations of the same documents and are out of scope, as are the
sector/social standards (the GB flavor's other portals).

Paging is `page`/`pageSize` at 200 rows (the largest page the portal answers
quickly); the page's own script carries the page count (`var count = N` — pages,
not rows). Page 1 of a type is fetched first, then that type's remaining pages
concurrently (`--page-workers`, default 6) — the portal is slow per page.

Each row gives the 32-hex `hcno` that keys the detail page, the code, the status
and the release date. Rows are **de-duplicated by code**: the catalogue can list
a code twice (a withdrawn and a current row) and one file must hold one document.
The release date becomes the record's date, so `--since` means what it says.

### The official engineering-construction source

The engineering-construction national standards (工程建设国家标准 — the
GB/GB-T/GB-Z 5xxxx series) are outside openstd's system, which states that
工程建设 standards are not included there. `Adapters::Gb::Official` builds
them from two official sources:

* **住房和城乡建设部 标准公告** (`Mohurd`): the ministry's announcement archive
  at `https://www.mohurd.gov.cn/gongkai/fdzdgknr/bzgg/`, read through the
  column page's own unit-build API (20 notices a page, ~164 pages, 2000 to
  today). National-standard notices (`国家标准`, excluding industry/product
  standards, translations and repeal notices) are parsed from their article
  pages: the 编号 and name, the 公告号, the approving/ publication date
  (`发文日期`, else the signature date or 发布时间), the implementation date
  and the portal URL.
* **国标电子书库** (`Ebook`): `https://ebook.chinabuilding.com.cn/` (中国建筑标准
  设计研究院), searched by 编号 (`GB5`, `GB/T5`, ~94 listing pages). It covers
  every edition including superseded ones and standards published before
  2000, with 发布日期, 实施日期, 废止日期 and the 现行/废止 status. Only the
  catalogue metadata is read; the licensed full text is never accessed.

The two are reconciled into one record per base designation: when the e-book
library lists several editions of a designation the current (现行) one is
kept, then the newest edition year (`GB 50016-2014（2018年版）`); the edition
note becomes the printed secondary docidentifier. The announcement that
matches the edition's publication date (else the 局部修订 notice of the edition
year, else the same-title 发布 notice) becomes the record's source URL; a
designation only one source knows (pre-2000, or a brand-new standard the
e-book library has not listed yet) uses that source. Drafts (征求意见稿,
公示版), translations (英文版) and commentary volumes (条文说明) are dropped.

A **full crawl** (no `--types`) adds the official records alongside openstd.
`--types` restricts the crawl to the openstd catalogue (a partial crawl), as
the repository's own crawler did, so the openstd-only flag keeps its meaning.

The record carries the base designation as its primary docidentifier
(`GB 50016-2014`; pubid cannot parse the edition note) and the printed
designation when it has one. Dates are `published` (发布日期), `implemented`
(实施日期) and `obsoleted` (废止日期, when withdrawn); `status` is the e-book
library's 现行→`activated` / 废止→`obsoleted`; the publisher is the approving
ministry (住房和城乡建设部 from 2008, 建设部 before); `ext.gbtype.topic` is
`engineering-and-construction`. Only bibliographic metadata is recorded — never
the standard's text.

## `fetch`

The detail page (`newGbInfo?hcno=`) is fetched through `ctx.http` and parsed by
the gem's `GbScraper.scrapped_data`. Two normalizations the repository's own
build applies are kept:

* **CCS codes are upper-cased, and an unresolvable one is dropped.** The
  portal's CCS column occasionally prints `k04` or a code missing from the cnccs
  reference data; cnccs raises for an unknown code while the item is serialized.
  The document is still written, without its classification.
* **A blank ICS entry is dropped**, so the record round-trips.

`item.fetched` stays **nil**, as in the repository: an unchanged record stays
byte-identical, so a daily crawl commits only real changes (the pipeline's own
unchanged-record check compares everything but the `fetched:` line).

For an official record (`raw["official"]`), `fetch` builds the item from the
metadata the enumeration already parsed from the announcement and catalogue
pages; the notice page the record's source URL names is not fetched twice.

## Pruning

`prune :guard` is the repository's own 90% ratio guard seen from the other side:
refuse to delete more than a tenth of the existing corpus without `--force`, so
a crawl that stopped early leaves `data/` as it was rather than committing a
mass deletion. A partial crawl (`--limit`, `--since`) prunes nothing.

## Quirks

* **`--types 1,2,3`** restricts the crawl to catalogue `p.p1` filter values (a
  partial crawl: the official GB 5xxxx source is skipped too).
* **`--workers` is the pipeline's**, defaulting to 4 where the repository's own
  default was 24 detail fetches: pass `--workers 24` to restore it. The listing
  pages have their own `--page-workers` (default 6 for openstd, 4 for the
  official source).
* **Every published code parses** (70,341 records at the 2026-12 census), so the
  corpus holds no "reported, never dropped" case.
* **A detail page that lost its structure** is an `UpstreamChanged` record
  failure — counted and listed, never fatal to the crawl.
* **An official notice or catalogue page that cannot be read** is warned about
  and skipped during the enumeration, never fatal to the crawl; the record
  then falls back to the other official source.

## Running it

A dry run writes nothing, but it still makes every request the crawl makes: an
`:enumerable` adapter has no dry-run below `fetch`, unlike a passthrough dataset,
whose `--dry-run` runs no source at all. Bound a pre-flight with `--limit` where
the upstream is large.

```sh
bundle exec relaton-fetch gb --output /tmp/relaton-data-gb --dry-run
bundle exec relaton-fetch gb --output /tmp/relaton-data-gb --types 3 --limit 5
bundle exec relaton-fetch gb --output /tmp/relaton-data-gb --workers 24
```
