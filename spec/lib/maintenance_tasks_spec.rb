require 'spec_helper'
require 'rake'

# The tasks config/crontab-example schedules.
RSpec.describe 'Maintenance tasks' do
  before(:all) do
    unless Rake::Task.task_defined?('documents:clean_up')
      Rails.application.load_tasks
    end
  end

  def run(name)
    Rake::Task[name].reenable
    Rake::Task[name].invoke
  end

  it 'clears expired attachment edits, then expired regulator packs' do
    expect(AttachmentManagement::CleanupJob).to receive(:perform_now).ordered
    expect(RegulatorPack).to receive(:purge_expired!).ordered
    run('documents:clean_up')
  end

  it 'checks failed readings again and fetches regulators’ decisions, saying what it did' do
    allow(IncomingAttention::Recovery).to receive(:run).and_return(2)
    allow(AuthorityFeeds::Fetch).
      to receive(:run).and_return({ 'ico_decisions' => 3 })
    expect { run('incoming_attention:recover') }.to output("2\n").to_stdout
    expect { run('authority_feeds:fetch') }.
      to output("{\"ico_decisions\":3}\n").to_stdout
  end

  it 'writes the sitemap file' do
    expect(PublicSitemap).to receive(:write!)
    run('sitemap:generate')
  end

  it 'logs overdue events before very overdue events' do
    expect(InfoRequest).to receive(:log_overdue_events).ordered
    expect(InfoRequest).to receive(:log_very_overdue_events).ordered

    run('stats:update_overdue_info_request_events')
  end

  it 'preserves an account banned after the unused-user batch was selected' do
    first, second = FactoryBot.create_list(:user, 2, :unused,
                                           created_at: 3.years.ago)
    allow(User).to receive(:unused).and_wrap_original do |original|
      original.call.where(id: [first.id, second.id])
    end
    allow_any_instance_of(User).to receive(:destroy).
      and_wrap_original do |original|
        if original.receiver.id == first.id
          second.update!(ban_text: 'Suspended')
        end
        original.call
      end

    run('users:destroy_unused')

    expect(User.exists?(first.id)).to be false
    expect(second.reload).to be_banned
  end

  it 'reports eligible MTA rejections without applying them by default' do
    env = ENV.to_h.except('DRYRUN').
      merge('REJECTED_THRESHOLD' => '3', 'AGE_IN_MONTHS' => '5')
    stub_const('ENV', env)
    request = FactoryBot.create(
      :info_request, allow_new_responses_from: 'nobody',
                     rejected_incoming_count: 3
    )
    request.update!(updated_at: 6.months.ago)
    expect(STDERR).to receive(:puts).
      with('Only a dry run; info_requests will not be updated')

    expect { run('config_files:set_reject_incoming_at_mta') }.
      to output("Info Request\tRejected incoming count\tLast updated\n" \
                "#{request.id}\t3\t#{request.reload.updated_at}\n" \
                "Updated 0 info requests\n").to_stdout
    expect(request.reload).not_to be_reject_incoming_at_mta
  end
end
