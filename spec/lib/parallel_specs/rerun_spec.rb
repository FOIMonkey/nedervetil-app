require 'spec_helper'
require Rails.root.join('lib/parallel_specs/rerun')

RSpec.describe ParallelSpecs::Rerun do
  def example(id, status, file_path: id[/\A[^\[]+/])
    { 'id' => id, 'status' => status, 'file_path' => file_path }
  end

  let(:shared) do
    example('./spec/lib/copy_rules_spec.rb[1:6]', 'failed',
            file_path: './spec/support/copy_rules.rb')
  end

  describe '.files' do
    it 'reruns the spec file that included shared examples' do
      expect(described_class.files([shared])).
        to eq(['spec/lib/copy_rules_spec.rb'])
    end

    it 'names each file once' do
      failed = [example('./spec/a_spec.rb[1:1]', 'failed'),
                example('./spec/a_spec.rb[1:2:1]', 'failed')]
      expect(described_class.files(failed)).to eq(['spec/a_spec.rb'])
    end
  end

  describe '.sort' do
    let(:first) { example('./spec/a_spec.rb[1:1]', 'failed') }

    it 'calls an example that passed alone unsteady' do
      rerun = [example('./spec/a_spec.rb[1:1]', 'passed')]
      expect(described_class.sort([first], rerun)).to eq([[], [first]])
    end

    it 'keeps an example that failed again, as the run alone saw it' do
      again = example('./spec/a_spec.rb[1:1]', 'failed')
      expect(described_class.sort([first], [again])).to eq([[again], []])
    end

    it 'keeps an example the run alone did not run' do
      rerun = [example('./spec/support/copy_rules.rb[1:1]', 'passed')]
      expect(described_class.sort([shared], rerun)).to eq([[shared], []])
    end

    it 'keeps an example that was pending alone' do
      rerun = [example('./spec/a_spec.rb[1:1]', 'pending')]
      expect(described_class.sort([first], rerun)).to eq([[first], []])
    end

    it 'fails on an example that failed only alone' do
      other = example('./spec/a_spec.rb[1:2]', 'failed')
      rerun = [example('./spec/a_spec.rb[1:1]', 'passed'), other]
      expect(described_class.sort([first], rerun)).to eq([[other], [first]])
    end

    it 'keeps every failure when the run alone could not be read' do
      expect(described_class.sort([first], nil)).to eq([[first], []])
    end
  end
end
