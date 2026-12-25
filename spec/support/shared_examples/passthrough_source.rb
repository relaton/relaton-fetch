# frozen_string_literal: true

#
# The stand-in for a passthrough adapter's upstream, and the fixture corpus it
# serves. Included by both passthrough shared example groups:
#
#   include_context "a passthrough source"
#
# A wrapped dataset's whole job is one call: hand the flavor's fetcher a source
# string and today's options. What that fetcher would then crawl is not
# reachable from a spec — CIE drives a stealth browser at a Cloudflare-fronted
# storefront, JIS holds a Webdesk session for twenty minutes — so the spec
# stands in at the *fetcher's* boundary: `Relaton::<Flavor>::DataFetcher.fetch`
# is answered from the fixture corpus, writing real records into the directory
# the call names, exactly as the flavor's own `#fetch` does.
#
# Nothing of this gem's is doubled. The adapter, the context, the store, the
# index builder and the telemetry all run for real, and the records are the
# flavor model's own serialization, copied from the published corpus. The class
# being answered for belongs to the `relaton` gem, not to this one.
#
# The calls are recorded, because they *are* the behaviour under test: which
# source string reached the fetcher, and which options.
#
module PassthroughSource
  # One call the adapter made to the flavor's fetcher.
  Call = Struct.new(:source, :opts, keyword_init: true) do
    # How many records this call wrote into the directory it named — what the
    # run's `files_written` counter has to account for, source by source.
    # @return [Integer]
    attr_accessor :records_written

    # @return [String] the directory the fetcher was told to write into
    def output
      opts[:output].to_s
    end
  end
end

RSpec.shared_context "a passthrough source" do
  # `flavor_fetcher` is the one thing these groups cannot derive from the
  # declarations, so the adapter spec names it:
  #
  #   let(:flavor_fetcher) { Relaton::Cie::DataFetcher }
  #
  # (A `let` defined here would win over the spec's own — a shared group is a
  # subclass of the group that includes it — so nothing the spec is meant to
  # decide is given a default in a shared group.)

  # @return [String] `spec/fixtures/<dataset>/`, the adapter's fixture corpus
  let(:fixture_dir) { File.expand_path("../../fixtures/#{adapter_class.settings[:dataset]}", __dir__) }

  # @return [Array<String>] the record files the source serves, in file order
  let(:source_records) { Dir[File.join(fixture_dir, "records", "*.yaml")].sort }

  # @return [Array<PassthroughSource::Call>] every call the adapter made
  let(:source_calls) { stand_in_for(flavor_fetcher, source_records) }

  # Installed before every example: a passthrough example that crawls without
  # it would reach the network, which the suite forbids.
  before { source_calls }

  #
  # Answer `flavor_fetcher.fetch` from a record corpus, writing each record into
  # the output directory the call names.
  #
  # @param flavor_fetcher [Class] the flavor's DataFetcher class
  # @param records [Array<String>] the record files the source serves; an empty
  #   list is a source that answered nothing (the empty-corpus case)
  # @param answers [Object, nil] what the stood-in `fetch` returns — the
  #   flavor fetcher's own answer, which a wrapped adapter may act on (iso's
  #   `fetch` answers whether it rebuilt). Nil: the number of records written,
  #   which is truthy and is what every adapter that ignores the answer sees.
  # @return [Array<PassthroughSource::Call>] every call, in order
  #
  def stand_in_for(flavor_fetcher, records, answers: nil)
    calls = []
    allow(flavor_fetcher).to receive(:fetch) do |source = nil, **opts|
      calls << PassthroughSource::Call.new(source: source, opts: opts)
      output = opts[:output].to_s
      FileUtils.mkdir_p(output)
      records.each do |path|
        File.write(File.join(output, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end
      calls.last.records_written = records.size
      answers.nil? ? records.size : answers
    end
    calls
  end
end
