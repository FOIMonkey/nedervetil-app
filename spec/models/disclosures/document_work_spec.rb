require 'spec_helper'
require 'timeout'

RSpec.describe Disclosures::DocumentWork do
  include ActiveJob::TestHelper
  include DisclosuresHelpers

  let(:owner) { FactoryBot.create(:user) }
  let(:request) { FactoryBot.create(:info_request, user: owner) }
  let(:document) do
    delivered_document(request, 'minutes.txt', 'text/plain', 'Council minutes')
  end
  let(:work) { enqueue_check }

  def enqueue_check
    described_class.enqueue!('name_check', [document], user: owner)
  end

  it 'releases its claim on Sidekiq shutdown so redelivery can finish the work' do
    allow(Disclosures::Checks).to receive(:personal).and_raise(Sidekiq::Shutdown)

    expect { Disclosures::RenderJob.perform_now(work.id) }.
      to raise_error(Sidekiq::Shutdown)
    expect(work.reload.status).to eq('queued')

    allow(Disclosures::Checks).to receive(:personal).and_return([])
    Disclosures::RenderJob.perform_now(work.id)
    expect(work.reload).to be_succeeded
  end

  it 'reclaims a stale running receipt when the job is redelivered' do
    expect(work.start!).to be(true)
    travel(described_class::RUNNING_LIMIT + 1.minute)

    allow(Disclosures::Checks).to receive(:personal) do
      expect(work.retry!).to eq(0)
      expect(work.reload.status).to eq('running')
      []
    end

    Disclosures::RenderJob.perform_now(work.id)
    expect(work.reload).to be_succeeded
  end

  it 'queues fresh work when a lost job has left a stale running receipt' do
    expect(work.start!).to be(true)
    travel(described_class::RUNNING_LIMIT + 1.minute)
    expect(work.reload).not_to be_active

    replacement = nil
    expect { replacement = enqueue_check }.
      to have_enqueued_job(Disclosures::RenderJob).on_queue('documents').once
    expect(replacement).not_to eq(work)
    expect(work.reload.status).to eq('failed')
    expect(replacement).to be_active
  end

  it 'keeps a long-running job active when it renews its claim' do
    expect(work.start!).to be(true)
    travel(described_class::RUNNING_LIMIT - 1.minute)
    expect(work.heartbeat!).to eq(1)
    travel(2.minutes)

    expect(work.reload).to be_active
    expect(enqueue_check).to eq(work)
    expect(described_class.find(work.id).start!).to be(false)
  end

  it 'keeps a successful name check after the idle limit' do
    expect(work.start!).to be(true)
    work.finish!(pages: { document.id => [1] })
    travel(described_class::IDLE_LIMIT + 1.minute)

    expect { expect(enqueue_check).to eq(work) }.
      not_to have_enqueued_job(Disclosures::RenderJob)
    expect(work.reload).to be_succeeded
    expect(work.result.fetch('pages')).to eq(document.id.to_s => [1])
  end

  context 'on separate database connections' do
    self.use_transactional_tests = false

    it 'deduplicates two requests that try to create the same receipt' do
      current = document
      ready = Queue.new
      resume = Queue.new
      allow(described_class).to receive(:create_or_find_by!).
        and_wrap_original do |create, *args, &block|
          ready << true
          Timeout.timeout(10) { resume.pop }
          create.call(*args, &block)
        end

      callers = Array.new(2) do
        Thread.new do
          described_class.connection_pool.with_connection do
            file = Disclosures::Document.find(current.id)
            described_class.enqueue!('name_check', [file], user: file.requester)
          end
        end
      end
      Timeout.timeout(10) { 2.times { ready.pop } }
      2.times { resume << true }
      first, second = Timeout.timeout(10) { callers.map(&:value) }

      expect(first).to eq(second)
      expect(described_class.where(document: current).count).to eq(1)
      expect(Disclosures::RenderJob).to have_been_enqueued.with(first.id).once
    ensure
      2.times { resume << true } if resume
      callers&.each { |thread| thread.join(10) }
      current&.destroy!
      authority = request.public_body
      request.destroy!
      authority.destroy!
      owner.destroy!
    end
  end
end
