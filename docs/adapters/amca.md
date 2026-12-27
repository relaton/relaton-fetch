# AMCA (dataset `amca`)

`Relaton::Fetch::Adapters::Amca` populates `relaton/relaton-data-amca` from
AMCA's own sitemap.

An **`enumerable`** dataset over **a sitemap and one page per document**.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"amca"` | `relaton-data-amca` |
| `mode` | `:enumerable` | one record per document page |
| `pubid_flavor` | `:Amca` | `Pubid::Amca::Identifier` |
| `item_class` | `Relaton::Amca::Item` | the model a record round-trips through |
| `source_url` | `https://www.amca.org/sitemap.xml` | the sitemap |
| `default_prefix` | `"AMCA"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | deletes what a complete crawl did not see, behind the 10% guard |

## The source: AMCA's sitemap

`https://www.amca.org/sitemap.xml` lists 46 documents under
`/publish/publications-and-standards/` at the 2026-12-27 count — the standards
(`AMCA Standard 803-26`), the ANSI-approved standards (`ANSI/AMCA Standard
208-18`), the 99-series standards handbook, and the application manuals and
program documents it publishes as publications (`AMCA Publication 200-95
(R2011)`). There is no Crossref source: AMCA deposits no DOIs.

The rest of the sitemap is the association's own pages (member news, certified
companies, courses): `DOCUMENTS` keeps only the `/publish/publications-and-standards/`
entries, and a document page that headlines no designation (`comments.html`) is
**skipped**, not failed — it is not a document.

## How a document page is read

Each document's own page states everything a record needs in one heading:

```html
<h1>ANSI/AMCA Standard 208-18  | Calculation of the Fan Energy Index</h1>
```

`Relaton::Amca::Designation.heading` splits heading → `[designation, title]`,
and the designation's own two-digit year (`208-18` is the 2018 edition) is
expanded to four digits by `Designation#year`. A heading whose designation part
does not start with the `AMCA` token (or its `ANSI/AMCA` form) is skipped.

46 document requests plus the sitemap, at one request a second.

## Output and quirks

* `ext/doctype` is `standard` for a standard (the 99-series handbook and the
  ANSI-approved standards included), `publication` for a `AMCA Publication …`.
* `status/stage` is `reaffirmed` when the designation carries a `(R<year>)`
  reaffirmation, `published` otherwise.
* `date/published` is the edition year the designation states; AMCA names no day.
* No abstract is copied and no fetch date is stamped: a daily crawl leaves an
  unchanged record byte for byte.
* A designation the grammar cannot read — `ANSI/AMCA Standard 230-23 with
  errata`, whose heading states the errata beside the designation — is written
  with the page's printed form and left out of the index.
