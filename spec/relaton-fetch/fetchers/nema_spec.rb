RSpec.describe Relaton::Fetch::Fetchers::Nema, :no_index_fixture do
  let(:fixture_dir) { File.expand_path("../../fixtures/nema/fetcher", __dir__) }
  let(:pages) do
    Dir[File.join(fixture_dir, "store/page-*.json")].sort.map { |f| File.read f }
  end
  let(:url) { %r{\Ahttps://commerce\.makeitelectric\.store/store/products\?} }

  def stub_page(offset, body)
    stub_request(:get, url)
      .with(query: hash_including("offset" => offset.to_s))
      .to_return(status: 200, body: body,
                 headers: { "Content-Type" => "application/json" })
  end

  def crawl
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        described_class.fetch("nema-store", output: "data", format: "yaml")
        yield dir
      end
    end
  end

  before do
    allow_any_instance_of(described_class).to receive(:sleep)
    allow_any_instance_of(Relaton::Core::Pacer).to receive(:wait)
    Relaton::Index.close(:nema)
    stub_page 0, pages[0]
    stub_page 3, pages[1]
  end

  it "writes one file per store product" do
    crawl do
      files = Dir["data/*.yaml"].map { |f| File.basename f }.sort
      expect(files).to eq %w[
        ansi-nema-fi-3-2004.yaml
        ansi-nema-mw-01000-2025.yaml
        nema-lsd-27-2012.yaml
        nema-mg-10070-2026.yaml
        ntcip-2304-2002.yaml
      ]
    end
  end

  it "gives a NEMA record its designation as the primary identifier" do
    crawl do
      item = Relaton::Nema::Item.from_yaml File.read("data/nema-mg-10070-2026.yaml")
      ids = item.docidentifier.map { |d| [d.type, d.content, d.primary] }
      expect(ids).to eq [["NEMA", "NEMA MG 10070-2026", true]]
      expect([item.ext.doctype.content, item.ext.flavor]).to eq %w[standard nema]
      expect(item.title.first.content).to eq "NEMA BE/CE Design Motors"
      expect(item.date.map do |d|
        [d.type, d.at.to_s]
      end).to include ["published", "2026-10-09"]
      expect(item.status.stage.content).to eq "published"
      sizes = item.size.value.map { |v| [v.type, v.content] }
      expect(sizes).to include ["pages", "17"], ["fileSize", "379 KB"],
                               ["format", "PDF"]
      expect(item.source.map { |s| [s.type, s.content] }).to include(
        ["src", "https://www.makeitelectric.store/us/view-details/" \
                "nema-bece-design-motors"],
        ["product_id", "prod_01M4TM4ST8YMPRJPKBAWR79M92"],
      )
      expect(item.abstract).to eq []
    end
  end

  it "keeps the designation as the store prints it" do
    crawl do
      item = Relaton::Nema::Item.from_yaml File.read(
        "data/ansi-nema-mw-01000-2025.yaml"
      )
      expect(item.docidentifier.first.content).to eq "ANSI NEMA MW 01000-2025"
      expect(item.docidentifier.first.type).to eq "NEMA"
    end
  end

  it "writes no fetch date, so a later crawl leaves the files unchanged" do
    first = crawl { Dir["data/*.yaml"].to_h { |f| [f, File.read(f)] } }
    allow(Date).to receive(:today).and_return(Date.today + 1)
    second = crawl { Dir["data/*.yaml"].to_h { |f| [f, File.read(f)] } }
    expect(first.values).to all(satisfy { |yaml| !yaml.match?(/^fetched:/) })
    expect(second).to eq first
  end

  it "indexes every record the grammar reads" do
    crawl do
      rows = YAML.load_file("#{Relaton::Nema::INDEXFILE}.yaml",
                            permitted_classes: [Symbol])
      expect(rows.size).to eq 4
      ids = rows.map { |r| Pubid.from_hash(r[:id]) }
      expect(ids.map(&:class).uniq)
        .to contain_exactly Pubid::Nema::Identifiers::Standard
      expect(ids.map(&:to_s)).to include(
        "NEMA MG 10070-2026", "ANSI/NEMA MW 01000-2025",
        "ANSI/NEMA FI 3-2004", "NEMA LSD 27-2012"
      )
    end
  end

  it "writes the record of a designation the grammar cannot read but leaves it out of the index" do
    crawl do
      expect(File.exist?("data/ntcip-2304-2002.yaml")).to be true
      rows = YAML.load_file("#{Relaton::Nema::INDEXFILE}.yaml",
                            permitted_classes: [Symbol])
      expect(rows.map { |r| r[:file] }).not_to include "data/ntcip-2304-2002.yaml"
    end
  end

  it "retries a page after a transport error" do
    stub_request(:get, url).with(query: hash_including("offset" => "0"))
      .to_raise(Net::ReadTimeout).then
      .to_return(status: 200, body: pages[0])
    crawl { expect(Dir["data/*.yaml"].size).to eq 5 }
  end

  it "retries a page the store throttles" do
    stub_request(:get, url).with(query: hash_including("offset" => "0"))
      .to_return({ status: 429, body: "" }, { status: 200, body: pages[0] })
    crawl { expect(Dir["data/*.yaml"].size).to eq 5 }
  end

  it "fails the crawl when the store keeps failing" do
    stub_request(:get, url).with(query: hash_including("offset" => "0"))
      .to_return(status: 503)
    expect do
      crawl do
        nil
      end
    end.to raise_error Relaton::RequestError, /after 5 attempts/
  end

  it "refuses an unknown source" do
    expect { described_class.new("data", "yaml").fetch("nema-web") }
      .to raise_error ArgumentError, /nema-web/
  end
end
