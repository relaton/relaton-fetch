# IHO (dataset `iho`)

`Relaton::Fetch::Adapters::Iho` populates `relaton/relaton-data-iho`'s three
indexes over its 223 records (the S-series standards and their separately
published parts, annexes, appendices and supplements; the bathymetric and
miscellaneous publications; the IHO resolutions), which the repository's
`generate_*.rb` scripts author under `data/`.

It is an **index-only** dataset with **no crawl at all** (`mode :index_only`,
`crawl false`): the repository's `crawler.rb` fetches nothing — neither `prepare`
nor `enumerate` nor `after_crawl` runs, and the run is the **tri-index** build.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"iho"` | `relaton-data-iho` |
| `mode` | `:index_only` | the records are the repository's; the run owns the indexes |
| `crawl` | `false` | the repository's `crawler.rb` is purely an index build |
| `pubid_flavor` | `:Iho` | `Pubid::Iho::Identifier` |
| `item_class` | `Relaton::Iho::Item` | the model a record round-trips through |
| `default_prefix` | `"IHO"` | the primary docidentifier's type |
| `index_name` | `"index-v3"` | the pubid v2 index the flavor reads (`Relaton::Iho::INDEXFILE`) |
| `derives_v1` | `true` | the legacy string index, from the child process |
| `prune` | `:none` | nothing is ever deleted: the records are not a crawl's |

## The tri-index

| file | shape | built by |
|---|---|---|
| `index-v3.yaml` (+ `.zip`, `.release.json`) | pubid **v2** (`_type: pubid:iho:*`) | the pipeline's `IndexBuilder`, in-process, over `data/` |
| `index-v1.yaml` (+ `.zip`) | legacy string index (`"DOCID EDITION"`) | `crawler_legacy.rb` (child) **writes the rows**, the pipeline rewrites the file from them |
| `index-v2.yaml` (+ `.zip`, `.release.json`) | legacy flat pubid **v1** hash (`{publisher: IHO, number: "1", type: "B", version: "5.0.0"}`) | `crawler_legacy.rb` (child) writes it; the adapter publishes its artifacts (`IndexBuilder#publish`) and stages all three |

## What `crawler.rb` does today, kept exactly

```ruby
rm index-v3*
# index-v3, in-process, for every data/*.yaml:
item   = Relaton::Iho::Item.from_yaml(File.read(f))
ed     = item.edition&.content
pubid  = item.docidentifier.find(&:primary).pubid
slot   = component_edition_slot(pubid)              # part/supplement/annex/appendix/volume
ed && pubid ? (slot ? pubid.public_send("#{slot}=", ed) : pubid.edition = ed) : nil
idx_v3.add_or_update pubid, f
idx_v3.save
Bundler.with_unbundled_env { system({ "BUNDLE_GEMFILE" => "Gemfile.legacy" }, "bundle", "install", "--quiet")
                             system({ "BUNDLE_GEMFILE" => "Gemfile.legacy" }, "bundle", "exec", "ruby", "crawler_legacy.rb") }
```

The repository's `rm index-v3*` is not kept (the pipeline rebuilds from
scratch); the child's own `rm index-v1* index-v2*` is the child's.

## `index_pubid`: the record's edition on its component's slot

The printed designation never carries the edition (`S-100 Part 0`, edition
`5.2.0`, is keyed `{number: "100", part: "0", part_edition: "5.2.0"}`), so the
parse alone is half the key. `Adapter#index_pubid(pubid, item)` places the
record's `edition` on the slot its identifier names:

| identifier | slot | row |
|---|---|---|
| `S-4` | base `edition` | `{number: "4", edition: "4.10.0"}` |
| `S-100 Part 0` | `part_edition` | `{number: "100", part: "0", part_edition: "5.2.0"}` |
| `S-100 Annex A` | `annex_edition` | `{number: "100", annex: "A", annex_edition: "5.2.0"}` |
| `B-10` | base `edition` | `{_type: pubid:iho:bathymetric, number: "10", edition: "5.0.0"}` |

A spec citation (`pubid.spec` — `S-4 Part B, Section 400`) rides its
publication's **base** edition, never a component slot (pubid#691,
relaton-data-iho#55) — the same rule the repository's
`crawler_component_edition_slot` applies.

## The legacy pair: a pubid-v1 child process

`pubid-iho` (pubid v1) defines the same `Pubid::Iho::Identifier` constant as
the unified pubid this gem runs on, so `index-v1` and `index-v2` cannot be
built in-process. The repository's `crawler_legacy.rb` runs as a **child
process** under its own `Gemfile.legacy` — `ctx.run_subprocess` with
`gemfile:` (`BUNDLE_GEMFILE`), after the `bundle install --quiet` the
repository runs first (the main bundle never carries pubid v1):

* the child writes `index-v1.yaml` and `index-v2.yaml` in the output root;
* `derive_v1_rows` reads the child's `index-v1` rows back (`[id, file]`, in the
  child's order) and returns them — the pipeline writes `index-v1.yaml` and its
  zip itself, and the rewrite is **byte-identical** to what the child wrote;
  when the child wrote no row, the adapter **declines** (leaving a committed
  `index-v1.yaml` untouched);
* the adapter publishes `index-v2` from what the child wrote — zip, release
  manifest and stage list (`IndexBuilder#publish`) — because nothing here can
  deserialize pubid-v1 hashes; a stale `index-v2.yaml` is removed before the
  child runs, so a child that writes nothing cannot republish yesterday's file.

## Quirks

* **`static/`**: the repository has no curated static tree; every record is
  under `data/` (flat, one level).
* **`--no-index`** runs neither the in-process build nor the child: no
  `index-v*` file is written at all.
* **The fixtures** pin all three published indexes for the same five records
  (`spec/fixtures/iho/published-rows.yml` — `v1`, `v2`, `v3`), and the child's
  two outputs verbatim (`legacy-v1.yml`, `legacy-v2.yml`); the spec's child is a
  real process under a gemless `Gemfile.legacy`, so the subprocess path, the
  working directory and the read-back all run for real.

## Running it

```sh
bundle exec relaton-fetch iho --output /tmp/relaton-data-iho
```
