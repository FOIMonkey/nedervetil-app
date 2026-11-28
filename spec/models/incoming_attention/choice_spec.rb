require 'spec_helper'

RSpec.describe IncomingAttention::Choice do
  include_context 'with lean attention predictions'

  let(:request) { FactoryBot.create(:info_request) }
  let(:message) { lean_response(request, 'SKIP') }
  let(:prediction) { IncomingAttention::Prediction }
  let(:ability) { Ability.new(request.user) }

  %w[attention routine].each do |value|
    it "ignores a #{value} choice if invalidation wins after lookup" do
      reply = message
      request.update_columns(awaiting_description: false)
      allow(prediction).to receive(:ensure_for).
        and_wrap_original do |lookup, part|
          lookup.call(part).tap { |row| prediction.find(row.id).invalidate! }
        end
      expect(IncomingAttention::Classification).not_to receive(:apply)
      expect(IncomingAttention::Outcome).not_to receive(:queue)

      result = described_class.record!(request, reply.id, value,
                                       ability: ability)
      expect(result).to eq(reply)
      expect(prediction.find_by!(incoming_message_id: reply.id)).
        to have_attributes(status: 'stale', attention_override: nil)
      expect(request.reload.awaiting_description).to be(false)
    end
  end

  it 'continues to accept choices on a pending prediction without advancing its CAS stamp' do
    row = prediction.ensure_for(message)
    row.update!(status: 'pending')
    stamp = row.updated_at
    described_class.record!(request, message.id, 'routine', ability: ability)
    expect(row.reload).to have_attributes(attention_override: 'routine',
                                          updated_at: stamp)
    row.invalidate!
    expect(row.attention_override).to be_nil
  end

  it 'locks the request, reply and prediction in order before the override' do
    row = prediction.ensure_for(message)
    allow(prediction).to receive(:ensure_for).and_return(row)
    locks = []
    subscriber = ->(event) do
      sql = event.payload[:sql]
      locks << sql[/FROM "([^"]+)"/, 1] if sql.include?('FOR UPDATE')
    end
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
      described_class.record!(request, message.id, 'routine', ability: ability)
    end
    expect(locks.first(3)).
      to eq(%w[info_requests incoming_messages incoming_attention_predictions])
  end

  it 'queues the committed attention choice when the page cached an older prediction' do
    prediction.ensure_for(message)
    Current.memoising do
      expect(prediction.for_message(message).attention_override).to be_nil
      expect(IncomingAttention::Outcome).to receive(:queue) do |row, reply|
        expect(reply).to eq(message)
        expect(row.attention_override).to eq('attention')
      end
      described_class.record!(request, message.id, 'attention',
                              ability: ability)
    end
  end
end
