# frozen_string_literal: true

module Relaton
  module Fetch
    #
    # The three flavors' own crawlers, moved out of the `relaton` gem
    # (relaton/relaton#873 item 4/5, #932). One file per flavor and one
    # `autoload` line each, exactly like `Adapters`:
    #
    #   Fetchers::Core   the shared base class (the former Core::DataFetcher)
    #   Fetchers::<Flavor>  the flavor's fetcher class (the former
    #                       Relaton::<Flavor>::DataFetcher)
    #   fetchers/<flavor>/  the flavor's crawl-only support files
    #
    module Fetchers
      autoload :Core, "relaton-fetch/fetchers/core"
      autoload :Xsf, "relaton-fetch/fetchers/xsf"
      autoload :Jcgm, "relaton-fetch/fetchers/jcgm"
    end
  end
end
