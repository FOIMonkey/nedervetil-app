require 'spec_helper'

RSpec.describe 'Cleaning up after a sandboxed step' do
  let(:pdf) { file_fixture('interesting.pdf').binread }

  before do
    allow(AlaveteliConfiguration).to receive(:sandbox_converters).
      and_return('required')
    problem = AlaveteliSandbox.volume_problem
    skip "the sandbox can't run here: #{problem}" if problem
    begin
      AlaveteliSandbox.self_test
    rescue AlaveteliSandbox::Error => e
      skip "the sandbox can't run here: #{e.message}"
    end
  end

  # What each of this process's open descriptors leads to.
  def descriptors
    Dir.children('/proc/self/fd').filter_map do |descriptor|
      File.readlink("/proc/self/fd/#{descriptor}")
    rescue SystemCallError
      nil
    end
  end

  # Runs a step, and gives the block the namespace the cleanup looks through.
  def during_cleanup
    seen = []
    allow_any_instance_of(AlaveteliSandbox::ProcessRunner).
      to receive(:drain).and_wrap_original do |original, namespace|
        seen << yield(namespace)
        original.call(namespace)
      end
    text = AlaveteliSandbox.job(input: pdf, input_name: 'input.pdf') do |job|
      job.run('pdftotext', '-enc', 'UTF-8', job.input, '-').stdout
    end
    expect(text).to include('thisisthebody')
    seen
  end

  # The cleanup finds a step's processes by the number of its PID namespace,
  # and the kernel gives that number to a new namespace as soon as the old
  # one has gone: to another step's sandbox, if one starts just then. A
  # namespace that is held open keeps its number.
  it 'holds the sandbox’s PID namespace open until the cleanup is over' do
    seen = during_cleanup do |namespace|
      [namespace, descriptors.include?(namespace)]
    end

    expect(seen).to contain_exactly([match(/\Apid:\[\d+\]\z/), true])
    expect(descriptors).not_to include(seen.first.first)
  end

  it 'gives the held namespace to no program started in that time' do
    seen = during_cleanup do
      IO.popen(%w[ls -l /proc/self/fd], &:read)
    end

    expect(seen.size).to eq(1)
    expect(seen.first).to include('/proc/')
    expect(seen.first).not_to include('pid:[')
  end
end
