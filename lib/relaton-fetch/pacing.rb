# frozen_string_literal: true

module Relaton
  module Fetch
    #
    # Politeness, split in two because the two halves answer different
    # questions (a port of `Relaton::Core::Pacer` / `Relaton::Core::Governor`,
    # which the data repos' fetchers reached into `relaton/core` for):
    #
    #   Pacer     "how fast may we go?" — the whole worker pool between them
    #             starts at most one request per `gap` seconds.
    #   Governor  "what do we do when the server says stop?" — one shared,
    #             escalating cooldown with a latched give-up.
    #
    module Pacing
      autoload :Pacer, "relaton-fetch/pacing/pacer"
      autoload :Governor, "relaton-fetch/pacing/governor"
    end
  end
end
