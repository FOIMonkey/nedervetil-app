require 'spec_helper'

RSpec.describe InfoRequest::Maintenance do
  subject(:maintenance) { described_class.new }

  describe '#stop_new_responses_on_old_requests' do
    it 'logs both restrictions in order for a very old request' do
      allow(InfoRequest).to receive(:requests_old_after_months).and_return(3)
      request = FactoryBot.create(:info_request)
      request.update!(updated_at: 13.months.ago)

      maintenance.stop_new_responses_on_old_requests

      expect(request.reload.allow_new_responses_from).to eq('nobody')
      changes = request.info_request_events.edit_events.map(&:params)
      expect(changes).to eq(
        [
          { old_allow_new_responses_from: 'anybody',
            allow_new_responses_from: 'authority_only',
            editor: 'InfoRequest.stop_new_responses_on_old_requests' },
          { old_allow_new_responses_from: 'authority_only',
            allow_new_responses_from: 'nobody',
            editor: 'InfoRequest.stop_new_responses_on_old_requests' }
        ]
      )
    end
  end

  describe '#reject_incoming_at_mta' do
    let(:request) do
      FactoryBot.create(:info_request, allow_new_responses_from: 'nobody',
                                       rejected_incoming_count: 3).
        tap { |record| record.update!(updated_at: 6.months.ago) }
    end

    it 'yields matching ids before updating and returns the update count' do
      expected_id = request.id
      matched_ids = nil

      count = maintenance.reject_incoming_at_mta(
        age_in_months: 5, rejection_threshold: 3
      ) do |ids|
        matched_ids = ids
        expect(request.reload).not_to be_reject_incoming_at_mta
      end

      expect(matched_ids).to eq([expected_id])
      expect(count).to eq(1)
      expect(request.reload).to be_reject_incoming_at_mta
    end
  end

  describe '#log_overdue_event_type' do
    it 'rejects unsupported event types' do
      expect { maintenance.log_overdue_event_type('edit') }.
        to raise_error(ArgumentError, 'Event type edit not handled')
    end

    it 'notifies with the backdated very overdue event' do
      request = FactoryBot.create(:info_request, use_notifications: true)
      very_overdue_on = request.date_very_overdue_after

      travel_to(very_overdue_on + 2.days) do
        maintenance.log_overdue_event_type('very_overdue')

        event = request.info_request_events.very_overdue_events.sole
        expect(event.created_at).to eq(very_overdue_on.beginning_of_day + 1.day)
        expect(event.params[:event_created_at]).to eq(Time.zone.now.as_json)
        expect(request.user.notifications.last.info_request_event).to eq(event)
      end
    end
  end
end
