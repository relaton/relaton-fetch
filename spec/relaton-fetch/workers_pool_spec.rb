# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Workers::Pool do
  it "clamps a size below one to one worker" do
    expect(described_class.new(0).size).to eq(1)
    expect(described_class.new(-3).size).to eq(1)
  end

  it "maps every item through the block" do
    pool = described_class.new(3)

    results = pool.map((1..20).to_a) { |n| n * 2 }.to_a

    expect(results.sort).to eq((1..20).map { |n| n * 2 })
  end

  it "maps with one worker too" do
    pool = described_class.new(1)

    expect(pool.map(%w[a b c], &:upcase).to_a).to eq(%w[A B C])
  end

  it "yields results as they arrive, streamed" do
    pool = described_class.new(2)
    seen = []

    pool.map((1..6).to_a) { |n| n }.each { |result| seen << result }

    expect(seen.sort).to eq([1, 2, 3, 4, 5, 6])
  end

  it "returns an enumerator when no block is given" do
    pool = described_class.new(2)

    expect(pool.map([1, 2])).to be_a(Enumerator)
  end

  it "re-raises an error the block raises, on the consumer thread" do
    pool = described_class.new(2)

    expect do
      # `map` is lazy: the workers start when the enumerator is consumed.
      pool.map((1..5).to_a) { |n| raise "boom at #{n}" if n == 3 }.to_a
    end.to raise_error(RuntimeError, /boom at 3/)
  end

  it "stops cleanly when the block raises: the pool does not deadlock" do
    pool = described_class.new(4)
    checked = []

    expect do
      pool.map((1..500).to_a) do |n|
        raise "stop" if n == 10

        checked << n
      end.to_a
    end.to raise_error(RuntimeError, /stop/)
    expect(checked.size).to be < 500
  end

  it "stops and joins its threads when the consumer raises (relaton-fetch#45)" do
    pool = described_class.new(4)

    expect do
      pool.map((1..500).to_a) { |n| n * 2 }.each { |_n| raise "consumer broke" }
    end.to raise_error(RuntimeError, /consumer broke/)

    leftover = Thread.list.select do |thread|
      thread.alive? && (thread.backtrace || []).any? { |line| line.include?("workers/pool.rb") }
    end
    expect(leftover).to be_empty
  end

  it "surfaces a broken enumeration on the consumer thread" do
    pool = described_class.new(2)
    broken = Enumerator.new do |y|
      y << 1
      raise "the catalogue walk died"
    end

    expect { pool.map(broken) { |n| n }.to_a }
      .to raise_error(RuntimeError, /catalogue walk died/)
  end
end
