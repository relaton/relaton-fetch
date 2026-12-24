# Reference (spec-only adapter)

`Relaton::Fetch::Adapters::Reference` is the pipeline's own fixture-driven
adapter: it enumerates from a local rows file and reads each record from disk,
so the specs exercise the whole pipeline — the store, pruning, tombstones, the
index and its manifest, telemetry — with no network and no clock-dependent
behaviour.

It is **spec-only** (`spec_only true`): `relaton-fetch list` hides it unless
`--all` is given, because no `relaton-data-reference` repository exists.

## Declarations

| declaration | value |
|---|---|
| `dataset` | `"reference"` |
| `mode` | `:enumerable` |
| `pubid_flavor` | `:Iso` → `Pubid::Iso::Identifier` |
| `item_class` | `Relaton::Iso::Item` |
| `display` | `"Reference (spec fixture)"` |
| `source_url` | `https://example.invalid/relaton-fetch/reference` |
| `index_name` | `"index-v2"` |
| `derives_v1` | `true` — exercises the legacy index path too |
| `prune` | `:guard` |
| `tombstones` | `true` |
| `spec_only` | `true` |
| `extra_options` | `--fixture PATH` |

## The fixture corpus

`spec/fixtures/reference/rows.yml` is the catalogue:

```yaml
rows:
  - id: ISO 9001:2015
    url: https://www.iso.org/standard/62085.html
    updated_at: 2015-09-15
    file: iso-9001-2015.yaml            # -> records/iso-9001-2015.yaml
  - id: ISO TR 12345 rev
    url: https://www.iso.org/standard/12345
    updated_at: 2024-05-06
    file: iso-tr-12345-rev.yaml         # a real record whose id the grammar cannot read
  - id: ISO 99999:2026
    url: https://www.iso.org/standard/99999
    updated_at: 2026-02-02
    fail: the detail page has no results table any more
```

* `records/<file>` holds the record exactly as `Relaton::Iso::Item#to_yaml`
  writes it (generated from the model, so it round-trips by construction).
* `fail:` makes `fetch` raise `UpstreamChanged` — the "one bad record never
  stops a crawl" case.
* `file: iso-tr-12345-rev.yaml` carries a primary docidentifier the ISO
  grammar rejects: written to `data/`, left out of `index-v2`, listed in
  `crawl-report.json`.

The corpus is 12 rows: 10 round-tripping standards, 1 unparseable id and 1
failing record — enough for the prune guard to be exercised (one orphan in
twelve is under the 10% threshold; two orphans in thirteen is over it).

## `fetch`

Reads `records/<file>`, stamps `item.fetched = Date.today` (what `--resume` and
the unchanged-record check read), and returns a `Document` whose provenance
carries the row's printed id — which the default `validate` checks is among
the document's docidentifiers.

## Running it

```sh
bundle exec relaton-fetch crawl reference \
  --fixture spec/fixtures/reference/rows.yml \
  --output /tmp/relaton-data-reference --delay 0
```
