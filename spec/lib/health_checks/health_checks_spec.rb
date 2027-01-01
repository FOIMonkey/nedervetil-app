require 'spec_helper'

RSpec.describe HealthChecks do
  include HealthChecks

  describe '#add' do
    it 'adds a check to the collection and returns the check' do
      check = double('MockCheck', ok?: true)
      expect(add(check)).to eq(check)
    end

    it 'does not add checks that do not define the check method' do
      check = double('BadCheck')
      expect(add(check)).to eq(false)
    end

    it 'keeps quiet activity visible without failing an operational service' do
      service = double(ok?: true)
      quiet = double(ok?: false)
      add(service)
      add(quiet, activity: true)
      expect(all).to contain_exactly(service, quiet)
      expect(activity_checks).to eq([quiet])
      expect(operational_checks).to eq([service])
      expect(quiet).not_to receive(:ok?)
      expect(ok?).to be true
    end

    it 'treats time limits as operational unless explicitly marked as activity' do
      add(HealthChecks::Checks::PeriodCheck.new { 2.days.ago })
      expect(ok?).to be false
    end

    it 'does not report healthy if only activity has been registered' do
      add(double(ok?: true), activity: true)
      expect(ok?).to be false
    end
  end

  describe '#all' do
    it 'returns all the checks' do
      check1 = double('MockCheck', ok?: true)
      check2 = double('AnotherCheck', ok?: false)
      add(check1)
      add(check2)
      expect(all).to include(check1, check2)
    end
  end

  describe '#each' do
    it 'iterates over each check' do
      expect(subject).to respond_to(:each)
    end
  end

  describe '#ok?' do
    it 'returns true if all checks are ok' do
      checks = [
        double('MockCheck', ok?: true),
        double('FakeCheck', ok?: true),
        double('TestCheck', ok?: true)
      ]
      allow(HealthChecks).to receive_messages(operational_checks: checks)

      expect(HealthChecks.ok?).to be true
    end

    it 'returns false if all checks fail' do
      checks = [
        double('MockCheck', ok?: false),
        double('FakeCheck', ok?: false),
        double('TestCheck', ok?: false)
      ]
      allow(HealthChecks).to receive_messages(operational_checks: checks)

      expect(HealthChecks.ok?).to be false
    end

    it 'returns false if a single check fails' do
      checks = [
        double('MockCheck', ok?: true),
        double('FakeCheck', ok?: false),
        double('TestCheck', ok?: true)
      ]
      allow(HealthChecks).to receive_messages(operational_checks: checks)

      expect(HealthChecks.ok?).to be false
    end
  end
end
