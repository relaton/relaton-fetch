RSpec.describe Relaton::Fetch::Fetchers::Niso, :no_index_fixture do
  let(:fixture_dir) { File.expand_path("../../fixtures/niso/fetcher", __dir__) }
  let(:pages) do
    Dir[File.join(fixture_dir, "crossref/page-*.json")].sort.map { |f| File.read f }
  end
  let(:url) { %r{\Ahttps://api\.crossref\.org/prefixes/10\.3789/works\?} }

  def stub_page(cursor, body)
    stub_request(:get, url)
      .with(query: hash_including("filter" => "type:standard",
                                  "cursor" => cursor))
      .to_return(status: 200, body: body,
                 headers: { "Content-Type" => "application/json" })
  end

  def crawl
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        described_class.fetch("niso-crossref", output: "data", format: "yaml")
        yield dir
      end
    end
  end

  before do
    allow_any_instance_of(described_class).to receive(:sleep)
    allow_any_instance_of(Relaton::Core::Pacer).to receive(:wait)
    Relaton::Index.close(:niso)
    stub_page "*", pages[0]
    stub_page "cursor-2", pages[1]
    stub_page "cursor-3", pages[2]
  end

  it "writes one file per Crossref record" do
    crawl do
      files = Dir["data/*.yaml"].map { |f| File.basename f }.sort
      expect(files).to eq %w[
        ansi-niso-lbc-z39-78-2000-r2018.yaml
        ansi-niso-z39-23-1997-s2015.yaml
        ansi-niso-z39-83-2-2012.yaml
        ansi-niso-z39-88-2004-r2010.yaml
        ansi-niso-z39-96-2021.yaml
        niso-rp-2005-02.yaml
        niso-rp-30-2020.yaml
        niso-rp-30-2023.yaml
        niso-rp-40-2021.yaml
        niso-rp-7-2012.yaml
        niso-rp-8-2008.yaml
        niso-rp-8-2026.yaml
      ]
    end
  end

  it "gives a NISO record its designation as the primary identifier" do
    crawl do
      item = Relaton::Niso::Item.from_yaml File.read("data/niso-rp-30-2020.yaml")
      ids = item.docidentifier.map { |d| [d.type, d.content, d.primary] }
      expect(ids).to eq [["NISO", "NISO RP-30-2020", true],
                         ["DOI", "10.3789/niso-rp-30-2020", nil]]
      expect([item.ext.doctype.content, item.ext.flavor]).to eq %w[standard niso]
      expect(item.date.map do |d|
        [d.type, d.at.to_s]
      end).to include ["published", "2020"], ["approved", "2020-07-06"]
      expect(item.abstract).to eq []
    end
  end

  it "gives a joint ANSI/NISO record its printed designation and mark" do
    crawl do
      item = Relaton::Niso::Item.from_yaml File.read(
        "data/ansi-niso-lbc-z39-78-2000-r2018.yaml"
      )
      expect(item.docidentifier.first).to have_attributes(
        type: "ANSI/NISO",
        content: "ANSI/NISO/LBC Z39.78-2000 (R2018)",
        primary: true,
      )
      expect(item.date.detect { |d| d.type == "published" }.at.to_s).to eq "2000"
    end
  end

  it "uses the DOI's RP number when the title omits it" do
    crawl do
      item = Relaton::Niso::Item.from_yaml File.read("data/niso-rp-40-2021.yaml")
      expect(item.docidentifier.first.content).to eq "NISO RP-40-2021"
      expect(item.title.first.content).to eq "NISO JATS4R Software Citations v1.0"
    end
  end

  it "writes no fetch date, so a later crawl leaves the files unchanged" do
    first = crawl { Dir["data/*.yaml"].to_h { |f| [f, File.read(f)] } }
    allow(Date).to receive(:today).and_return(Date.today + 1)
    second = crawl { Dir["data/*.yaml"].to_h { |f| [f, File.read(f)] } }
    expect(first.values).to all(satisfy { |yaml| !yaml.match?(/^fetched:/) })
    expect(second).to eq first
  end

  it "indexes every record, including the ANSI/NISO rows, with its pubid" do
    crawl do
      rows = YAML.load_file("#{Relaton::Niso::INDEXFILE}.yaml",
                            permitted_classes: [Symbol])
      expect(rows.size).to eq 12
      ids = rows.map { |r| Pubid.from_hash(r[:id]) }
      expect(ids.map(&:class).uniq).to contain_exactly(
        Pubid::Niso::Identifiers::Rp,
        Pubid::Ansi::Identifiers::Standard,
      )
      expect(ids.map(&:to_s)).to include(
        "NISO RP-30-2020", "NISO RP-30-2023", "NISO RP-2005-02",
        "ANSI/NISO Z39.88-2004 (R2010)",
        "ANSI/NISO/LBC Z39.78-2000 (R2018)",
        "ANSI/NISO Z39.83-2-2012",
      )
    end
  end

  it "skips a work that is not a NISO designation" do
    page = JSON.parse pages[2]
    work = page["message"]["items"].first.merge(
      "DOI" => "10.3789/other-1-2020", "title" => ["An unrelated deposit"],
    )
    page["message"]["items"] = [work]
    stub_page "cursor-3", page.to_json
    crawl do
      expect(Dir["data/*.yaml"].size).to eq 8
    end
  end

  it "retries a page after a transport error" do
    stub_request(:get, url).with(query: hash_including("cursor" => "*"))
      .to_raise(Net::ReadTimeout).then.to_return(status: 200, body: pages[0])
    crawl { expect(Dir["data/*.yaml"].size).to eq 12 }
  end

  it "retries a page Crossref throttles" do
    stub_request(:get, url).with(query: hash_including("cursor" => "*"))
      .to_return({ status: 429, body: "",
                   headers: { "x-rate-limit-interval" => "1s" } },
                 { status: 200, body: pages[0] })
    crawl { expect(Dir["data/*.yaml"].size).to eq 12 }
  end

  it "fails the crawl when Crossref keeps failing" do
    stub_request(:get,
                 url).with(query: hash_including("cursor" => "*")).to_return(status: 503)
    expect do
      crawl do
        nil
      end
    end.to raise_error Relaton::RequestError, /after 5 attempts/
  end

  it "refuses an unknown source" do
    expect { described_class.new("data", "yaml").fetch("niso-web") }
      .to raise_error ArgumentError, /niso-web/
  end
end
