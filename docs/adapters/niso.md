# NISO (dataset `niso`)

`Relaton::Fetch::Adapters::Niso` populates `relaton/relaton-data-niso` from
NISO's Crossref deposits: the National Information Standards Organization deposits
every publication with a DOI under prefix `10.3789`.

It is a **wrapped** dataset (`mode :passthrough`) and the fleet's one case of a
dataset whose index rows **mix two pubid grammars**.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"niso"` | `relaton-data-niso` |
| `mode` | `:passthrough` | one bulk `DataFetcher.fetch` |
| `sources` | `"niso-crossref"` | **checked, not decorative**: the fetcher raises `ArgumentError` for anything else |
| `pubid_class` | `::Pubid::Identifier` | the base class — see below |
| `item_class` | `Relaton::Niso::Item` | the model a record round-trips through |
| `source_url` | `https://api.crossref.org/prefixes/10.3789/works` | the Crossref cursor walk |
| `default_prefix` | `"NISO"` | the primary docidentifier's type |
| `index_name` | `"index-v2"` | the structured index |
| `derives_v1` | `false` | see below |
| `prune` | `:guard` | `prune: true` reaches the fetcher |

## The crawl it wraps

```ruby
Relaton::Fetch::Fetchers::Niso.fetch "niso-crossref", prune: true   # what crawler.rb does today
```

One cursor-paged Crossref request covers the whole ~86-record corpus (`rows:
1000`, `filter: type:standard`), paced at one a second, no credentials. A
designation comes from the DOI suffix (`niso-rp-30-2020`, `niso-rp-2005-02`,
`ansi.niso.z39.88-2004r2010`), with the Crossref title preferred for a joint
designation because it carries co-publishers the DOI normalizes away. The record
is `Relaton::Doi::Parser`'s item with the designation as its primary identifier
and the DOI kept beside it.

## The two grammars in one index

A NISO designation is either the RP/TR series or a joint ANSI/NISO one:

```
NISO RP-8-2026              ->  pubid:niso:rp
ANSI/NISO Z39.4-2021        ->  pubid:ansi:standard
```

`Pubid::Niso` reads the first and rejects the second; `Pubid::Ansi` the reverse.
So the index is built with the **base class** (`pubid_class ::Pubid::Identifier`,
which deserializes a hash across flavors) and each designation is parsed with the
grammar that reads it — `Adapter#parse_pubid`, which this adapter overrides to try
`Pubid::Niso` and then `Pubid::Ansi`. The two grammars are disjoint on their
leading token, so the order is not a preference.

**Do not narrow this to `pubid_flavor :Niso`.** Every joint record would fail to
parse, be left out of the published index, and answer "not found" to a consumer
that resolves it today. The flavor's own producer makes the same choice from the
DOI suffix and the title; a stored record carries neither, only the designation.

## No legacy index

`relaton-data-niso` postdates the pubid migration, so no released consumer reads
an `index-v1` from it: `derives_v1` stays `false`.

## Quirks

* **`ANSI/NISO …` still routes to ANSI, not NISO.** It parses as `Pubid::Ansi`
  and `Relaton::Db` routes by the printed lead publisher; ANSI's co-publisher
  fall-through then asks NISO, whose processor reads the ANSI-led form. A consumer
  concern, recorded because it explains the two row types.
* **Every published designation parses** with one of the two grammars, so this
  corpus has no "reported, never dropped" case.
* **Pruning is the fetcher's**: `prune: true`, its own 90% ratio guard,
  `prune_unwritten` off, no tombstone from this gem.

## Running it

```sh
bundle exec relaton-fetch niso --output /tmp/relaton-data-niso --dry-run
bundle exec relaton-fetch niso --output /tmp/relaton-data-niso
```
