# frozen_string_literal: true

module Relaton
  module Fetch
    #
    # The flavors' own crawlers, moved out of the `relaton` gem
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
      autoload :Nema, "relaton-fetch/fetchers/nema"
      autoload :Sae, "relaton-fetch/fetchers/sae"
      autoload :Niso, "relaton-fetch/fetchers/niso"
      autoload :Calconnect, "relaton-fetch/fetchers/calconnect"
      autoload :Ogc, "relaton-fetch/fetchers/ogc"
      autoload :Iana, "relaton-fetch/fetchers/iana"
      autoload :Ecma, "relaton-fetch/fetchers/ecma"
    end
  end
end
