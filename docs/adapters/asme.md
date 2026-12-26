# ASME (dataset `asme`)

`Relaton::Fetch::Adapters::Asme` populates `relaton/relaton-data-asme` from
ASME's public products catalogue.

An **`enumerable`** dataset over a **native JSON API** — the one publisher of the
five that has one.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"asme"` | `relaton-data-asme` |
| `mode` | `:enumerable` | one record per product × edition |
| `pubid_flavor` | `:Asme` | `Pubid::Asme::Identifier` |
| `item_class` | `Relaton::Asme::Item` | the model a record round-trips through |
| `source_url` | `https://www.asme.org/api/products` | the catalogue |
| `default_prefix` | `"ASME"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | the repository postdates the pubid migration |
| `prune` | `:guard` | deletes what a complete crawl did not see, behind the 10% guard |

## The source: the public products API

```
https://www.asme.org/api/products?productLine=Books&page=N
```

* **1,286 products** in 52 pages of 25 (2026-12-26), of which **678 are codes and
  standards** (`ProductLine: "Codes-Standards"`). The 608 ASME Press books carry
  no designator and are **skipped**, not failed.
* `robots.txt` allows the path; no credential, no CAPTCHA.
* **Every edition is its own document**: a product carries the editions it still
  sells (`Editions: ["2026", "2020"]`), so 678 products expand to **1,162
  records**, each naming its neighbours through `hasSuccessor`/`successorOf`.

**Crossref is not a source here**: ASME's prefix `10.1115` holds 274k works of
which **17** are type `standard` — the rest are journal and conference papers.
The catalogue is the dataset.

## How the catalogue is read

* `FullDesignator` is a **list** (one product may sell under two faces:
  `A17.1` and the joint `A17.1/CSA B44`); the entry carrying the most identity —
  the longest — is the primary one (the flavor's `Designation.primary_of`).
* The record's designation is pubid's **canonical render** where the grammar
  reads it (`ASME Y14.5-2009 (SPANISH)` for the catalogue's `Y14.5 (SPANISH)`,
  `ASME PTC25-2023` for `PTC 25`), and the catalogue's printed form where it does
  not (the STP series: 67 of the 678).
* The product page (`https://www.asme.org` + `ProductURL`) is the record's
  `source`; the SKU (`ProductCode`) is its `ASME-PRODUCT` docidentifier.
* `Editions` → one published `date` per edition and the record's `edition`; the
  catalogue's language codes map to the model's (`EN`/`EN-US` → `en`, `ES` → `es`,
  `PO-BR` → `pt-BR`).
* The catalogue states no change date, so a record carries none: `--since`
  filters nothing out (an absent date is "unknown", not "old").

## Fixtures

`spec/fixtures/asme/catalogue/page-1.json` holds seven real products (17
editions): a joint CSA code, a Boiler and Pressure Vessel Code section, a Spanish
edition, a four-edition flange standard. Seventeen records is what the prune
examples need: one orphan is under the tenth the guard refuses, two are over it.
