# frozen_string_literal: true

require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

desc "Run the spec suite (the default task)"
task default: :spec

desc "Build the gem into pkg/"
task :build do
  system "gem build relaton-fetch.gemspec && mkdir -p pkg && mv relaton-fetch-*.gem pkg/"
end
