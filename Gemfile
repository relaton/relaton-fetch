# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# TEMP: pin lutaml to main for Ruby 4.1.0 on darwin. The released 0.12.47
# ships a prebuilt darwin 4.1 native extension that crashes when the KV plan
# lane first registers: dyld "missing symbol called" on 4.1.0-preview2
# (impl_rstring_len, impl_rstring_ptr, impl_rarray_len,
# impl_rtypeddata_get_data, impl_rtypeddata_p are not exported by Ruby 4.1),
# and a segmentation fault at Lutaml::Native register_plan on 4.1.0 final
# (revision 149c31e378) — lutaml/lutaml#1944. Lutaml main withholds the 4.1
# platform leg (lutaml/lutaml#1937), so this resolves to a source build.
# Linux is unaffected (the 4.1 ubuntu leg is green without this). Return to
# the released pin with the next lutaml release that carries the fix.
gem "lutaml", git: "https://github.com/lutaml/lutaml.git", ref: "569a6e18db93d47a48b4fb07c8e53745686875ef"

# BOOTSTRAP PIN — relaton main carries the fetch/client split this gem is the
# producer half of (relaton/relaton#873, #861). Drop this line once a released
# relaton carries everything `relaton-fetch` needs, and the gemspec's bounded
# constraint (`~> 3.1`, `>= 3.1.65`) resolves the released gem instead.
gem "relaton", git: "https://github.com/relaton/relaton.git", branch: "main"

group :development do
  # `check <DATASET>` prints a line diff on a round-trip mismatch.
  gem "diff-lcs", "~> 1.5"
end
