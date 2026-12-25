# frozen_string_literal: true

module Relaton
  module Fetch
    #
    # The dataset slug => adapter registry, derived — never written.
    #
    # There is no `register` call and no hash at module level: the registry
    # reads the constants of {Adapters}, each of which is an `autoload` line in
    # `lib/relaton-fetch/adapters.rb`. Adding a dataset therefore cannot be
    # forgotten halfway — an adapter file that is autoloaded *is* registered,
    # and a file with no autoload line is caught by the registry spec, not by a
    # crawl that silently does nothing.
    #
    #   Relaton::Fetch::Registry["cen"]
    #   # => Relaton::Fetch::Adapters::Cen
    #   Relaton::Fetch::Registry.fetch!("nope")  # => UnknownDataset
    #
    module Registry
      # What a slug may look like: the `relaton-data-<slug>` repository name.
      SLUG_PATTERN = /\A[a-z0-9-]+\z/.freeze

      class << self
        #
        # Every adapter, loading each autoload line: `{slug => class}`.
        #
        # @param include_spec_only [Boolean] whether adapters marked
        #   `spec_only` are included
        # @return [Hash{String => Class}]
        #
        def adapters(include_spec_only: false)
          validate!
          classes = adapter_classes
          classes = classes.reject { |klass| klass.settings[:spec_only] } unless include_spec_only
          classes.each_with_object({}) { |klass, out| out[klass.settings[:dataset]] = klass }
        end

        # @param slug [String]
        # @return [Class, nil] the adapter for a dataset, or nil
        def [](slug)
          adapters(include_spec_only: true)[slug.to_s]
        end

        #
        # @param slug [String]
        # @return [Class] the adapter for a dataset
        # @raise [UnknownDataset] no adapter declares that slug
        #
        def fetch!(slug)
          self[slug] or raise Errors::UnknownDataset, slug.to_s
        end

        # @param include_spec_only [Boolean]
        # @return [Array<String>] the declared dataset slugs, sorted
        def datasets(include_spec_only: false)
          adapters(include_spec_only: include_spec_only).keys.sort
        end

        #
        # Check every declaration the pipeline relies on. Run by {#adapters},
        # so a broken adapter is reported at the first lookup rather than
        # mid-crawl.
        #
        # @raise [Errors::Error] a malformed or duplicated declaration
        #
        def validate!
          classes = adapter_classes
          raise Errors::Error, "no adapters are declared under Relaton::Fetch::Adapters" if classes.empty?

          seen = {}
          classes.each do |klass|
            slug = klass.settings[:dataset]
            unless slug.is_a?(String) && slug.match?(SLUG_PATTERN)
              raise Errors::Error, "#{klass} declares no dataset slug " \
                           "(got #{slug.inspect}; expected /\\A[a-z0-9-]+\\z/)"
            end
            if seen[slug]
              raise Errors::Error, "#{klass} and #{seen[slug]} both declare dataset `#{slug}`"
            end

            seen[slug] = klass
            # pubid_flavor and index_name are OPTIONAL — a raw-data extractor has
            # no identifiers to parse and publishes no `Relaton::Index` index —
            # but a declared one has to name a Pubid flavor that exists.
            if klass.settings[:pubid_flavor]
              flavor = klass.settings[:pubid_flavor]
              # const_defined? rather than rescuing a NameError: pubid registers
              # its flavors as autoloads, so a declared-but-unloaded flavor is
              # "defined", and whether const_get raises for a missing one is not
              # something to depend on across pubid versions.
              unless ::Pubid.const_defined?(flavor, false)
                raise Errors::Error, "#{klass} declares pubid_flavor #{flavor.inspect}, " \
                                     "which is not a Pubid flavor"
              end

              begin
                klass.pubid_class
              rescue StandardError => e
                raise Errors::Error, "#{klass} declares pubid_flavor " \
                                     "#{flavor.inspect}, which does " \
                                     "not resolve: #{e.message}"
              end
            end
            index_name = klass.settings[:index_name]
            if index_name && !index_name.to_s.start_with?("index-")
              raise Errors::Error, "#{klass} declares index_name #{index_name.inspect}; " \
                                   "expected an `index-vN` base name"
            end
            # A dataset whose rows mix flavors builds its index with the base
            # class instead of the one its flavor names (niso: `Pubid::Niso` and
            # `Pubid::Ansi` rows in one index), so the class can be declared
            # directly — and then it has to be an identifier class.
            declared_class = klass.settings[:pubid_class]
            if declared_class && !(declared_class <= ::Pubid::Identifier)
              raise Errors::Error, "#{klass} declares pubid_class #{declared_class}; " \
                                   "expected a Pubid::Identifier subclass"
            end
            unless Adapter::MODES.include?(klass.settings[:mode])
              raise Errors::Error, "#{klass} declares mode #{klass.settings[:mode].inspect}; " \
                                   "expected one of #{Adapter::MODES.inspect}"
            end
            unless Adapter::PRUNE_POLICIES.include?(klass.settings[:prune])
              raise Errors::Error, "#{klass} declares prune #{klass.settings[:prune].inspect}; " \
                                   "expected one of #{Adapter::PRUNE_POLICIES.inspect}"
            end
            next unless klass.passthrough?

            # A passthrough adapter with no sources is the instance-API shape
            # (itu): one flavor fetcher instance driven through its harvest, so
            # it implements `fetch` itself — the default has no source to hand
            # over. Any other passthrough without sources is a declaration that
            # forgot them.
            if klass.settings[:sources].empty? && klass.instance_method(:fetch).owner == Adapter
              raise Errors::Error,
                    "#{klass} declares mode :passthrough and no sources, and implements no " \
                    "fetch: declare sources, or drive the flavor fetcher through its instance API"
            end
          end
          true
        end

        # @return [Array<Class>] every Adapter subclass under {Adapters}, in
        #   constant order
        def adapter_classes
          Adapters.constants(false).sort.map { |name| Adapters.const_get(name) }
                    .select { |klass| klass.is_a?(Class) && klass < Adapter }
                    .sort_by { |klass| klass.settings[:dataset].to_s }
        end
      end
    end
  end
end
