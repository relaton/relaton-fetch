# frozen_string_literal: true

module Relaton
  module Fetch
    # Concurrency primitives. One class: the worker pool the fetch step runs
    # in. `--workers N` is its size; `--delay` is the pacer's gap, and the two
    # are independent on purpose (more workers hide latency, they never raise
    # the request rate — see {Pacing::Pacer}).
    module Workers
      autoload :Pool, "relaton-fetch/workers/pool"
    end
  end
end
