# frozen_string_literal: true

# An adapter whose flavor the installed relaton gem does not carry. Loading it
# raises LoadError, exactly as Requiring `relaton/api` does on a relaton release
# that predates the Api flavor (relaton/relaton#958).
require "relaton/no_such_flavor"

module Relaton
  module Fetch
    module Adapters
      class MissingFlavor < Adapter
        dataset "missing-flavor"
        display "Missing Flavor"
      end
    end
  end
end
