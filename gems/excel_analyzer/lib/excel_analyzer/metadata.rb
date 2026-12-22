# frozen_string_literal: true

require 'excel_analyzer/probe'
require 'office_package/excel_metadata'

module ExcelAnalyzer
  ##
  # Checks an Excel (.xlsx/.xlsm/.xltx/.xltm) workbook for hidden data such as
  # hidden rows, columns, sheets, pivot caches, data models, named ranges and
  # external links using OfficePackage::ExcelMetadata.
  class Metadata
    # The two readers return counts and errors keyed by the embedded part.
    def self.embedded_results(embedded)
      embedded.fetch(:spreadsheets).map { |item| item.fetch(:counts) } +
        embedded.fetch(:errors).map { |item| { error: item.fetch(:error) } }
    end

    def self.embedded(bytes)
      legacy = []
      embedded = OfficePackage::ExcelMetadata.embedded(bytes) do |_part, xls|
        # A caller loading only Metadata needs the converter for legacy files.
        require 'excel_analyzer'
        legacy << XlsAnalyzer.probe_bytes(xls)
      end
      # Give scan errors precedence over conversion errors, as in the worker.
      embedded_results(embedded) + legacy
    end

    def initialize(source)
      @bytes = read_bytes(source)
    end

    def to_h
      @to_h ||= begin
        counts = OfficePackage::ExcelMetadata.call(@bytes)
        Probe.combine_problems(self.class.embedded(@bytes), base: counts)
      end
    end

    private

    def read_bytes(source)
      if defined?(::Zip::File) && source.is_a?(::Zip::File)
        File.binread(source.name)
      elsif source.respond_to?(:read)
        source.rewind if source.respond_to?(:rewind)
        source.read.to_s.b
      elsif source.is_a?(Pathname) ||
            (source.is_a?(String) && !source.b.include?("\0") &&
             File.file?(source))
        File.binread(source)
      else
        source.to_s.b
      end
    end
  end
end
