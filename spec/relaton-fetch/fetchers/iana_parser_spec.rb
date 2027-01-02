RSpec.describe Relaton::Fetch::Fetchers::Iana::Parser do
  let(:fixture_dir) { File.expand_path("../../fixtures/iana/fetcher", __dir__) }
  let(:ns) { { "xmlns" => "http://www.iana.org/assignments" } }
  it "initialize" do
    expect(described_class).to receive(:new).with(nil, nil, {}).and_call_original
    expect(described_class.parse(nil)).to be_nil
  end

  context "instance" do
    let(:xml) { Moxml.parse File.read(File.join(fixture_dir, "rpki.xml"), encoding: "UTF-8") }

    subject do
      described_class.new xml.at_xpath("/xmlns:registry", ns), nil
    end

    it "parse" do
      bib = subject.parse
      xml = bib.to_xml bibdata: true
      file = File.join(fixture_dir, "rpki_bib.xml")
      File.write file, xml, encoding: "UTF-8" unless File.exist? file
      expect(xml).to eq File.read(file, encoding: "UTF-8").strip
    end

    it "replace slash in anchor" do
      doc = xml.at_xpath("/xmlns:registry", ns)
      root_doc = described_class.parse doc
      registry = doc.at_xpath("./xmlns:registry", ns)
      parser = described_class.new registry, root_doc
      expect(parser.anchor).to eq "RPKI__SIGNED-OBJECTS"
    end
  end
end
