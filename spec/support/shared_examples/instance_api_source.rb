# frozen_string_literal: true

#
# The stand-in for a passthrough adapter whose flavor fetcher is driven through
# its **instance API** — one fetcher instance, several harvest methods in
# sequence, then one index save — rather than one class-level `fetch(source)`.
# Included by both instance-API shared example groups:
#
#   include_context "an instance-API source"
#
# The boundary is the same one "a passthrough source" answers for, at the
# flavor fetcher's other entry point: `Relaton::<Flavor>::DataFetcher.new` is
# answered with the **real** instance, and each harvest method the adapter
# calls is answered from the fixture corpus — writing real records into the
# directory the instance was constructed over, exactly as the flavor's own
# harvest does. Everything else on the instance is the flavor's: `index`, for
# one, so `index.save` writes the real `index-v2.yaml` the adapter asks for.
#
# Nothing of this gem's is doubled. The calls are recorded, because they *are*
# the behaviour under test: which methods ran, in which order, over which
# directory.
#
module InstanceApiSource
  # One harvest method the adapter called on the fetcher instance.
  Call = Struct.new(:method, :args, keyword_init: true) do
    # How many records this call wrote into the directory the instance was
    # constructed over — what the run's `files_written` counter has to account
    # for, call by call.
    # @return [Integer]
    attr_accessor :records_written
  end

  # One fetcher instance the adapter constructed: the output directory and the
  # format it was constructed with.
  Fetcher = Struct.new(:output, :format, keyword_init: true)
end

RSpec.shared_context "an instance-API source" do
  # `flavor_fetcher` and `instance_sources` are the two things these groups
  # cannot derive from the declarations, so the adapter spec names them:
  #
  #   let(:flavor_fetcher)   { Relaton::Itu::DataFetcher }
  #   let(:instance_sources) { { "fetch_publications" => r_records, "fetch_recommendations" => t_records } }
  #
  # An instance driven through ONE method several times, once per source
  # (bipm: `fetch(source)` over three checkouts), keys the records by that
  # first argument instead:
  #
  #   let(:instance_sources) { { "fetch" => { "bipm-data-outcomes" => […], … } } }
  #
  # (A `let` defined here would win over the spec's own — a shared group is a
  # subclass of the group that includes it — so nothing the spec is meant to
  # decide is given a default in a shared group.)

  # @return [String] `spec/fixtures/<dataset>/`, the adapter's fixture corpus
  let(:fixture_dir) { File.expand_path("../../fixtures/#{adapter_class.settings[:dataset]}", __dir__) }

  # @return [Array<String>] the record files the harvests serve, in file order
  let(:source_records) { Dir[File.join(fixture_dir, "records", "*.yaml")].sort }

  # The stand-in for this example's `flavor_fetcher` and `instance_sources`,
  # installed once per example (both readers below come from the one state).
  let(:stand_in) { stand_in_instance_for(flavor_fetcher, instance_sources) }

  # @return [Array<InstanceApiSource::Fetcher>] every instance the adapter built
  let(:instance_fetchers) { stand_in.fetchers }

  # @return [Array<InstanceApiSource::Call>] every harvest call, in order
  let(:instance_calls) { stand_in.calls }

  # Installed before every example: an instance-API example that crawls without
  # it would reach the network, which the suite forbids.
  before { instance_calls }

  #
  # Answer `flavor_fetcher.new` with the real instance, and each harvest method
  # in `sources` from a record corpus.
  #
  # @param flavor_fetcher [Class] the flavor's DataFetcher class
  # @param sources [Hash{String => Array<String>, Hash{String => Array<String>}>] each
  #   harvest method the adapter calls, and the record files it serves; an empty
  #   list is a harvest that wrote nothing. A Hash value serves a different
  #   corpus per call, keyed by the call's first argument
  # @param wrap [Array<String>] methods to record and still run for real (a
  #   step whose effect the spec reads back, like itu's `index_files`)
  # @return [Struct] the fetchers built and the calls made
  #
  def stand_in_instance_for(flavor_fetcher, sources, wrap: [])
    state = Struct.new(:fetchers, :calls).new([], [])
    # `and_wrap_original`: the real constructor runs, whatever an earlier
    # stand-in for the same class (an example's own, or this one's) did to `new`.
    allow(flavor_fetcher).to receive(:new).and_wrap_original do |construct, output, format|
      fetcher = construct.call(output, format)
      state.fetchers << InstanceApiSource::Fetcher.new(output: output, format: format)
      wrap.each do |name|
        allow(fetcher).to receive(name).and_wrap_original do |method, *args|
          state.calls << InstanceApiSource::Call.new(method: name, args: args)
          method.call(*args)
        end
      end
      sources.each do |name, served|
        allow(fetcher).to receive(name) do |*args|
          state.calls << InstanceApiSource::Call.new(method: name, args: args)
          records = served.is_a?(Hash) ? served.fetch(args.first.to_s, []) : served
          FileUtils.mkdir_p(output.to_s)
          # A flavor whose fetcher keeps a ledger of the paths it processed
          # (`files`, the core `@files` set bipm reads back for its prune) gets
          # the stand-in's writes recorded in it, exactly as its own parsers
          # record theirs.
          ledger = fetcher.files if fetcher.class.public_method_defined?(:files)
          records.each do |path|
            target = File.join(output.to_s, File.basename(path))
            content = File.read(path, encoding: "UTF-8")
            # A byte-identical record is left untouched, as the core fetcher's
            # `force_write` leaves it: an unchanged record's mtime then predates
            # the run, which is what a dataset's `written_paths` ledger is for.
            File.write(target, content, encoding: "UTF-8") unless
              File.exist?(target) && File.read(target, encoding: "UTF-8") == content
            ledger << target if ledger
          end
          state.calls.last.records_written = records.size
          records.size
        end
      end
      fetcher
    end
    state
  end
end
