# frozen_string_literal: true

require "spec_helper"

RSpec.describe ExcelAnalyzer::Probe do
  include ExcelAnalyzer::Probe

  def fixture(filename)
    File.open(File.join(__dir__, "../fixtures/#{filename}"))
  end

  it "does not error if workbook has chartsheets" do
    xlsx = fixture("chartsheet.xlsx")
    expect(probe(xlsx)).to be_a(Hash)
  end

  it "does not error if workbook has hidden cols that intersect a blank row" do
    xlsx = fixture("hidden-cols-blank-row.xlsx")
    expect(probe(xlsx)).to be_a(Hash)
  end

  describe ".combine_problems" do
    let(:base) { described_class::ZERO_COUNTS.merge(hidden_rows: 2) }

    it "applies the hidden row threshold to each workbook separately" do
      results = [{ hidden_rows: 4 }, { hidden_rows: 5 }]
      expect(combine_problems(results)).to be_nil
      expect(ExcelAnalyzer.combine_with_base(base, results)).to eq(base)
    end

    it "counts the outer workbook and only the flagged inner workbooks" do
      results = [{ hidden_rows: 4 }, { hidden_rows: 6 }, { hidden_sheets: 1 }]
      expect(ExcelAnalyzer.combine_with_base(base, results)).
        to eq(base.merge(hidden_rows: 8, hidden_sheets: 1))
    end

    it "returns the first embedded error ahead of any counts" do
      results = [{ hidden_rows: 6 }, { error: "unreadable" }, { error: "last" }]
      expect(ExcelAnalyzer.combine_with_base(base, results)).
        to eq(error: "unreadable")
    end
  end
end
