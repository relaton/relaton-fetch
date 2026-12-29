# frozen_string_literal: true

require "socket"

RSpec.describe Relaton::Fetch::HTTP do
  let(:slept) { [] }
  let(:sleeper) { ->(secs) { slept << secs } }
  let(:url) { "https://example.test/catalogue/page" }

  def http(**opts)
    described_class.new(sleeper: sleeper, **opts)
  end

  describe "a plain GET" do
    it "sends an identifying User-Agent and returns the parsed response" do
      stub_request(:get, url).to_return(
        status: 200,
        headers: { "Content-Type" => "text/html", "X-Trace" => "abc" },
        body: "hello",
      )
      response = http.get(url)

      expect(response.status).to eq(200)
      expect(response.body).to eq("hello")
      expect(response.headers["x-trace"]).to eq("abc")
      expect(response).to be_success
      expect(WebMock).to have_requested(:get, url)
        .with(headers: { "User-Agent" => described_class::USER_AGENT })
      expect(described_class::USER_AGENT).to include("relaton-fetch")
    end

    it "tags a UTF-8 body as UTF-8" do
      stub_request(:get, url).to_return(status: 200, body: "électrotechnique")

      expect(http.get(url).body.encoding).to eq(Encoding::UTF_8)
      expect(http.get(url).body.valid_encoding?).to be(true)
    end

    it "follows a redirect" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "https://example.test/moved" })
      stub_request(:get, "https://example.test/moved").to_return(status: 200, body: "moved")

      expect(http.get(url).body).to eq("moved")
    end

    it "raises UpstreamError on a 404, without retrying" do
      stub_request(:get, url).to_return(status: 404, body: "no")

      expect { http.get(url) }.to raise_error(Relaton::Fetch::Errors::UpstreamError) { |e|
        expect(e.status).to eq(404)
      }
      expect(WebMock).to have_requested(:get, url).once
    end
  end

  describe "retries" do
    it "retries a 5xx and returns the eventual success" do
      stub_request(:get, url)
        .to_return({ status: 503, body: "busy" }, { status: 503, body: "busy" },
                   { status: 200, body: "ok" })
      agent = http

      expect(agent.get(url).body).to eq("ok")
      expect(agent.requests).to eq(3)
      expect(agent.retried).to eq(2)
      expect(slept).to eq(described_class::BACKOFF.first(2))
    end

    it "gives up after the retry budget with an UpstreamError" do
      stub_request(:get, url).to_return(status: 500, body: "boom")

      expect { http(retries: 2).get(url) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamError) { |e| expect(e.status).to eq(500) }
      expect(WebMock).to have_requested(:get, url).twice
    end

    it "retries a transport failure" do
      stub_request(:get, url).to_raise(Errno::ECONNREFUSED.new)
      stub_request(:get, url).to_return(status: 200, body: "ok")

      expect(http.get(url).body).to eq("ok")
    end

    it "does not retry a 4xx (only a transport failure or a 5xx is retried)" do
      stub_request(:get, url).to_return(status: 410, body: "gone")

      expect { http.get(url) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamError) { |e| expect(e.status).to eq(410) }
      expect(WebMock).to have_requested(:get, url).once
    end
  end

  describe "throttling" do
    it "raises Throttled on a 429 and notifies the governor with its Retry-After" do
      governor = Relaton::Fetch::Pacing::Governor.new(sleeper: sleeper, jitter: ->(_) { 0 })
      stub_request(:get, url).to_return(status: 429, headers: { "Retry-After" => "30" }, body: "")
      agent = http(governor: governor, retries: 2)

      expect { agent.get(url) }
        .to raise_error(Relaton::Fetch::Errors::Throttled) { |e| expect(e.retry_after).to eq(30) }
      expect(governor.throttle_count).to eq(2)
      expect(slept).to include(30)
      expect(agent.throttled).to eq(2)
    end

    it "stops retrying once the governor has given up" do
      governor = Relaton::Fetch::Pacing::Governor.new(sleeper: sleeper, jitter: ->(_) { 0 },
                                                      give_up_after: 1)
      stub_request(:get, url).to_return(status: 429, headers: { "Retry-After" => "1" }, body: "")
      agent = http(governor: governor, retries: 5)

      expect { agent.get(url) }.to raise_error(Relaton::Fetch::Errors::Throttled)
      expect(governor.exhausted?).to be(true)
      expect(WebMock).to have_requested(:get, url).once
    end

    it "marks the governor succeeded on a 2xx" do
      governor = Relaton::Fetch::Pacing::Governor.new(sleeper: sleeper, jitter: ->(_) { 0 })
      stub_request(:get, url).to_return(status: 200, body: "ok")
      # No pacer: this example is about the governor's round counter.
      http(governor: governor).get(url)

      expect(governor.throttle_rounds).to eq(0)
    end
  end

  describe "#paced, for a request that a flavor's own agent makes" do
    let(:governor) { Relaton::Fetch::Pacing::Governor.new(sleeper: sleeper, jitter: ->(_) { 0 }) }
    let(:pacer) { Relaton::Fetch::Pacing::Pacer.new(gap: 0) }
    let(:throttled) { Relaton::Fetch::Errors::Throttled.new(retry_after: 0, url: url) }

    it "answers the block's value and takes a slot of the shared pacer" do
      agent = http(pacer: pacer, governor: governor)

      expect(agent.paced(url) { "page" }).to eq("page")
      expect(pacer.requests).to eq(1)
      expect(agent.requests).to eq(1)
    end

    it "opens the shared cooldown on a throttle, then retries" do
      agent = http(pacer: pacer, governor: governor)
      answers = [-> { raise throttled }, -> { "page" }]

      expect(agent.paced(url) { answers.shift.call }).to eq("page")
      expect(governor.throttle_count).to eq(1)
      expect(slept.max).to be_within(1).of(Relaton::Fetch::Pacing::Governor::BASE_COOLDOWN)
      expect(agent.throttled).to eq(1)
      expect(pacer.requests).to eq(2)
    end

    it "tells the governor that a request succeeded" do
      governor.throttled!(retry_after: 0)

      http(governor: governor).paced(url) { "page" }

      expect(governor.throttle_rounds).to eq(0)
    end

    it "raises the throttle when the retry budget is spent" do
      expect { http(retries: 2).paced(url) { raise throttled } }
        .to raise_error(Relaton::Fetch::Errors::Throttled)
    end

    it "does not retry a permanent failure" do
      agent = http
      gone = Relaton::Fetch::Errors::UpstreamError.new(status: 403, url: url)

      expect { agent.paced(url) { raise gone } }.to raise_error(gone)
      expect(agent.requests).to eq(1)
    end
  end

  describe "pacing and per-host serialization" do
    it "paces every request through the shared pacer, once per attempt" do
      sleeps = []
      pacer = Relaton::Fetch::Pacing::Pacer.new(gap: 1.0,
                                                clock: -> { sleeps.size.to_f },
                                                sleeper: ->(secs) { sleeps << secs })
      stub_request(:get, url).to_return(status: 200, body: "ok")
      agent = http(pacer: pacer)

      2.times { agent.get(url) }

      expect(pacer.requests).to eq(2)
      expect(sleeps).to eq([1.0])
    end

    it "gates requests per host: two hosts get two gates" do
      stub_request(:get, url).to_return(status: 200, body: "ok")
      stub_request(:get, "https://other.test/").to_return(status: 200, body: "ok")
      agent = http

      agent.get(url)
      agent.get("https://other.test/")

      expect(agent.hosts).to contain_exactly("example.test", "other.test")
    end

    it "serializes same-host pacing: two workers cannot be inside the gate at once" do
      active = 0
      max_active = 0
      mutex = Mutex.new
      sleeper = lambda do |_secs|
        mutex.synchronize do
          active += 1
          max_active = [max_active, active].max
        end
        sleep 0.05
        mutex.synchronize { active -= 1 }
      end
      pacer = Relaton::Fetch::Pacing::Pacer.new(gap: 1.0, sleeper: sleeper)
      stub_request(:get, url).to_return(status: 200, body: "ok")
      agent = http(pacer: pacer)

      2.times.map { Thread.new { agent.get(url) } }.each(&:join)

      expect(pacer.requests).to eq(2)
      expect(max_active).to eq(1)
    end
  end

  describe "timeouts" do
    it "gives a stalled response up as a transport failure" do
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      thread = Thread.new do
        socket = server.accept
        sleep 2
        socket.close
      rescue StandardError
        nil
      end

      expect { http(read_timeout: 0.1, open_timeout: 1).get("http://127.0.0.1:#{port}/slow") }
        .to raise_error(Relaton::Fetch::Errors::UpstreamError, /ReadTimeout|Net::ReadTimeout/)
    ensure
      thread&.kill
      server&.close
    end

    it "exposes the configured timeouts" do
      agent = http(open_timeout: 3, read_timeout: 7)

      expect(agent.open_timeout).to eq(3)
      expect(agent.read_timeout).to eq(7)
    end
  end

  describe "POST" do
    it "sends a Hash body as a url-encoded form" do
      stub_request(:post, url).with(body: "a=1&b=2").to_return(status: 200, body: "ok")

      expect(http.post(url, { "a" => 1, "b" => 2 }).body).to eq("ok")
    end
  end
end
