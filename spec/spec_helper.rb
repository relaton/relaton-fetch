# frozen_string_literal: true

require "bundler/setup"
require "fileutils"
require "logger"
require "stringio"
require "tmpdir"

require "relaton-fetch"
require "webmock/rspec"
require "rspec"

# The contract every adapter fulfils, and the output contract every crawl
# fulfils.
Dir[File.expand_path("support/shared_examples/*.rb", __dir__)].sort.each { |f| require f }
require File.expand_path("support/spec_adapters", __dir__)
require File.expand_path("support/vcr", __dir__)

# Set environment variables for the duration of a block, restoring them after.
module EnvHelper
  def self.with(values)
    previous = values.keys.to_h { |key| [key, ENV[key]] }
    values.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end
end

WebMock.disable_net_connect!(allow_localhost: true)

RSpec.configure do |config|
  config.example_status_persistence_file_path = "spec/examples.txt"
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }

  # A crawl writes into a directory it is given; nothing may write into the
  # repository. The output directories are created per example and removed
  # after it, and the specs assert on the whole tree.
  config.around do |example|
    Dir.mktmpdir("relaton-fetch-") do |dir|
      @output_root = dir
      example.run
    end
  end

  # `crawl-report.json` and the GitHub annotation lines are part of the
  # contract, so a spec must be able to read the annotations it produced.
  config.before do
    @log_io = StringIO.new
    @annotations = StringIO.new
    stub_const("GITHUB_ACTIONS_ENV", nil)
  end
end

# @return [String] the per-example output repository root
def output_root
  @output_root
end

# @return [StringIO] everything the crawl's logger wrote
def log_io
  @log_io
end

# @return [Logger] a logger writing into {log_io}
def spec_logger
  @spec_logger ||= Logger.new(log_io).tap { |l| l.level = Logger::DEBUG }
end

# A context for an adapter, writing into the per-example output root with no
# pacing (a spec must not sleep) and no annotations unless a spec asks for
# them. The run's identity is the fixture's own, except the repository and the
# command, which are the dataset's: `relaton/relaton-data-<dataset>` and the
# `relaton-fetch <dataset>` a data repository's workflow runs.
#
# @param adapter [Relaton::Fetch::Adapter] the adapter that will run
# @param options [Hash] crawl options
def build_context(adapter, options = {})
  annotations = options.delete(:annotations) || false
  root = File.expand_path(options[:output] || output_root)
  telemetry = Relaton::Fetch::Telemetry.new(logger: spec_logger, io: @annotations,
                                            annotations: annotations)
  opts = Relaton::Fetch::Context.normalize_options(adapter, options)
  Relaton::Fetch::Context.new(
    adapter: adapter,
    options: opts,
    output_dir: root,
    store: Relaton::Fetch::Store.new(root),
    telemetry: telemetry,
    pacer: Relaton::Fetch::Pacing::Pacer.new(gap: 0),
    governor: Relaton::Fetch::Pacing::Governor.new,
    http: Relaton::Fetch::HTTP.new(pacer: nil, governor: nil, logger: spec_logger),
    logger: spec_logger,
    run_id: "424242",
    run_attempt: "1",
    repository: "relaton/relaton-data-#{adapter.dataset}",
    source_revision: "cafebabe",
    workflow: "Crawl",
    command: "bundle exec relaton-fetch #{adapter.dataset}",
    # The declared positional arguments a spec hands a crawl (`positionals:`,
    # by the names the adapter declared), reached by the adapter through
    # `ctx.positional` exactly as `Context.build` hands them over.
    positionals: opts.positionals,
  )
end

# The reference adapter's fixture corpus, as a crawl's `--fixture` option.
#
# @return [String]
def reference_fixture
  File.expand_path("fixtures/reference/rows.yml", __dir__)
end

# Run the reference adapter's pipeline over its fixture corpus.
#
# @param options [Hash] crawl options
# @return [Relaton::Fetch::Context] the crawl's context
def crawl_reference(**options)
  adapter = Relaton::Fetch::Adapters::Reference.new
  ctx = build_context(adapter, { extra: { fixture: reference_fixture } }.merge(options))
  adapter.run(ctx)
  ctx
end

# @return [Array<String>] every path under the output root, relative to it
def output_files(root = output_root)
  Dir[File.join(root, "**/*")].select { |p| File.file?(p) }
                             .map { |p| p.delete_prefix("#{root}/") }.sort
end
