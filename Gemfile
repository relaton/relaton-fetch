# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# BOOTSTRAP PIN — relaton main carries the fetch/client split this gem is the
# producer half of (relaton/relaton#873, #861). Drop this line once a released
# relaton carries everything `relaton-fetch` needs, and the gemspec's bounded
# constraint (`~> 3.1`, `>= 3.1.65`) resolves the released gem instead.
gem "relaton", git: "https://github.com/relaton/relaton.git", branch: "main"

group :development do
  # `check <DATASET>` prints a line diff on a round-trip mismatch.
  gem "diff-lcs", "~> 1.5"
end
