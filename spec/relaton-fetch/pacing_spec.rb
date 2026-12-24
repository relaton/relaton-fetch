# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Pacing::Pacer do
  # A hand-driven clock: the specs exercise the arithmetic, not wall time.
  let(:now) { [0.0] }
  let(:slept) { [] }
  let(:clock) { -> { now[0] } }
  let(:sleeper) { ->(secs) { slept << secs; now[0] += secs } }

  def pacer(gap: 1.0, mode: :slot)
    described_class.new(gap: gap, mode: mode, clock: clock, sleeper: sleeper)
  end

  it "lets the first request go immediately" do
    expect(pacer.wait).to eq(0.0)
    expect(slept).to be_empty
  end

  it "spaces consecutive reservations by the gap" do
    p = pacer(gap: 2.0)

    expect(p.wait).to eq(0.0)
    expect(p.wait).to eq(2.0)
    expect(p.wait).to eq(2.0)
    expect(slept).to eq([2.0, 2.0])
  end

  it "counts the requests it paced and the time it slept" do
    p = pacer(gap: 1.5)
    2.times { p.wait }

    expect(p.requests).to eq(2)
    expect(p.slept).to eq(1.5)
  end

  it "does not bank up slots while idle: the timeline catches up to now" do
    p = pacer(gap: 2.0)
    p.wait
    now[0] += 10.0 # a long stall (a cooldown, a slow write)

    expect(p.wait).to eq(0.0)
  end

  it "does not pace at gap zero" do
    p = pacer(gap: 0)
    3.times { expect(p.wait).to eq(0.0) }
  end

  it "clamps a negative gap to zero" do
    expect(pacer(gap: -5).gap).to eq(0.0)
  end

  it "sleeps the whole gap before every request in :fixed mode" do
    p = pacer(gap: 1.0, mode: :fixed)

    expect(p.wait).to eq(1.0)
    expect(p.wait).to eq(1.0)
    expect(slept).to eq([1.0, 1.0])
  end

  it "resets its timeline and counters" do
    p = pacer(gap: 1.0)
    p.wait
    p.wait
    p.reset!

    expect(p.requests).to eq(0)
    expect(p.slept).to eq(0.0)
    expect(p.wait).to eq(0.0)
  end

  it "is thread-safe: every one of N threads reserves its own slot, one gap apart" do
    reservations = []
    mutex = Mutex.new
    p = described_class.new(
      gap: 1.0,
      clock: -> { mutex.synchronize { reservations.size.to_f } },
      sleeper: ->(secs) { mutex.synchronize { reservations << secs } },
    )
    8.times.map { Thread.new { p.wait } }.each(&:join)

    expect(p.requests).to eq(8)
    # Slots 1..8 → seven waiters sleep 1.0 (the last one's slot is 7.0 ahead).
    expect(reservations.size).to eq(7)
    expect(reservations.uniq).to eq([1.0])
  end
end

RSpec.describe Relaton::Fetch::Pacing::Governor do
  let(:now) { [0.0] }
  let(:slept) { [] }
  let(:clock) { -> { now[0] } }
  let(:sleeper) { ->(secs) { slept << secs; now[0] += secs } }

  def governor(**opts)
    described_class.new(clock: clock, sleeper: sleeper, jitter: ->(_) { 0 }, **opts)
  end

  it "does not wait when nothing has throttled" do
    expect(governor.wait).to eq(0.0)
    expect(slept).to be_empty
  end

  it "opens a cooldown on a throttle, and every waiter observes it" do
    g = governor
    g.throttled!

    expect(g.wait).to eq(60.0)
    expect(g.wait).to eq(0.0) # the same deadline, already passed
  end

  it "escalates: 60, 120, 240, 480 seconds" do
    g = governor
    waits = 4.times.map do
      g.throttled!
      g.wait
    end

    expect(waits).to eq([60.0, 120.0, 240.0, 480.0])
    expect(g.throttle_rounds).to eq(4)
  end

  it "takes a Retry-After as a floor, never as a discount" do
    g = governor
    g.throttled!(retry_after: 300)

    expect(g.wait).to eq(300.0)
  end

  it "never exceeds the ceiling" do
    g = governor
    g.throttled!(retry_after: 100_000)

    expect(g.wait).to eq(described_class::MAX_COOLDOWN.to_f)
  end

  it "resets the ladder on a success" do
    g = governor
    g.throttled!
    g.wait
    g.succeeded!

    expect(g.throttle_rounds).to eq(0)
    g.throttled!
    expect(g.wait).to eq(60.0)
  end

  it "latches the give-up after GIVE_UP_AFTER rounds with no success" do
    g = governor
    (described_class::GIVE_UP_AFTER - 1).times do
      g.throttled!
      g.wait
    end
    expect(g.exhausted?).to be(false)

    expect(g.throttled!).to be(true)
    expect(g.exhausted?).to be(true)
    expect(g.give_up_rounds).to eq(described_class::GIVE_UP_AFTER)
    expect(g.wait).to eq(0.0) # nothing left to wait for once given up
  end

  it "does not let a late success unlatch a given-up crawl" do
    g = governor
    described_class::GIVE_UP_AFTER.times { g.throttled!; now[0] += 1000 }
    g.succeeded!

    expect(g.exhausted?).to be(true)
  end

  it "counts every throttle" do
    g = governor
    2.times { g.throttled!; now[0] += 1000 }

    expect(g.throttle_count).to eq(2)
  end

  it "reads its duration knobs from the environment under its own prefix" do
    EnvHelper.with("RELATON_FETCH_THROTTLE_BASE" => "5", "RELATON_FETCH_THROTTLE_MAX" => "20") do
      g = governor
      expect(g.base).to eq(5)
      expect(g.max).to eq(20)
      g.throttled!
      expect(g.wait).to eq(5.0)
    end
  end

  it "treats a blank or non-positive env knob as unset" do
    EnvHelper.with("RELATON_FETCH_THROTTLE_BASE" => "0") do
      expect(governor.base).to eq(described_class::BASE_COOLDOWN)
    end
  end

  it "knows which errors mean throttled" do
    expect(described_class.throttle?(Relaton::Fetch::Errors::Throttled.new(nil))).to be(true)
    expect(described_class.throttle?(Relaton::Fetch::Errors::UpstreamChanged.new("x"))).to be(false)
  end

  describe ".seconds_from" do
    it "reads delta-seconds" do
      expect(described_class.seconds_from("120")).to eq(120)
    end

    it "reads an HTTP-date in the future" do
      future = (Time.now + 60).httpdate

      expect(described_class.seconds_from(future)).to be_between(1, 61)
    end

    it "reads an HTTP-date in the past as zero" do
      expect(described_class.seconds_from((Time.now - 3600).httpdate)).to eq(0)
    end

    it "answers nil for a blank or unparseable value" do
      expect(described_class.seconds_from("")).to be_nil
      expect(described_class.seconds_from("soon")).to be_nil
    end
  end
end
