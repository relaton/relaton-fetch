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
          classes = adapter_classes
          validate!(classes)
          classes = classes.reject { |klass| klass.settings[:spec_only] } unless include_spec_only
          classes.each_with_object({}) { |klass, out| out[klass.settings[:dataset]] = klass }
        end

        #
        # The adapter for one dataset. It loads only that adapter when the
        # constant is named after the slug (`itu-r` => `ItuR`). Any other slug
        # (`3gpp`, a repository's own slug) is searched for in every adapter
        # that loads.
        #
        # @param slug [String] a dataset slug, or a repository's own slug (see
        #   {repo_slugs})
        # @return [Class, nil] the adapter for a dataset, or nil
        # @raise [LoadError, NameError] the constant named after the slug does
        #   not load: the installed `relaton` does not have its flavor
        # @raise [Errors::Error] the adapter has a malformed declaration
        #
        def [](slug)
          klass = adapter_named_after(slug.to_s) || search_adapters(slug.to_s)
          validate!([klass]) if klass
          klass
        end

        #
        # Every declared repository slug: `{repo slug => Class}`.
        #
        # A repository whose name is not `relaton-data-<dataset>`
        # (`relaton/rawdata-bipm-metrologia`) is what the shared crawler
        # workflow hands the CLI, because it derives its dataset from the
        # repository name. `Adapter.repo_slug` declares that word, and the CLI
        # resolves it to the adapter — so a run that names the repository,
        # which is what such a repository's scheduled run derives, reaches it. A
        # dataset slug always wins over a repo slug ({Adapter.repo_slug} refuses
        # the collision).
        #
        # @return [Hash{String => Class}]
        #
        def repo_slugs
          classes = adapter_classes
          validate!(classes)
          classes.each_with_object({}) do |klass, out|
            Array(klass.settings[:repo_slugs]).each { |slug| out[slug] = klass }
          end
        end

        #
        # @param slug [String]
        # @return [Class] the adapter for a dataset
        # @raise [UnknownDataset] no adapter declares that slug
        # @raise [LoadError, NameError] see {[]}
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
        # Check every declaration the pipeline relies on. Run by {#adapters}
        # for every adapter that loads, and by {#[]} for the adapter it returns,
        # so a malformed declaration is reported before the crawl starts.
        #
        # @param classes [Array<Class>] the adapters to check. Duplicated slugs
        #   are found only among these. A caller that has them already passes
        #   them: reading {#adapter_classes} a second time would log the
        #   unavailable-adapter warning twice
        # @raise [Errors::Error] a malformed or duplicated declaration
        #
        def validate!(classes = adapter_classes)
          raise Errors::Error, "no adapters are declared under Relaton::Fetch::Adapters" if classes.empty?

          datasets = classes.map { |klass| klass.settings[:dataset] }
          seen = {}
          seen_repos = {}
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
            # A repository slug answers to the same lookup a dataset does, so it
            # has to be shaped like one and to name nobody else: a repo slug that
            # is another adapter's dataset would resolve to that adapter instead
            # (datasets win), which is a declaration that cannot be read.
            Array(klass.settings[:repo_slugs]).each do |repo|
              unless repo.match?(SLUG_PATTERN)
                raise Errors::Error, "#{klass} declares repo_slug #{repo.inspect}; " \
                                     "expected /\\A[a-z0-9-]+\\z/"
              end
              if datasets.include?(repo)
                raise Errors::Error, "#{klass} declares repo_slug `#{repo}`, which is " \
                                     "another adapter's dataset slug"
              end
              if seen_repos[repo]
                raise Errors::Error, "#{klass} and #{seen_repos[repo]} both declare " \
                                     "repo_slug `#{repo}`"
              end

              seen_repos[repo] = klass
            end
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
        #
        # Every adapter's file names the flavor's model at load time
        # (`item_class Relaton::Api::Item`) and requires `relaton/<flavor>`, so
        # an adapter whose flavor the installed `relaton` gem does not carry
        # raises `LoadError` or `NameError` when the namespace is read. That is
        # not the dataset's fault — a repository pins relaton, and a release
        # may predate the flavor — and it must not take the rest of the fleet
        # down with it: `list` reads this enumeration. The adapter is skipped
        # with a warning naming it and what it needs; the others stay.
        def adapter_classes
          Adapters.constants(false).sort.filter_map { |name| adapter_constant(name) }
                  .select { |candidate| adapter?(candidate) }
                  .sort_by { |klass| klass.settings[:dataset].to_s }
        end

        private

        def adapter_named_after(slug)
          constant_name = Adapters.constants(false)
            .find { |name| name.to_s.downcase == slug.delete("-") }
          return unless constant_name

          candidate = Adapters.const_get(constant_name)
          candidate if adapter?(candidate) && candidate.settings[:dataset] == slug
        end

        def search_adapters(slug)
          classes = loadable_adapters
          classes.find { |klass| klass.settings[:dataset] == slug } ||
            classes.find { |klass| klass.settings[:repo_slugs].include?(slug) }
        end

        def loadable_adapters
          loaded = Adapters.constants(false).sort.filter_map do |name|
            Adapters.const_get(name)
          rescue LoadError, NameError
            nil
          end
          loaded.select { |candidate| adapter?(candidate) }
        end

        def adapter?(candidate)
          candidate.is_a?(Class) && candidate < Adapter
        end

        # The adapter a constant names, or nil when its file cannot be loaded.
        #
        # @param name [Symbol] an autoload line under {Adapters}
        # @return [Class, nil] nil when the installed relaton lacks its flavor
        def adapter_constant(name)
          Adapters.const_get(name)
        rescue LoadError, NameError => e
          version = defined?(::Relaton::VERSION) ? ::Relaton::VERSION : "unknown"
          Kernel.warn "adapter #{name} unavailable: #{e.message} — skipped; it needs " \
                      "a relaton release that carries its flavor (this relaton is " \
                      "#{version})"
          nil
        end
      end
    end
  end
end
