# == Schema Information
#
# Table name: announcements
#
#  id         :integer          not null, primary key
#  visibility :string
#  user_id    :integer          not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  title      :string
#  content    :text
#

require 'spec_helper'

RSpec.describe Announcement do
  describe 'scopes' do
    let!(:admin) { FactoryBot.create(:admin_user) }
    let!(:user) { FactoryBot.create(:user) }

    let!(:site_wide_announcement_1) do
      FactoryBot.create(:announcement, dismissed_by: admin,
                                       created_at: Date.yesterday)
    end
    let!(:site_wide_announcement_2) do
      FactoryBot.create(:announcement, dismissed_by: user)
    end
    let!(:admin_announcement) do
      FactoryBot.create(:announcement, visibility: 'admin')
    end
    let!(:past_admin_announcement) do
      FactoryBot.create(:announcement, visibility: 'admin',
                                       created_at: Date.yesterday)
    end
    let!(:dismissed_admin_announcement) do
      FactoryBot.create(:announcement, visibility: 'admin',
                                       dismissed_by: admin)
    end

    describe '.visible_to' do
      it 'returns announcements visible for the role' do
        expect(Announcement.visible_to('everyone')).
          to match_array([site_wide_announcement_1, site_wide_announcement_2])
        expect(Announcement.visible_to('admin')).
          to match_array([admin_announcement,
                          past_admin_announcement,
                          dismissed_admin_announcement])
      end
    end

    # The inbox is for every signed-in account (#93): its announcements go
    # to anyone, whatever their roles or the flag.
    describe '.for_user' do
      it 'returns undismissed announcements made after the user signed up, whatever their roles' do
        inbox = FactoryBot.create(:announcement,
                                  visibility: Announcement::INBOX)
        expect(Announcement.for_user(user, Announcement::INBOX)).
          to match_array([inbox])
      end
    end

    describe '.for_user_with_roles' do
      it 'returns undismissed announcements made after the user signed up which match visibility with the user roles' do
        expect(Announcement.for_user_with_roles(admin, 'admin')).
          to match_array([admin_announcement])
        expect(Announcement.for_user_with_roles(user, 'admin')).
          to be_empty
      end
    end

    describe '.site_wide_for_user' do
      it 'without arguments, return all site wide announcements' do
        expect(Announcement.site_wide_for_user).
          to match_array([site_wide_announcement_1, site_wide_announcement_2])
      end

      it 'returns site wide announcements made after the most recent dismissed announcement' do
        expect(Announcement.site_wide_for_user(admin)).
          to match_array([site_wide_announcement_2])
        expect(Announcement.site_wide_for_user(user)).
          to be_empty
      end

      it 'without an user, return any announcements made after the given announcement' do
        expect(Announcement.site_wide_for_user(nil, site_wide_announcement_1)).
          to match_array([site_wide_announcement_2])
        expect(Announcement.site_wide_for_user(nil, site_wide_announcement_2)).
          to be_empty
      end
    end
  end

  describe '.site_wide?' do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }

    before { allow(Rails).to receive(:cache).and_return(cache) }

    it 'answers from the cache until an announcement changes' do
      expect(Announcement.site_wide?).to be(false)

      announcement = FactoryBot.create(:announcement)
      expect(Announcement.site_wide?).to be(true)
      queries = 0
      counter = ->(*) { queries += 1 }
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') do
        Announcement.site_wide?
      end
      expect(queries).to eq(0)

      announcement.update!(visibility: Announcement::INBOX)
      expect(Announcement.site_wide?).to be(false)

      announcement.update!(visibility: Announcement::SITE_WIDE)
      expect(Announcement.site_wide?).to be(true)

      announcement.destroy!
      expect(Announcement.site_wide?).to be(false)
    end
  end

  describe 'vaidations' do
    it 'has valid factory' do
      announcement = FactoryBot.build(:announcement)
      expect(announcement).to be_valid
    end

    it 'requires content' do
      announcement = FactoryBot.build(:announcement, content: nil)
      expect(announcement).not_to be_valid
    end

    it 'requires user' do
      announcement = FactoryBot.build(:announcement, user: nil)
      expect(announcement).not_to be_valid
    end

    it 'requires visibility' do
      announcement = FactoryBot.build(:announcement, visibility: nil)
      expect(announcement).not_to be_valid
    end

    it 'requires visibility ' do
      announcement = FactoryBot.build(:announcement, visibility: 'foobar')
      expect(announcement).not_to be_valid
    end
  end
end
