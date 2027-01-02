# frozen_string_literal: true

require "vcr"

VCR.configure do |config|
  config.cassette_library_dir = File.expand_path("../vcr_cassettes", __dir__)
  config.default_cassette_options = {
    clean_outdated_http_interactions: true,
    re_record_interval: nil,
    record: :none,
    preserve_exact_body_bytes: true,
  }
  config.hook_into :webmock
  config.configure_rspec_metadata!
end
