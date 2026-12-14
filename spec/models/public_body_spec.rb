# == Schema Information
#
# Table name: public_bodies
#
#  id                                     :integer          not null, primary key
#  version                                :integer          not null
#  last_edit_editor                       :string           not null
#  last_edit_comment                      :text
#  created_at                             :datetime         not null
#  updated_at                             :datetime         not null
#  home_page                              :text
#  name                                   :text
#  short_name                             :text
#  request_email                          :text
#  url_name                               :text
#  first_letter                           :string
#  publication_scheme                     :text
#  disclosure_log                         :text
#

require 'spec_helper'
require 'models/concerns/categorisable'
require 'models/concerns/notable'
require 'models/concerns/notable_and_taggable'
require 'models/concerns/taggable'

RSpec.describe PublicBody do
  it_behaves_like 'concerns/categorisable', :public_body
  it_behaves_like 'concerns/notable', :public_body
  it_behaves_like 'concerns/notable_and_taggable', :public_body
  it_behaves_like 'concerns/taggable', :public_body

  describe <<-EOF.squish do
    temporary tests for Globalize::ActiveRecord::InstanceMethods#read_attribute
    override
  EOF

    it 'create without translated name' do
      body = FactoryBot.build(:public_body)
      expect(body.update('name' => nil)).to eq(false)
      expect(body).not_to be_valid
    end

    it 'create with translated name' do
      body = FactoryBot.build(:public_body)
      AlaveteliLocalization.with_locale(:es) { body.name = 'hola' }

      expect(body.update('name' => nil)).to eq(false)
      expect(body).not_to be_valid
    end
    it 'update without translated name' do
      body = FactoryBot.create(:public_body)
      body.reload

      expect(body.update('name' => nil)).to eq(false)
      expect(body).not_to be_valid
    end

    it 'update with translated name' do
      body = FactoryBot.create(:public_body)
      AlaveteliLocalization.with_locale(:es) do
        body.name = 'hola'
        body.save!
      end
      body.reload

      expect(body.update('name' => nil)).to eq(false)
      expect(body).not_to be_valid
    end

    it 'blank string create without translated name' do
      body = FactoryBot.build(:public_body)
      expect(body.update('name' => '')).to eq(false)
      expect(body).not_to be_valid
    end

    it 'blank string create with translated name' do
      body = FactoryBot.build(:public_body)
      AlaveteliLocalization.with_locale(:es) { body.name = 'hola' }

      expect(body.update('name' => '')).to eq(false)
      expect(body).not_to be_valid
    end
    it 'blank string update without translated name' do
      body = FactoryBot.create(:public_body)
      body.reload

      expect(body.update('name' => '')).to eq(false)
      expect(body).not_to be_valid
    end

    it 'blank string update with translated name' do
      body = FactoryBot.create(:public_body)
      AlaveteliLocalization.with_locale(:es) do
        body.name = 'hola'
        body.save!
      end
      body.reload

      expect(body.update('name' => '')).to eq(false)
      expect(body).not_to be_valid
    end
  end

  describe '.with_domain' do
    subject { described_class.with_domain(domain) }

    let(:public_body_1) do
      FactoryBot.create(:public_body, name: 'B',
                                      request_email: 'B@example.org')
    end

    let(:public_body_2) do
      FactoryBot.create(:public_body, request_email: 'foo@example.com')
    end

    let(:public_body_3) do
      FactoryBot.create(:public_body, name: 'A',
                                      request_email: 'A@example.org')
    end

    context 'when a public body has the domain' do
      let(:domain) { 'example.org' }

      it { is_expected.to match_array([public_body_3, public_body_1]) }
      it { is_expected.not_to include(public_body_2) }
    end

    context 'when the domain is given with a different case' do
      let(:domain) { 'EXAMPLE.ORG' }

      it { is_expected.to match_array([public_body_3, public_body_1]) }
      it { is_expected.not_to include(public_body_2) }
    end

    context 'when domain is nil' do
      let(:domain) { nil }
      it { is_expected.to be_empty }
    end
  end

  describe '.with_tag' do
    it 'should returns all authorities' do
      pbs = PublicBody.with_tag('all')
      expect(pbs).to match_array([
                                   public_bodies(:geraldine_public_body),
                                   public_bodies(:humpadink_public_body),
                                   public_bodies(:forlorn_public_body),
                                   public_bodies(:silly_walks_public_body),
                                   public_bodies(:sensible_walks_public_body),
                                   public_bodies(:other_public_body)
                                 ])
    end

    it 'should returns authorities without categories' do
      pbs = PublicBody.with_tag('other')
      expect(pbs).to match_array([
                                   public_bodies(:sensible_walks_public_body),
                                   public_bodies(:other_public_body)
                                 ])
    end
  end

  describe '.with_query' do
    it 'should return authorities starting with a multibyte first letter' do
      authority = FactoryBot.create(:public_body, name: 'Åčçèñtéd Authority')
      department = FactoryBot.create(:public_body, name: 'Åčçèñtéd Department')

      pbs = PublicBody.with_query('', 'Å')
      expect(pbs).to match_array([authority, department])

      pbs = PublicBody.with_query('Authority', 'Å')
      expect(pbs).to match_array([authority])

      pbs = PublicBody.with_query('Department', 'Å')
      expect(pbs).to match_array([department])
    end

    it 'should ignore tag if greater than one character' do
      pbs = PublicBody.with_query('Department', 'Åč')
      expect(pbs).to match_array([
                                   public_bodies(:humpadink_public_body),
                                   public_bodies(:forlorn_public_body)
                                 ])
    end

    [true, false].each do |fallback|
      context "when falling back to the default locale is #{fallback}" do
        before do
          allow(AlaveteliConfiguration).
            to receive(:public_body_list_fallback_to_default_locale).
            and_return(fallback)
        end

        it 'adds no name condition for a blank query' do
          authority = FactoryBot.create(:public_body,
                                        name: 'Åčçèñtéd Authority')

          expect(PublicBody.with_query(nil, 'all').to_sql).
            not_to include('LIKE')
          expect(PublicBody.with_query('', 'all')).to include(authority)
          expect(PublicBody.with_query('', 'Å')).to eq([authority])
        end
      end
    end
  end

  describe '#save' do
    subject { public_body.save }

    context 'when a request email is added' do
      let!(:public_body) do
        FactoryBot.create(:blank_email_public_body, tag_string: 'missing_email')
      end

      before { public_body.request_email = 'added@example.com' }

      it 'removes the missing email tag' do
        subject
        expect(public_body).not_to be_tagged('missing_email')
      end
    end

    context 'when a request email is removed' do
      let!(:public_body) { FactoryBot.create(:public_body) }

      before { public_body.request_email = '' }

      it 'adds the missing email tag' do
        subject
        expect(public_body).to be_tagged('missing_email')
      end
    end

    context 'when a defunct body is is tagged missing_email' do
      let!(:public_body) { FactoryBot.create(:public_body) }

      before { public_body.add_tag_if_not_already_present('defunct') }
      before { public_body.update(request_email: '') }

      it 'removes the missing email tag' do
        subject
        expect(public_body).not_to be_tagged('missing_email')
      end
    end
  end

  describe '#name' do
    it 'is invalid when nil' do
      subject = described_class.new(name: nil)
      subject.valid?
      expect(subject.errors[:name]).to eq(["Name can't be blank"])
    end

    it 'is invalid when blank' do
      subject = described_class.new(name: '')
      subject.valid?
      expect(subject.errors[:name]).to eq(["Name can't be blank"])
    end

    it 'is invalid when not unique' do
      existing = FactoryBot.create(:public_body)
      subject = described_class.new(name: existing.name)
      subject.valid?
      expect(subject.errors[:name]).to eq(["Name is already taken"])
    end
  end

  describe '#short_name' do
    it 'is invalid when not unique' do
      existing = FactoryBot.create(:public_body, short_name: 'xyz')
      subject = described_class.new(short_name: existing.short_name)
      subject.valid?
      expect(subject.errors[:short_name]).to eq(["Short name is already taken"])
    end

    it 'is valid when blank' do
      subject = described_class.new(short_name: '')
      subject.valid?
      expect(subject.errors[:short_name]).to be_empty
    end
  end

  describe '#request_email' do
    it 'is invalid when nil' do
      subject = described_class.new(request_email: nil)
      subject.valid?
      expect(subject.errors[:request_email]).
        to eq(["Request email can't be nil"])
    end

    context "when the email is set" do
      subject(:public_body) do
        FactoryBot.build(:public_body,
                         request_email: "request@example.com")
      end

      it "should return the set email address" do
        expect(public_body.request_email).to eq("request@example.com")
      end

      it "should return a different email address when overridden in configuration" do
        allow(AlaveteliConfiguration).
          to receive(:override_all_public_body_request_emails).
            and_return("tester@example.com")
        expect(public_body.request_email).to eq("tester@example.com")
      end
    end

    context "when no email is set" do
      subject(:public_body) do
        FactoryBot.build(:public_body, request_email: "")
      end

      it "should return a blank email address" do
        expect(public_body.request_email).to be_blank
      end

      it "should still return a blank email address when overridden in configuration" do
        allow(AlaveteliConfiguration).
          to receive(:override_all_public_body_request_emails).
            and_return("tester@example.com")
        expect(public_body.request_email).to be_blank
      end
    end

    it 'is invalid with an unrequestable email' do
      subject = PublicBody.new(request_email: 'invalid@')
      subject.valid?
      expect(subject.errors[:request_email]).
        to eq(["Request email doesn't look like a valid email address"])
    end

    it 'is valid with a requestable email' do
      subject = PublicBody.new(request_email: 'valid@example.com')
      subject.valid?
      expect(subject.errors[:request_email]).to be_empty
    end
  end

  describe '#version' do
    it 'ignores manually set attributes' do
      subject = FactoryBot.build(:public_body, version: 21)
      subject.save!
      expect(subject.version).to eq(1)
    end
  end

  describe '#url_name' do
    it 'is invalid when nil' do
      subject = PublicBody.new(url_name: nil)
      subject.valid?
      expect(subject.errors[:url_name]).to eq(["URL name can't be blank"])
    end

    it 'is invalid when blank' do
      subject = PublicBody.new(url_name: '')
      subject.valid?
      expect(subject.errors[:url_name]).to eq(["URL name can't be blank"])
    end

    it 'is invalid when not unique' do
      existing = FactoryBot.create(:public_body, url_name: 'xyz')
      subject = described_class.new(url_name: existing.url_name)
      subject.valid?
      expect(subject.errors[:url_name]).to eq(["URL name is already taken"])
    end

    it 'replaces spaces and makes lower case' do
      subject = PublicBody.new(name: 'Some Authority')
      expect(subject.url_name).to eq('some_authority')
    end

    it 'does not allow a numeric name' do
      subject = PublicBody.new(name: '1234')
      expect(subject.url_name).to eq('body')
    end

    it 'numbers names in a non-Latin script, which all give the default' do
      FactoryBot.create(:public_body, name: 'Δήμος Πατρέων', short_name: '')
      second = FactoryBot.create(:public_body, name: 'Δήμος Λαρισαίων',
                                               short_name: '')
      third = FactoryBot.build(:public_body, name: 'Δήμος Βόλου',
                                             short_name: '')
      expect(second.url_name).to eq('body_2')
      expect(third.url_name).to eq('body_3')
      expect(third).to be_valid
    end

    it 'numbers a slug another body already has' do
      FactoryBot.create(:public_body, name: 'St. Helens Council',
                                      short_name: '')
      other = FactoryBot.build(:public_body, name: 'St Helens Council',
                                             short_name: '')
      expect(other.url_name).to eq('st_helens_council_2')
      expect(other).to be_valid
    end

    it 'keeps its own slug when the name changes but the slug does not' do
      body = FactoryBot.create(:public_body, name: 'Grit Council',
                                             short_name: '')
      body.update!(name: 'Grit council')
      expect(body.reload.url_name).to eq('grit_council')
    end

    it "numbers a slug another body has in another language, since " \
       'lookups search every language' do
      english = FactoryBot.create(:public_body, name: 'Grit Council',
                                                short_name: '')
      other = FactoryBot.create(:public_body, name: 'Other Council',
                                              short_name: '')
      AlaveteliLocalization.with_locale(:es) do
        other.update!(name: 'Grit Council')
        expect(other.url_name).to eq('grit_council_2')
      end

      expect(described_class.find_by_url_name_with_historic('grit_council')).
        to eq(english)
      expect(described_class.find_by_url_name_with_historic('grit_council_2')).
        to eq(other)
    end

    it "does not count the body's own slug in another language" do
      body = FactoryBot.create(:public_body, name: 'Grit Council',
                                             short_name: '')
      AlaveteliLocalization.with_locale(:es) do
        body.update!(name: 'Grit Council')
        expect(body.url_name).to eq('grit_council')
      end
    end

    context 'short_name has not been set' do
      it 'updates the url_name when name is changed' do
        subject = PublicBody.new
        subject.name = 'Some Authority'
        expect(subject.url_name).to eq('some_authority')
      end

      it 'does not update the url_name if the new body name is invalid' do
        subject = PublicBody.new
        subject.name = '1234'
        expect(subject.url_name).to eq('body')
      end
    end

    context 'short_name has been set' do
      it 'does not update the url_name when name is changed' do
        subject = PublicBody.new(short_name: 'Test Name')
        subject.name = 'Some Authority'
        expect(subject.url_name).to eq('test_name')
      end

      it 'updates the url_name when short_name is changed' do
        subject = PublicBody.new(short_name: 'Test Name')
        subject.short_name = 'Short Name'
        expect(subject.url_name).to eq('short_name')
      end
    end

    context 'short_name is only whitespace' do
      let(:body) { FactoryBot.create(:public_body, name: 'Some Authority') }

      it 'takes the url_name from the name' do
        body.update!(short_name: " \u200B ")
        expect(body.reload.url_name).to eq('some_authority')
      end

      it 'does the same in a translation' do
        body.update!(translations_attributes: {
                       '1' => { locale: 'es',
                                name: 'Una Autoridad',
                                short_name: '   ' }
                     })
        es = body.translations.find_by(locale: 'es')
        expect(es.url_name).to eq('una_autoridad')
      end
    end
  end

  describe '#first_letter' do
    it 'is empty on initialization' do
      subject = FactoryBot.build(:public_body)
      expect(subject.first_letter).to be_nil
    end

    it 'gets set on save' do
      subject = FactoryBot.build(:public_body, name: 'Body')
      subject.save!
      expect(subject.first_letter).to eq('B')
    end

    it 'gets updated on save' do
      subject = FactoryBot.create(:public_body, name: 'Body')
      subject.name = 'Authority'
      expect(subject.first_letter).to eq('B')
      subject.save!
      expect(subject.first_letter).to eq('A')
    end

    it 'sets the first letter to a multibyte character' do
      subject = FactoryBot.build(:public_body, name: 'åccents')
      subject.save!
      expect(subject.first_letter).to eq('Å')
    end

    it 'should save the first letter of a translation' do
      subject = FactoryBot.build(:public_body, name: 'Body')
      AlaveteliLocalization.with_locale(:es) do
        subject.name = 'Prueba body'
        subject.save!
        expect(subject.first_letter).to eq('P')
      end
    end

    it 'saves the first letter of a translation, even when it is the same as the
          first letter in the default locale' do
      subject = FactoryBot.build(:public_body, name: 'Body')
      AlaveteliLocalization.with_locale(:es) do
        subject.name = 'Body ES'
        subject.save!
        expect(subject.first_letter).to eq('B')
      end
    end
  end

  describe '#last_edit_editor' do
    it 'is invalid when nil' do
      subject = PublicBody.new(last_edit_editor: nil)
      subject.valid?
      expect(subject.errors[:last_edit_editor]).
        to eq(["Last edit editor can't be blank"])
    end

    it 'is invalid when blank' do
      subject = PublicBody.new(last_edit_editor: '')
      subject.valid?
      expect(subject.errors[:last_edit_editor]).
        to eq(["Last edit editor can't be blank"])
    end

    it 'is invalid when over 255 characters' do
      subject = PublicBody.new(last_edit_editor: 'x' * 256)
      subject.valid?
      expect(subject.errors[:last_edit_editor]).
        to eq(["Last edit editor can't be longer than 255 characters"])
    end

    it 'is valid up to 255 characters' do
      subject = PublicBody.new(last_edit_editor: 'x' * 255)
      subject.valid?
      expect(subject.errors[:last_edit_editor]).to be_empty
    end
  end

  describe '#last_edit_comment' do
    it 'is valid when nil' do
      subject = PublicBody.new(last_edit_comment: nil)
      subject.valid?
      expect(subject.errors[:last_edit_comment]).to be_empty
    end

    it 'strips blank attributes' do
      subject = FactoryBot.create(:public_body, last_edit_comment: '')
      expect(subject.last_edit_comment).to be_nil
    end
  end

  describe 'home page validation' do
    ['javascript:alert(1)', 'javascript:alert(1)//http://example.org',
     'data:text/html,x', 'not a web address'].each do |home_page|
      it "refuses #{home_page.inspect}" do
        public_body = FactoryBot.build(:public_body, home_page: home_page)
        expect(public_body).not_to be_valid
        expect(public_body.errors[:home_page]).
          to eq(['Home page must be a web address, such as ' \
                 'https://www.example.org'])
      end
    end

    ['https://www.example.org', 'http://example.org', 'example.org', ''].
      each do |home_page|
      it "accepts #{home_page.inspect}" do
        public_body = FactoryBot.build(:public_body, home_page: home_page)
        expect(public_body).to be_valid
      end
    end

    it 'still saves other changes to a body whose stored home page is bad' do
      public_body = FactoryBot.create(:public_body)
      public_body.update_column(:home_page, 'javascript:alert(1)')
      public_body = PublicBody.find(public_body.id)
      public_body.last_edit_editor = 'someadmin'
      public_body.last_edit_comment = 'Synthetic unrelated change'
      expect(public_body.save).to be(true)
    end

    it 'refuses it in a CSV import, and imports nothing' do
      csv = <<-CSV.strip_heredoc
      #id,request_email,name,tag_string,home_page
      ,q@localhost,Quango,,javascript:alert(1)//http://example.org
      CSV
      errors, = PublicBody.import_csv(csv, '', 'add', false, 'someadmin')
      expect(errors.join).to include('Home page must be a web address')
      expect(PublicBody.find_by_name('Quango')).to be_nil
    end
  end

  describe 'publication scheme and disclosure log' do
    valid_urls = %w[https://www.example.org/foi example.org]

    %i[publication_scheme disclosure_log].each do |attribute|
      it "refuses a #{attribute} that isn't a web address" do
        public_body = FactoryBot.build(:public_body,
                                       attribute => 'javascript:alert(1)')
        expect(public_body).not_to be_valid
      end

      it "accepts a #{attribute} that is one, or a bare host" do
        valid_urls.each do |value|
          public_body = FactoryBot.build(:public_body, attribute => value)
          expect(public_body).to be_valid, value
        end
      end

      it "refuses a #{attribute} set in another locale's translation" do
        public_body = FactoryBot.create(:public_body)
        public_body.translations.
          build(locale: 'es', name: 'Synthetic').
          public_send(:"#{attribute}=", 'javascript:alert(1)')
        expect(public_body).not_to be_valid
      end

      it "doesn't link a #{attribute} stored before it was checked" do
        public_body = FactoryBot.create(:public_body)
        public_body.translations.update_all(attribute => 'javascript:alert(1)')
        public_body = PublicBody.find(public_body.id)
        expect(public_body.public_send(:"#{attribute}_link")).to be_nil
        public_body.last_edit_comment = 'Synthetic unrelated change'
        expect(public_body.save).to be(true)
      end
    end
  end

  describe '#home_page' do
    it 'is valid when nil' do
      subject = PublicBody.new(home_page: nil)
      subject.valid?
      expect(subject.errors[:home_page]).to be_empty
    end

    it 'strips blank attributes' do
      subject = FactoryBot.create(:public_body, home_page: '')
      expect(subject.home_page).to be_nil
    end
  end

  describe '#notes' do
    subject(:notes) { public_body.notes }

    let(:public_body) do
      FactoryBot.build(:public_body, tag_string: 'important')
    end

    let!(:concrete_note) do
      FactoryBot.create(:note, :for_public_body, notable: public_body)
    end

    let!(:tagged_note) do
      FactoryBot.create(:note, :tagged, notable_tag: 'important')
    end

    it 'returns an array' do
      is_expected.to be_an Array
      expect(notes.count).to eq 2
    end

    it 'combined notable notes with legacy note' do
      expect(notes[0]).to eq concrete_note
      expect(notes[1]).to eq tagged_note
    end
  end

  describe '#notes_as_string' do
    subject(:notes) { public_body.notes_as_string }

    let(:public_body) do
      FactoryBot.build(:public_body, tag_string: 'important')
    end

    let!(:concrete_note) do
      FactoryBot.create(:note, :for_public_body,
                        rich_body: 'bar', notable: public_body)
    end

    let!(:tagged_note) do
      FactoryBot.create(:note, :tagged,
                        rich_body: 'baz', notable_tag: 'important')
    end

    it 'concaterates note bodies' do
      is_expected.to eq('bar baz')
    end
  end

  describe '#has_notes?' do
    subject { public_body.has_notes? }
    let(:public_body) { PublicBody.new }

    it 'returns false if notes is nil' do
      allow(public_body).to receive(:notes).and_return(nil)
      is_expected.to eq(false)
    end

    it 'returns false if notes is empty' do
      allow(public_body).to receive(:notes).and_return([])
      is_expected.to eq(false)
    end

    it 'returns true if notes are present' do
      allow(public_body).to receive(:notes).and_return([double(:note)])
      is_expected.to eq(true)
    end
  end

  describe '#publication_scheme' do
    it 'is valid when nil' do
      subject = PublicBody.new(publication_scheme: nil)
      subject.valid?
      expect(subject.errors[:publication_scheme]).to be_empty
    end

    it 'strips blank attributes' do
      subject = FactoryBot.create(:public_body, publication_scheme: '')
      expect(subject.publication_scheme).to be_nil
    end
  end

  describe '#disclosure_log' do
    it 'is valid when nil' do
      subject = PublicBody.new(disclosure_log: nil)
      subject.valid?
      expect(subject.errors[:disclosure_log]).to be_empty
    end

    it 'strips blank attributes' do
      subject = FactoryBot.create(:public_body, disclosure_log: '')
      expect(subject.disclosure_log).to be_nil
    end
  end

  describe '#translations_attributes=' do
    context 'translation_attrs is a Hash' do
      it 'does not persist translations' do
        body = FactoryBot.create(:public_body)
        body.translations_attributes = { es: { locale: 'es',
                                               name: 'El Body' } }

        expect(PublicBody.find(body.id).translations.size).to eq(1)
      end

      it 'creates a new translation' do
        body = FactoryBot.create(:public_body)
        body.translations_attributes = { es: { locale: 'es',
                                               name: 'El Body' } }
        body.save!
        body.reload
        expect(body.name(:es)).to eq('El Body')
      end

      it 'updates an existing translation' do
        body = FactoryBot.create(:public_body)
        body.translations_attributes = { 'es' => { locale: 'es',
                                                   name: 'El Body' } }
        body.save!

        body.translations_attributes = {
          'es' => { id: body.translation_for(:es).id,
                    locale: 'es',
                    name: 'Renamed' }
        }
        body.save!
        expect(body.name(:es)).to eq('Renamed')
      end

      it 'updates an existing translation and creates a new translation' do
        body = FactoryBot.create(:public_body)
        body.translations.create(locale: 'es',
                                 name: 'El Body')

        expect(body.translations.size).to eq(2)

        body.translations_attributes = {
          'es' => { id: body.translation_for(:es).id,
                    locale: 'es',
                    name: 'Renamed' },
          'fr' => { locale: 'fr',
                    name: 'Le Body' }
        }

        expect(body.translations.size).to eq(3)
        AlaveteliLocalization.with_locale(:es) do
          expect(body.name).to eq('Renamed')
        end
        AlaveteliLocalization.with_locale(:fr) do
          expect(body.name).to eq('Le Body')
        end
      end

      it 'skips empty translations' do
        body = FactoryBot.create(:public_body)
        body.translations.create(locale: 'es',
                                 name: 'El Body')

        expect(body.translations.size).to eq(2)

        body.translations_attributes = {
          'es' => { id: body.translation_for(:es).id,
                    locale: 'es',
                    name: 'Renamed' },
          'fr' => { locale: 'fr' }
        }

        expect(body.translations.size).to eq(2)
      end
    end
  end

  describe '#expire_requests' do
    subject { body.expire_requests }

    let(:body) { FactoryBot.create(:public_body) }

    it 'expires the requests' do
      expect { subject }.
        to have_enqueued_job(InfoRequest::ExpireJob).with(body, :info_requests)
    end
  end

  describe '#short_or_long_name' do
    it 'returns the short_name if it has been set' do
      public_body = PublicBody.new(name: 'Test Name', short_name: "Test")
      expect(public_body.short_or_long_name).to eq('Test')
    end

    it 'returns the name if short_name has not been set' do
      public_body = PublicBody.new(name: 'Test Name')
      expect(public_body.short_or_long_name).to eq('Test Name')
    end

    it 'returns the name if short_name is only whitespace' do
      public_body = PublicBody.new(name: 'Test Name', short_name: "\t\u200B")
      expect(public_body.short_or_long_name).to eq('Test Name')
    end

    it 'returns an empty string if neither has been set' do
      expect(PublicBody.new.short_or_long_name).to eq('')
    end
  end

  describe '#set_first_letter' do
    it 'sets first_letter to the first letter of the name if the name is set' do
      public_body = PublicBody.new(name: 'Test Name')
      public_body.set_first_letter
      expect(public_body.first_letter).to eq('T')
    end

    it 'does not set first_letter if the name has not been set' do
      public_body = PublicBody.new
      public_body.set_first_letter
      expect(public_body.first_letter).to be_nil
    end

    it 'handles mutlibyte characters correctly' do
      public_body = PublicBody.new(name: 'Åccented')
      public_body.set_first_letter
      expect(public_body.first_letter).to eq('Å')
    end

    it 'upcases the first character' do
      public_body = PublicBody.new(name: 'åccented')
      public_body.set_first_letter
      expect(public_body.first_letter).to eq('Å')
    end
  end

  describe '#not_subject_to_law?' do
    it 'returns true if tagged with "foi_no"' do
      public_body = FactoryBot.build(:public_body,
                                     tag_string: 'foi_no')
      expect(public_body.not_subject_to_law?).to eq true
    end

    it 'returns false if not tagged with "foi_no"' do
      public_body = FactoryBot.build(:public_body)
      expect(public_body.not_subject_to_law?).to eq false
    end

    it 'returns true if authority_must_respond has been set to false in config' do
      allow(AlaveteliConfiguration).to receive(:authority_must_respond).
        and_return(false)
      public_body = FactoryBot.build(:public_body)
      expect(public_body.not_subject_to_law?).to eq true
    end
  end

  describe ".internal_admin_body" do
    before(:each) do
      InfoRequest.destroy_all
      PublicBody.destroy_all
    end

    it "creates the internal_admin_body if it didn't exist" do
      iab = PublicBody.internal_admin_body
      expect(iab).to be_persisted
    end

    it 'creates the internal_admin_body with the default_locale' do
      iab = PublicBody.internal_admin_body
      expect(iab.translations.first.locale).to eq(:en)
    end

    it 'handles underscore locales correctly' do
      AlaveteliLocalization.set_locales('es en_GB', 'en_GB')
      iab = PublicBody.internal_admin_body
      expect(iab.translations.first.locale).to eq(:en_GB)
    end

    it "repairs the internal_admin_body if the default locale has changed" do
      iab = PublicBody.internal_admin_body

      with_default_locale(:es) do
        AlaveteliLocalization.with_locale(:es) do
          found_iab = PublicBody.internal_admin_body
          expect(found_iab).to eq(iab)
          expect(found_iab.translations.pluck(:locale)).to include('es')
        end
      end
    end

    it "finds the internal_admin_body if current locale is not the default" do
      iab = PublicBody.internal_admin_body

      AlaveteliLocalization.with_locale(:es) do
        found_iab = PublicBody.internal_admin_body
        expect(found_iab).to eq(iab)
      end
    end
  end

  describe '.visible' do
    before do
      InfoRequest.destroy_all
      PublicBody.destroy_all
    end

    it 'creates the internal admin body if it is missing, and leaves it out' do
      body = FactoryBot.create(:public_body)

      expect(PublicBody.visible.to_a).to eq([body])
      expect(PublicBody.find_by_url_name('internal_admin_authority')).
        to be_persisted
    end
  end

  describe '.localized_csv_field_name' do
    it 'returns the field name if passed the default_locale' do
      expect(PublicBody.localized_csv_field_name(:en, "first_letter")).
        to eq("first_letter")
    end

    context 'the default_locale contains an underscore' do
      it 'returns the field name if passed the default_locale' do
        AlaveteliLocalization.set_locales('en_GB es', 'en_GB')
        expect(PublicBody.localized_csv_field_name(:en_GB, "first_letter")).
          to eq("first_letter")
      end
    end

    it 'returns appends the locale name if passed a non default locale' do
      expect(PublicBody.localized_csv_field_name(:es, "first_letter")).
        to eq("first_letter.es")
    end
  end

  describe '.without_request_email' do
    subject { PublicBody.without_request_email }

    let!(:public_body) { FactoryBot.create(:public_body) }
    let!(:blank_body) { FactoryBot.create(:blank_email_public_body) }
    let!(:defunct_body) do
      FactoryBot.create(:public_body, :defunct, request_email: '')
    end

    it 'does not include bodies with a request email' do
      is_expected.to_not include(public_body)
    end

    it 'includes bodies with an empty request email' do
      is_expected.to include(blank_body)
    end

    it 'does not include defunct bodies' do
      is_expected.to_not include(defunct_body)
    end

    it 'includes bodies with a translation that has an empty request email' do
      AlaveteliLocalization.with_locale(:es) do
        public_body.request_email = ''
        public_body.save!
      end
      is_expected.to include(blank_body)
    end
  end

  describe '.with_request_email' do
    subject { PublicBody.with_request_email }

    let!(:public_body) { FactoryBot.create(:public_body) }
    let!(:blank_body) { FactoryBot.create(:blank_email_public_body) }

    it 'include bodies with a request email' do
      is_expected.to include(public_body)
    end

    it 'does not include bodies with an empty request email' do
      is_expected.to_not include(blank_body)
    end
  end
end

RSpec.describe PublicBody, " using tags" do
  before do
    @public_body = PublicBody.new(name: 'Aardvark Monitoring Service',
                                  short_name: 'AMS',
                                  request_email: 'foo@flourish.org',
                                  last_edit_editor: 'test',
                                  last_edit_comment: '')
  end

  it 'should correctly convert a tag string into tags' do
    @public_body.tag_string = 'stilton emmental'
    expect(@public_body.tag_string).to eq('stilton emmental')

    expect(@public_body.has_tag?('stilton')).to be true
    expect(@public_body.has_tag?('emmental')).to be true
    expect(@public_body.has_tag?('jarlsberg')).to be false
  end

  it 'should strip spaces from tag strings' do
    @public_body.tag_string = ' chesire  lancashire'
    expect(@public_body.tag_string).to eq('chesire lancashire')
  end

  it 'should work with other white space, such as tabs and new lines' do
    @public_body.tag_string = "chesire\n\tlancashire"
    expect(@public_body.tag_string).to eq('chesire lancashire')
  end

  it 'changing tags should remove presence of the old ones' do
    @public_body.tag_string = 'stilton'
    expect(@public_body.tag_string).to eq('stilton')

    expect(@public_body.has_tag?('stilton')).to be true
    expect(@public_body.has_tag?('jarlsberg')).to be false

    @public_body.tag_string = 'jarlsberg'
    expect(@public_body.tag_string).to eq('jarlsberg')

    expect(@public_body.has_tag?('stilton')).to be false
    expect(@public_body.has_tag?('jarlsberg')).to be true
  end

  it 'should be able to append tags' do
    expect(@public_body.tag_string).to eq('')
    @public_body.add_tag_if_not_already_present('cheddar')

    expect(@public_body.tag_string).to eq('cheddar')
    expect(@public_body.has_tag?('cheddar')).to be true
  end

  it 'should ignore repeat tags' do
    @public_body.tag_string = 'stilton stilton'
    expect(@public_body.tag_string).to eq('stilton')
  end
end

RSpec.describe PublicBody, " using machine tags" do
  before do
    @public_body = PublicBody.new(name: 'Aardvark Monitoring Service',
                                  short_name: 'AMS',
                                  request_email: 'foo@flourish.org',
                                  last_edit_editor: 'test',
                                  last_edit_comment: '')
  end

  it 'should parse machine tags' do
    @public_body.tag_string = 'wondrous cheese:green'
    expect(@public_body.tag_string).to eq('wondrous cheese:green')

    expect(@public_body.has_tag?('cheese:green')).to be false
    expect(@public_body.has_tag?('cheese')).to be true
    expect(@public_body.get_tag_values('cheese')).to eq(['green'])

    expect(@public_body.get_tag_values('wondrous')).to eq([])
    -> {
      expect(@public_body.get_tag_values('notthere')).to raise_error(PublicBody::TagNotFound)
    }
  end

  it 'should cope with colons in value' do
    @public_body.tag_string = 'url:http://www.flourish.org'
    expect(@public_body.tag_string).to eq('url:http://www.flourish.org')

    expect(@public_body.has_tag?('url')).to be true
    expect(@public_body.get_tag_values('url')).to eq(['http://www.flourish.org'])
  end

  it 'should allow multiple tags of the same sort' do
    @public_body.tag_string = 'url:http://www.theyworkforyou.com/ url:http://www.fixmystreet.com/'
    expect(@public_body.has_tag?('url')).to be true
    expect(@public_body.get_tag_values('url')).
      to eq(['http://www.theyworkforyou.com/', 'http://www.fixmystreet.com/'])
  end
end

RSpec.describe PublicBody, "when finding_by_tags" do
  before do
    @geraldine = public_bodies(:geraldine_public_body)
    @geraldine.tag_string = 'rabbit'
    @humpadink = public_bodies(:humpadink_public_body)
    @humpadink.tag_string = 'coney:5678 coney:1234'
  end

  it 'should be able to find bodies by string' do
    found = PublicBody.find_by_tag('rabbit')
    expect(found).to eq([@geraldine])
  end

  it 'should be able to find when there are multiple tags in one body, without returning duplicates' do
    found = PublicBody.find_by_tag('coney')
    expect(found).to eq([@humpadink])
  end
end

RSpec.describe PublicBody, " when saving" do
  before do
    @public_body = PublicBody.new
  end

  def assign_default_attributes(public_body)
    public_body.name = "Testing Public Body"
    public_body.short_name = "TPB"
    public_body.request_email = "request@localhost"
    public_body.last_edit_editor = "*test*"
    public_body.last_edit_comment = "This is a test"
  end

  it "should not be valid without setting some parameters" do
    expect(@public_body).not_to be_valid
  end

  it "should not be valid with misformatted request email" do
    assign_default_attributes(@public_body)
    @public_body.request_email = "requestBOOlocalhost"
    expect(@public_body).not_to be_valid
    expect(@public_body.errors[:request_email].size).to eq(1)
  end

  it "should save" do
    assign_default_attributes(@public_body)
    @public_body.save!
  end

  it 'should create a url_name for a translation' do
    existing = FactoryBot.create(:public_body, first_letter: 'T',
                                               short_name: 'Test body')
    AlaveteliLocalization.with_locale(:es) do
      existing.update short_name: 'Prueba', name: 'Prueba body'
      expect(existing.url_name).to eq('prueba')
    end
  end

  it "should save the name when renaming an existing public body" do
    public_body = public_bodies(:geraldine_public_body)
    public_body.name = "Mark's Public Body"
    public_body.save!

    expect(public_body.name).to eq("Mark's Public Body")
  end

  it 'should update the right translation when in a locale with an underscore' do
    AlaveteliLocalization.set_locales('he_IL', 'he_IL')
    public_body = public_bodies(:humpadink_public_body)
    translation_count = public_body.translations.size
    public_body.name = 'Renamed'
    public_body.save!
    expect(public_body.translations.size).to eq(translation_count)
  end

  it 'should not create a new version when nothing has changed' do
    expect(@public_body.versions.size).to eq(0)
    assign_default_attributes(@public_body)
    @public_body.save!
    expect(@public_body.versions.size).to eq(1)
    @public_body.save!
    expect(@public_body.versions.size).to eq(1)
  end

  it 'should create a new version if something has changed' do
    expect(@public_body.versions.size).to eq(0)
    assign_default_attributes(@public_body)
    @public_body.save!
    expect(@public_body.versions.size).to eq(1)
    @public_body.name = 'Test'
    @public_body.save!
    expect(@public_body.versions.size).to eq(2)
    expect(@public_body.versions.last.name).to eq('Test')
  end

  it 'expires its requests when url_name has changed' do
    body = FactoryBot.create(:public_body)
    expect(InfoRequest::ExpireJob).
      to receive(:perform_later).with(body, :info_requests)
    body.update!(url_name: 'baz-bar-foo')
  end
end

RSpec.describe PublicBody, "when searching" do
  it "should find by existing url name" do
    body = PublicBody.find_by_url_name_with_historic('dfh')
    expect(body.id).to eq(3)
  end

  it "should find by historic url name" do
    body = PublicBody.find_by_url_name_with_historic('hdink')
    expect(body.id).to eq(3)
    expect(body.class.to_s).to eq('PublicBody')
  end

  it "should cope with not finding any" do
    body = PublicBody.find_by_url_name_with_historic('idontexist')
    expect(body).to be_nil
  end

  it "should cope with duplicate historic names" do
    body = PublicBody.find_by_url_name_with_historic('dfh')

    # create history with short name "mouse" twice in it
    body.short_name = 'Mouse'
    expect(body.url_name).to eq('mouse')
    body.save!
    body.request_email = 'dummy@localhost'
    body.save!
    # but a different name now
    body.short_name = 'Stilton'
    expect(body.url_name).to eq('stilton')
    body.save!

    # try and find by it
    body = PublicBody.find_by_url_name_with_historic('mouse')
    expect(body.id).to eq(3)
    expect(body.class.to_s).to eq('PublicBody')
  end

  it "should cope with same url_name across multiple locales" do
    AlaveteliLocalization.with_locale(:es) do
      # use the unique spanish name to retrieve and edit
      body = PublicBody.find_by_url_name_with_historic('etgq')
      body.short_name = 'tgq' # Same as english version
      body.save!

      # now try to retrieve it
      body = PublicBody.find_by_url_name_with_historic('tgq')
      expect(body.id).to eq(public_bodies(:geraldine_public_body).id)
      expect(body.name).to eq("El A Geraldine Quango")
    end
  end

  it 'should not raise an error on a name with a single quote in it' do
    expect {
      PublicBody.find_by_url_name_with_historic("belfast city council'")
    }.not_to raise_error
  end
end

RSpec.describe PublicBody, "when destroying" do
  let(:public_body) { FactoryBot.create(:public_body) }

  it 'should destroy the public_body' do
    public_body.destroy
    expect(PublicBody.where(id: public_body.id)).to be_empty
  end

  it 'should destroy the associated censor_rules' do
    FactoryBot.create(:censor_rule, censorable: public_body)
    public_body.destroy
    expect(CensorRule.public_body.where(censorable_id: public_body.id)).
      to be_empty
  end

  it 'destroys associated translations' do
    AlaveteliLocalization.with_locale(:es) do
      public_body.name = 'El Translation'
      public_body.save!
    end
    expect(PublicBody::Translation.where(public_body_id: public_body.id)).
      to_not be_empty
    public_body.destroy
    expect(PublicBody::Translation.where(public_body_id: public_body.id)).
      to be_empty
  end

  it 'should raise an error if there are associated info_requests' do
    FactoryBot.create(:info_request, public_body: public_body)
    public_body.reload
    expect { public_body.destroy }.to raise_error(ActiveRecord::InvalidForeignKey)
  end
end

RSpec.describe PublicBody, " when loading CSV files" do
  before(:each) do
    # InternalBody is created the first time it's accessed, which happens
    # sometimes during imports, depending on the tag used. By accessing it here
    # before every test, it doesn't disturb our checks later on
    PublicBody.internal_admin_body
  end

  it "should import even if no email is provided" do
    errors, notes = PublicBody.import_csv("1,aBody", '', 'replace',
                                          true, # true means dry run
                                          'someadmin')
    expect(errors).to eq([])
    expect(notes.size).to eq(2)
    expect(notes[0]).to eq("line 1: creating new authority 'aBody' " \
                           "(locale: en):\n\t{\"name\":\"aBody\"}")
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[1]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength
  end

  it "should do a dry run successfully" do
    original_count = PublicBody.count

    csv_contents =
      normalize_string_to_utf8(load_file_fixture("fake-authority-type.csv"))
    errors, notes = PublicBody.import_csv(csv_contents, '', 'replace',
                                          true, # true means dry run
                                          'someadmin')
    expect(errors).to eq([])
    expect(notes.size).to eq(6)
    expect(notes[0..4]).to eq(
      [
        "line 1: creating new authority 'North West Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"North West Fake Authority\"," \
        "\"request_email\":\"north_west_foi@localhost\"\}",
        "line 2: creating new authority 'Scottish Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"Scottish Fake Authority\"," \
        "\"request_email\":\"scottish_foi@localhost\"\}",
        "line 3: creating new authority 'Fake Authority of Northern Ireland' " \
        "(locale: en):\n\t\{\"name\":\"Fake Authority of Northern Ireland\"," \
        "\"request_email\":\"ni_foi@localhost\"\}",
        "line 4: creating new authority 'Gobierno de Aragón' " \
        "(locale: en):\n\t\{\"name\":\"Gobierno de Aragón\"," \
        "\"request_email\":\"spain_foi@localhost\"}",
        "line 5: creating new authority 'Nordic æøå' " \
        "(locale: en):\n\t{\"name\":\"Nordic æøå\"," \
        "\"request_email\":\"no_foi@localhost\"}"
      ]
    )
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[5]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength

    expect(PublicBody.count).to eq(original_count)
  end

  it "should do full run successfully" do
    original_count = PublicBody.count

    csv_contents =
      normalize_string_to_utf8(load_file_fixture("fake-authority-type.csv"))
    errors, notes = PublicBody.import_csv(csv_contents, '', 'replace',
                                          false, # false means real run
                                          'someadmin')
    expect(errors).to eq([])
    expect(notes.size).to eq(6)
    expect(notes[0..4]).to eq(
      [
        "line 1: creating new authority 'North West Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"North West Fake Authority\"," \
        "\"request_email\":\"north_west_foi@localhost\"\}",
        "line 2: creating new authority 'Scottish Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"Scottish Fake Authority\"," \
        "\"request_email\":\"scottish_foi@localhost\"\}",
        "line 3: creating new authority 'Fake Authority of Northern Ireland' " \
        "(locale: en):\n\t\{\"name\":\"Fake Authority of Northern Ireland\"," \
        "\"request_email\":\"ni_foi@localhost\"\}",
        "line 4: creating new authority 'Gobierno de Aragón' " \
        "(locale: en):\n\t\{\"name\":\"Gobierno de Aragón\"," \
        "\"request_email\":\"spain_foi@localhost\"}",
        "line 5: creating new authority 'Nordic æøå' " \
        "(locale: en):\n\t{\"name\":\"Nordic æøå\"," \
        "\"request_email\":\"no_foi@localhost\"}"
      ]
    )
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[5]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength

    expect(PublicBody.count).to eq(original_count + 5)
  end

  it "should do imports without a tag successfully" do
    original_count = PublicBody.count

    csv_contents =
      normalize_string_to_utf8(load_file_fixture("fake-authority-type.csv"))
    errors, notes = PublicBody.import_csv(csv_contents, '', 'replace',
                                          false, # false means real run
                                          'someadmin')
    expect(errors).to eq([])
    expect(notes.size).to eq(6)
    expect(notes[0..4]).to eq(
      [
        "line 1: creating new authority 'North West Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"North West Fake Authority\"," \
        "\"request_email\":\"north_west_foi@localhost\"\}",
        "line 2: creating new authority 'Scottish Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"Scottish Fake Authority\"," \
        "\"request_email\":\"scottish_foi@localhost\"\}",
        "line 3: creating new authority 'Fake Authority of Northern Ireland' " \
        "(locale: en):\n\t\{\"name\":\"Fake Authority of Northern Ireland\"," \
        "\"request_email\":\"ni_foi@localhost\"\}",
        "line 4: creating new authority 'Gobierno de Aragón' " \
        "(locale: en):\n\t\{\"name\":\"Gobierno de Aragón\"," \
        "\"request_email\":\"spain_foi@localhost\"}",
        "line 5: creating new authority 'Nordic æøå' " \
        "(locale: en):\n\t{\"name\":\"Nordic æøå\"," \
        "\"request_email\":\"no_foi@localhost\"}"
      ]
    )
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[5]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength
    expect(PublicBody.count).to eq(original_count + 5)
  end

  it "should handle a field list and fields out of order" do
    original_count = PublicBody.count

    csv_contents = load_file_fixture("fake-authority-type-with-field-names.csv")
    errors, notes = PublicBody.import_csv(csv_contents, '', 'replace',
                                          true, # true means dry run
                                          'someadmin')
    expect(errors).to eq([])
    expect(notes.size).to eq(4)
    expect(notes[0..2]).to eq(
      [
        "line 2: creating new authority 'North West Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"North West Fake Authority\"," \
        "\"request_email\":\"north_west_foi@localhost\"," \
        "\"home_page\":\"http://northwest.org\"\}",
        "line 3: creating new authority 'Scottish Fake Authority' " \
        "(locale: en):\n\t\{\"name\":\"Scottish Fake Authority\"," \
        "\"request_email\":\"scottish_foi@localhost\"," \
        "\"home_page\":\"http://scottish.org\",\"tag_string\":\"scottish\"\}",
        "line 4: creating new authority 'Fake Authority of Northern Ireland' " \
        "(locale: en):\n\t\{\"name\":\"Fake Authority of Northern Ireland\"," \
        "\"request_email\":\"ni_foi@localhost\"," \
        "\"tag_string\":\"fake aTag\"\}"
      ]
    )
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[3]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength

    expect(PublicBody.count).to eq(original_count)
  end

  it "should import tags successfully when the import tag is not set" do
    csv_contents = load_file_fixture("fake-authority-type-with-field-names.csv")
    PublicBody.import_csv(csv_contents, '', 'replace',
                          false, # false means real run
                          'someadmin')

    expect(PublicBody.find_by_name('North West Fake Authority').
             tag_string.split.sort).to eq([])
    expect(PublicBody.find_by_name('Scottish Fake Authority').
             tag_string.split.sort).to eq(['scottish'])
    expect(PublicBody.find_by_name('Fake Authority of Northern Ireland').
             tag_string.split.sort).to eq(%w[aTag fake])

    # Import again to check the 'add' tag functionality works
    new_tags_file = load_file_fixture('fake-authority-add-tags.csv')
    PublicBody.import_csv(new_tags_file, '', 'add',
                          false, # false means real run
                          'someadmin')

    # Check tags were added successfully
    expect(PublicBody.find_by_name('North West Fake Authority').
             tag_string.split.sort).to eq(['aTag'])
    expect(PublicBody.find_by_name('Scottish Fake Authority').
             tag_string.split.sort).to eq(%w[aTag scottish])
    expect(PublicBody.find_by_name('Fake Authority of Northern Ireland').
             tag_string.split.sort).to eq(%w[aTag fake])
  end

  it "should import tags successfully when the import tag is set" do
    csv_contents = load_file_fixture("fake-authority-type-with-field-names.csv")
    PublicBody.import_csv(csv_contents, 'fake', 'add',
                          false, # false means real run
                          'someadmin')

    # Check new bodies were imported successfully
    expect(PublicBody.find_by_name('North West Fake Authority').
             tag_string.split.sort).to eq(['fake'])
    expect(PublicBody.find_by_name('Scottish Fake Authority').
             tag_string.split.sort).to eq(%w[fake scottish])
    expect(PublicBody.find_by_name('Fake Authority of Northern Ireland').
             tag_string.split.sort).to eq(%w[aTag fake])

    # Import again to check the 'replace' tag functionality works
    new_tags_file = load_file_fixture('fake-authority-add-tags.csv')
    PublicBody.import_csv(new_tags_file, 'fake', 'replace',
                          false, # false means real run
                          'someadmin')

    # Check tags were added successfully
    expect(PublicBody.find_by_name('North West Fake Authority').
             tag_string.split.sort).to eq(%w[aTag fake])
    expect(PublicBody.find_by_name('Scottish Fake Authority').
             tag_string.split.sort).to eq(%w[aTag fake])
    expect(PublicBody.find_by_name('Fake Authority of Northern Ireland').
             tag_string.split.sort).to eq(%w[aTag fake])
  end

  context 'when the import tag is set' do
    context 'with a new body' do
      it 'appends the import tag when no tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, 'imported', 'add', false, 'someadmin')

        expected = %w(imported)
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end

      it 'appends the import tag when a tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,first_tag second_tag,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, 'imported', 'add', false, 'someadmin')

        expected = %w(first_tag imported second_tag)
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end

      it 'replaces with the import tag when no tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, 'imported', 'replace', false, 'someadmin')

        expected = %w(imported)
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end

      it 'replaces with the import tag and tag_string when a tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,first_tag second_tag,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, 'imported', 'replace', false, 'someadmin')

        expected = %w(first_tag imported second_tag)
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end
    end

    context 'an existing body without tags' do
      before do
        @body = FactoryBot.create(:public_body, name: 'Existing Body')
      end

      it 'will not import if there is an existing body without the tag' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }",,#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        errors, _notes = PublicBody.import_csv(csv, 'imported', 'add', false,
                                               'someadmin')

        expect(errors).
          to include("error: line 2: Name Name is already taken for " \
                     "authority 'Existing Body'")
      end
    end

    context 'an existing body with tags' do
      before do
        @body = FactoryBot.create(:public_body,
                                  tag_string: 'imported first_tag second_tag')
      end

      it 'created with tags, different tags in csv, add import tag' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }","first_tag new_tag",#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, 'imported', 'add', false, 'someadmin')
        expected = %w(first_tag imported new_tag second_tag)
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end

      it 'created with tags, different tags in csv, replace import tag' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }","first_tag new_tag",#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, 'imported', 'replace', false, 'someadmin')

        expected = %w(first_tag imported new_tag)
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end
    end
  end

  context 'when the import tag is not set' do
    context 'with a new body' do
      it 'it is empty if no tag_string is set' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'add', false, 'someadmin')

        expected = []
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end

      it 'uses the specified tag_string' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,first_tag,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'add', false, 'someadmin')

        expected = %w(first_tag)
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end

      it 'replaces with empty if no tag_string is set' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'replace', false, 'someadmin')

        expected = []
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end

      it 'replaces with the specified tag_string' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        ,q@localhost,Quango,first_tag,http://example.org
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'replace', false, 'someadmin')

        expected = %w(first_tag)
        expect(PublicBody.find_by_name('Quango').tag_string.split.sort).
          to eq(expected)
      end
    end

    context 'with an existing body without tags' do
      before do
        @body = FactoryBot.create(:public_body)
      end

      it 'appends when no tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }",,#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'add', false, 'someadmin')

        expected = []
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end

      it 'appends when a tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }",new_tag,#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'add', false, 'someadmin')

        expected = %w(new_tag)
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end

      it 'replaces when no tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }",,#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'replace', false, 'someadmin')

        expected = []
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end

      it 'replaces when a tag_string is specified' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }",new_tag,#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'replace', false, 'someadmin')

        expected = %w(new_tag)
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end
    end

    describe 'with an existing body with tags' do
      before do
        @body = FactoryBot.create(:public_body,
                                  tag_string: 'first_tag second_tag')
      end

      it 'created with tags, different tags in csv, add tags' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }","first_tag new_tag",#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'add', false, 'someadmin')

        expected = %w(first_tag new_tag second_tag)
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end

      it 'created with tags, different tags in csv, replace' do
        csv = <<-CSV.strip_heredoc
        #id,request_email,name,tag_string,home_page
        #{ @body.id },#{ @body.request_email },"#{ @body.name }","first_tag new_tag",#{ @body.home_page }
        CSV

        # csv, tag, tag_behaviour, dry_run, editor
        PublicBody.import_csv(csv, '', 'replace', false, 'someadmin')

        expected = %w(first_tag new_tag)
        expect(PublicBody.find(@body.id).tag_string.split.sort).to eq(expected)
      end
    end
  end

  it "should create bodies with names in multiple locales" do
    original_count = PublicBody.count

    csv_contents = load_file_fixture("fake-authority-type-with-field-names.csv")
    errors, notes = PublicBody.import_csv(csv_contents, '', 'replace', false,
                                          'someadmin', [:en, :es])
    expect(errors).to eq([])
    expect(notes.size).to eq(7)
    expect(notes[0..5]).to eq(
      [
        "line 2: creating new authority 'North West Fake Authority' " \
        "(locale: en):\n\t{\"name\":\"North West Fake Authority\"," \
        "\"request_email\":\"north_west_foi@localhost\"," \
        "\"home_page\":\"http://northwest.org\"}",
        "line 2: creating new authority 'North West Fake Authority' " \
        "(locale: es):\n\t{\"name\":\"Autoridad del Nordeste\"}",
        "line 3: creating new authority 'Scottish Fake Authority' " \
        "(locale: en):\n\t{\"name\":\"Scottish Fake Authority\"," \
        "\"request_email\":\"scottish_foi@localhost\"," \
        "\"home_page\":\"http://scottish.org\",\"tag_string\":\"scottish\"}",
        "line 3: creating new authority 'Scottish Fake Authority' " \
        "(locale: es):\n\t{\"name\":\"Autoridad Escocesa\"}",
        "line 4: creating new authority 'Fake Authority of Northern Ireland' " \
        "(locale: en):\n\t{\"name\":\"Fake Authority of Northern Ireland\"," \
        "\"request_email\":\"ni_foi@localhost\",\"tag_string\":\"fake aTag\"}",
        "line 4: creating new authority 'Fake Authority of Northern Ireland' " \
        "(locale: es):\n\t{\"name\":\"Autoridad Irlandesa\"}"
      ]
    )
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[6]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength

    expect(PublicBody.count).to eq(original_count + 3)

    # TODO: Not sure why trying to do a I18n.with_locale fails here. Seems
    # related to the way categories are loaded every time from the PublicBody
    # class. For now we just test some translation was done.
    body = PublicBody.find_by_name('North West Fake Authority')
    expect(body.translated_locales.map(&:to_s).sort).to eq(%w[en es])
  end

  it "should not fail if a locale is not found in the input file" do
    original_count = PublicBody.count

    csv_contents = load_file_fixture("fake-authority-type-with-field-names.csv")
    # Depending on the runtime environment (Ruby version? OS?) the list of
    # available locales is made of strings or symbols, so we use 'en' here as a
    # string to test both scenarios.
    # See https://github.com/mysociety/alaveteli/issues/193
    errors, notes = PublicBody.import_csv(csv_contents, '', 'replace',
                                          true, # true means dry run
                                          'someadmin', ['en', :xx])
    expect(errors).to eq([])
    expect(notes.size).to eq(4)
    expect(notes[0..2]).to eq(
      [
        "line 2: creating new authority 'North West Fake Authority' " \
        "(locale: en):\n\t{\"name\":\"North West Fake Authority\"," \
        "\"request_email\":\"north_west_foi@localhost\"," \
        "\"home_page\":\"http://northwest.org\"}",
        "line 3: creating new authority 'Scottish Fake Authority' " \
        "(locale: en):\n\t{\"name\":\"Scottish Fake Authority\"," \
        "\"request_email\":\"scottish_foi@localhost\"," \
        "\"home_page\":\"http://scottish.org\",\"tag_string\":\"scottish\"}",
        "line 4: creating new authority 'Fake Authority of Northern Ireland' " \
        "(locale: en):\n\t{\"name\":\"Fake Authority of Northern Ireland\"," \
        "\"request_email\":\"ni_foi@localhost\",\"tag_string\":\"fake aTag\"}"
      ]
    )
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[3]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength

    expect(PublicBody.count).to eq(original_count)
  end

  context 'when importing data from a CSV' do
    before do
      InfoRequest.destroy_all
      PublicBody.destroy_all
      PublicBody.internal_admin_body
    end

    let(:filename) do
      file_fixture_name('fake-authority-type-with-field-names.csv')
    end

    it "is able to load CSV from a file as well as a string" do
      # Essentially the same code is used for import_csv_from_file
      # as import_csv, so this is just a basic check that
      # import_csv_from_file can load from a file at all. (It would
      # be easy to introduce a regression that broke this, because
      # of the confusing change in behaviour of CSV.parse between
      # Ruby 1.8 and 1.9.)
      original_count = PublicBody.count
      PublicBody.
        import_csv_from_file(filename, '', 'replace', false, 'someadmin')
      expect(PublicBody.count).to eq(original_count + 3)
    end

    it 'recognises an underscore locale as the default' do
      AlaveteliLocalization.set_locales('es en_GB', 'en_GB')
      PublicBody.
        import_csv_from_file(filename, '', 'replace', false, 'someadmin')

      expect(
        PublicBody.joins(:translations).
          where("public_body_translations.name != 'Internal admin authority'").
            first.
              translations.
                first.
                  locale
      ).to eq(:en_GB)
    end
  end

  it "should handle active record validation errors" do
    csv = <<-CSV
#name,request_email,short_name
Foobar,a@example.com,foobar
Foobar Test,b@example.com,foobar
CSV

    csv_contents = normalize_string_to_utf8(csv)
    errors, _notes = PublicBody.import_csv(csv_contents, '', 'replace',
                                           true, # true means dry run
                                           'someadmin')

    expect(errors).to include("error: line 3: Short name Short name is " \
                              "already taken for authority 'Foobar Test'")
  end

  it 'has a default list of fields to import' do
    expected_fields = [
      ['name', '(i18n)<strong>Existing records cannot be renamed</strong>'],
      ['short_name', '(i18n)'],
      ['request_email', '(i18n)'],
      ['publication_scheme', '(i18n)'],
      ['disclosure_log', '(i18n)'],
      ['home_page', ''],
      ['tag_string', '(tags separated by spaces)']
    ]

    expect(PublicBody.csv_import_fields).to eq(expected_fields)
  end

  it 'allows you to override the default list of fields to import' do
    old_csv_import_fields = PublicBody.csv_import_fields.clone
    expected_fields = [
      ['name', '(i18n)<strong>Existing records cannot be renamed</strong>'],
      ['short_name', '(i18n)']
    ]

    PublicBody.csv_import_fields = expected_fields

    expect(PublicBody.csv_import_fields).to eq(expected_fields)

    # Reset our change so that we don't affect other specs
    PublicBody.csv_import_fields = old_csv_import_fields
  end

  it 'allows you to append to the default list of fields to import' do
    old_csv_import_fields = PublicBody.csv_import_fields.clone
    expected_fields = [
      ['name', '(i18n)<strong>Existing records cannot be renamed</strong>'],
      ['short_name', '(i18n)'],
      ['request_email', '(i18n)'],
      ['publication_scheme', '(i18n)'],
      ['disclosure_log', '(i18n)'],
      ['home_page', ''],
      ['tag_string', '(tags separated by spaces)'],
      ['a_new_field', '']
    ]

    PublicBody.csv_import_fields << ['a_new_field', '']

    expect(PublicBody.csv_import_fields).to eq(expected_fields)

    # Reset our change so that we don't affect other specs
    PublicBody.csv_import_fields = old_csv_import_fields
  end

  it "should import translations for fields whose values are the same as the default locale's" do
    original_count = PublicBody.count

    csv_contents = load_file_fixture("multiple-locales-same-name.csv")

    errors, notes = PublicBody.import_csv(csv_contents, '', 'replace',
                                          true, # true means dry run
                                          'someadmin', %w[en es])
    expect(errors).to eq([])
    expect(notes.size).to eq(3)
    expect(notes[0..1]).to eq(
      [
        "line 2: creating new authority 'Test' " \
        "(locale: en):\n\t{\"name\":\"Test\"," \
        "\"request_email\":\"test@test.es\"," \
        "\"home_page\":\"http://www.test.es/\",\"tag_string\":\"37\"}",
        "line 2: creating new authority 'Test' " \
        "(locale: es):\n\t{\"name\":\"Test\"}"
      ]
    )
    # rubocop:disable Layout/LineLength -- a regex
    expect(notes[2]).to match(/Notes: Some  bodies are in database, but not in CSV file:\n(    .+\n)*You may want to delete them manually.\n/)
    # rubocop:enable Layout/LineLength

    expect(PublicBody.count).to eq(original_count)
  end
end

RSpec.describe PublicBody do
  let(:public_body) { FactoryBot.build(:public_body) }
  let(:legislation) { double(:legislation) }
  let(:legislations) { [legislation] }

  describe '#legislations' do
    subject { public_body.legislations }

    it 'pass self to Legislation.for_public_body' do
      expect(Legislation).to receive(:for_public_body).with(public_body).
        and_return(legislations)
      is_expected.to eq legislations
    end
  end

  describe '#legislation' do
    subject { public_body.legislation }

    it 'returns first legislations' do
      allow(public_body).to receive(:legislations).and_return(legislations)
      is_expected.to eq legislation
    end
  end
end

RSpec.describe PublicBody do
  around do |example|
    previous = PublicBody.excluded_calculated_home_page_domains
    PublicBody.excluded_calculated_home_page_domains = %w[example.net]
    example.run
    PublicBody.excluded_calculated_home_page_domains = previous
  end

  describe 'calculated home page' do
    it "returns the home page verbatim if it's present" do
      public_body = PublicBody.new(home_page: 'http://www.example.com')
      expect(public_body.calculated_home_page).to eq('http://www.example.com')
    end

    it 'ensures home page URLs start with https://' do
      public_body = PublicBody.new(home_page: 'example.com')
      expect(public_body.calculated_home_page).to eq('https://example.com')
    end

    it 'does not add http when https is present' do
      public_body = PublicBody.new(home_page: 'https://example.com')
      expect(public_body.calculated_home_page).to eq('https://example.com')
    end

    it 'returns the home page based on the request email domain if it has one' do
      public_body = PublicBody.new

      allow(public_body).
        to receive(:request_email_domain).and_return('public-authority.com')

      expect(public_body.calculated_home_page).
        to eq('https://www.public-authority.com')
    end

    it "returns nil if there's no home page and the email domain can't be worked out" do
      public_body = PublicBody.new
      allow(public_body).to receive(:request_email_domain).and_return(nil)
      expect(public_body.calculated_home_page).to be_nil
    end

    it 'ensures home page URLs start with https://' do
      public_body = PublicBody.new(home_page: 'example.com')
      expect(public_body.calculated_home_page).to eq('https://example.com')
    end

    it 'does not add http when https is present' do
      public_body = PublicBody.new(home_page: 'https://example.com')
      expect(public_body.calculated_home_page).to eq('https://example.com')
    end

    it "gives no link, and no guess, for a stored home page that isn't " \
       'a web address' do
      public_body = FactoryBot.create(:public_body,
                                      request_email: 'foi@example.org')
      public_body.update_column(:home_page,
                                'javascript:alert(1)//http://example.org')
      expect(PublicBody.find(public_body.id).calculated_home_page).to be_nil
    end

    it 'does not calculate the homepage for excluded domains' do
      public_body = PublicBody.new(request_email: 'x@example.net')
      expect(public_body.calculated_home_page).to be_nil
    end

    it 'ignores case sensitivity for excluded domains' do
      public_body = PublicBody.new(request_email: 'x@EXAMPLE.net')
      expect(public_body.calculated_home_page).to be_nil
    end
  end

  describe '#site_administration?' do
    it 'is true when the body has the site_administration tag' do
      p = FactoryBot.build(:public_body, tag_string: 'site_administration')
      expect(p.site_administration?).to be true
    end

    it 'is false when the body does not have the site_administration tag' do
      p = FactoryBot.build(:public_body)
      expect(p.site_administration?).to be false
    end
  end

  describe '#has_request_email?' do
    before do
      @body = PublicBody.new(request_email: 'test@example.com')
    end

    it 'should return false if request_email is nil' do
      @body.request_email = nil
      expect(@body.has_request_email?).to eq(false)
    end

    it 'should return false if the request email is "blank"' do
      @body.request_email = 'blank'
      expect(@body.has_request_email?).to eq(false)
    end

    it 'should return false if the request email is an empty string' do
      @body.request_email = ''
      expect(@body.has_request_email?).to eq(false)
    end

    it 'should return true if the request email is an email address' do
      expect(@body.has_request_email?).to eq(true)
    end
  end

  describe '#special_not_requestable_reason' do
    before do
      @body = PublicBody.new
    end

    it 'should return true if the body is defunct' do
      allow(@body).to receive(:defunct?).and_return(true)
      expect(@body.special_not_requestable_reason?).to eq(true)
    end

    it 'should return true if FOI does not apply' do
      allow(@body).to receive(:not_apply?).and_return(true)
      expect(@body.special_not_requestable_reason?).to eq(true)
    end

    it 'should return false if the body is not defunct and FOI applies' do
      expect(@body.special_not_requestable_reason?).to eq(false)
    end
  end
end

RSpec.describe PublicBody, " when override all public body request emails set" do
  it "should return the overridden request email" do
    expect(AlaveteliConfiguration).
      to receive(:override_all_public_body_request_emails).twice.
      and_return("catch_all_test_email@foo.com")
    @geraldine = public_bodies(:geraldine_public_body)
    expect(@geraldine.request_email).to eq("catch_all_test_email@foo.com")
  end
end

RSpec.describe PublicBody, "when indexing for postgres search" do
  it 'updates the search index after updating the public body' do
    pb = FactoryBot.create(:public_body, name: 'Council of things')
    expect(PublicBody.newsearch('Council of things')).to eq([pb])
    pb.update(name: 'Ministry of Stuff')
    pb.save
    expect(PublicBody.newsearch('Council of things')).to eq([])
    expect(PublicBody.newsearch('Ministry of Stuff')).to eq([pb])
  end

  it 'PublicBody has one SearchDocument per translation' do
    name_en = "Some public authority ABCD"
    name_fr = "Une administration ABCD"
    body = FactoryBot.create(:public_body, name: name_en)
    body.translations.create(locale: 'fr',
                             name: name_fr)
    expect(body.translations.size).to eq(2)
    expect(body.name(:fr)).to eq(name_fr)

    body.reindex

    expect(body.search_documents.count).to eq(2)
    expect(PublicBody.newsearch("ABCD", language: 'french')).to eq([body])
    expect(PublicBody.newsearch("ABCD")).to eq([body])
    expect(PublicBody.newsearch(
             "authority",
             language: 'french'
           )).to match_array([])
    expect(PublicBody.newsearch(
             "administration",
             language: 'english'
           )).to match_array([])
  end

  context 'handles known problematic searches from various sites' do
    # from https://github.com/mysociety/alaveteli/issues/1179
    it 'finds UK public bodies' do
      with_default_locale(:en) do
        nhs = FactoryBot.create(:public_body, name: "NHS England")
        FactoryBot.create(:public_body, name: "NHS Improving Quality")
        FactoryBot.create(:public_body, name: "NHSX")
        FactoryBot.create(
          :public_body,
          name: "Northern England NHS fictitious center"
        )
        expect(PublicBody.newsearch("NHS England").first).to eq(nhs)
      end
    end

    it 'finds French public bodies' do
      with_default_locale(:fr_FR) do
        AlaveteliLocalization.with_locale(:fr_FR) do
          body = FactoryBot.create(
            :public_body,
            name: "Ministère de l'Intérieur"
          )
          expect(PublicBody.newsearch(
                   "ministere intérieur",
            language: 'french'
                 )).to match_array([body])
          expect(
            PublicBody.newsearch("ministere interieur")
          ).to match_array([body])
          expect(
            PublicBody.newsearch("ministere de l'intérieur")
          ).to match_array([body])
        end
      end
    end

    it 'finds the Australian attorney general' do
      # from https://github.com/mysociety/alaveteli/issues/1179#issuecomment-304157132
      with_default_locale(:en) do
        ag = FactoryBot.create(:public_body,
                               name: "WA Department of the Attorney General")
        expect(PublicBody.newsearch("WA Attorney General")).to match_array([ag])
        expect(PublicBody.newsearch("Attorney General")).to match_array([ag])
      end
    end

    it 'finds the Swedish name of a public body in either locale' do
      with_default_locale(:sv) do
        st = FactoryBot.create(:public_body, name: "Skånetrafiken")
        st.translations.create(locale: "sv",
                               name: "Skånetrafiken")
        st.reindex
        AlaveteliLocalization.with_locale(:sv) do
          expect(PublicBody.newsearch(
                   "Skånetrafiken",
               language: 'swedish'
                 )).to match_array([st])
        end
        AlaveteliLocalization.with_locale(:en) do
          expect(PublicBody.newsearch(
                   "Skånetrafiken",
               language: 'english'
                 )).to match_array([st])
        end
      end
    end
  end
end

RSpec.describe PublicBody do
  describe '.foi_applies' do
    subject { PublicBody.foi_applies }

    let!(:public_body) { FactoryBot.create(:public_body) }
    let!(:not_apply_body) { FactoryBot.create(:public_body, :not_apply) }

    it 'include active bodies' do
      is_expected.to include(public_body)
    end

    it 'does not include bodies where FOI/EIR is not applicable' do
      is_expected.to_not include(not_apply_body)
    end
  end

  describe '.not_defunct' do
    subject { PublicBody.not_defunct }

    let!(:public_body) { FactoryBot.create(:public_body) }
    let!(:defunct_body) { FactoryBot.create(:public_body, :defunct) }

    it 'include active bodies' do
      is_expected.to include(public_body)
    end

    it 'does not include defunct bodies' do
      is_expected.to_not include(defunct_body)
    end
  end

  describe '#is_requestable?' do
    before do
      @body = PublicBody.new(request_email: 'test@example.com')
    end

    it 'should return false if the body is defunct' do
      allow(@body).to receive(:defunct?).and_return true
      expect(@body.is_requestable?).to eq(false)
    end

    it 'should return false if FOI does not apply' do
      allow(@body).to receive(:not_apply?).and_return true
      expect(@body.is_requestable?).to eq(false)
    end

    it 'should return false there is no request_email' do
      allow(@body).to receive(:has_request_email?).and_return false
      expect(@body.is_requestable?).to eq(false)
    end

    it 'returns true if not subject to FOI law' do
      allow(@body).to receive(:not_subject_to_law?).and_return true
      expect(@body.is_requestable?).to eq(true)
    end

    it 'should return true if the request email is an email address' do
      expect(@body.is_requestable?).to eq(true)
    end
  end

  describe '.is_requestable' do
    subject { PublicBody.is_requestable }

    let!(:public_body) { FactoryBot.create(:public_body) }
    let!(:blank_body) { FactoryBot.create(:blank_email_public_body) }
    let!(:defunct_body) { FactoryBot.create(:public_body, :defunct) }
    let!(:not_apply_body) { FactoryBot.create(:public_body, :not_apply) }

    it 'includes return requestable body' do
      is_expected.to include(public_body)
    end

    it 'does not include bodies without request email' do
      is_expected.to_not include(blank_body)
    end

    it 'does not include defunct bodies' do
      is_expected.to_not include(defunct_body)
    end

    it 'does not include bodies where FOI/EIR is not applicable' do
      is_expected.to_not include(not_apply_body)
    end
  end

  describe '#is_followupable?' do
    before do
      @body = PublicBody.new(request_email: 'test@example.com')
    end

    it 'should return false there is no request_email' do
      allow(@body).to receive(:has_request_email?).and_return false
      expect(@body.is_followupable?).to eq(false)
    end

    it 'should return true if the request email is an email address' do
      expect(@body.is_followupable?).to eq(true)
    end
  end

  describe '#not_requestable_reason' do
    before do
      @body = PublicBody.new(request_email: 'test@example.com')
    end

    it 'should return "defunct" if the body is defunct' do
      allow(@body).to receive(:defunct?).and_return true
      expect(@body.not_requestable_reason).to eq('defunct')
    end

    it 'should return "not_apply" if FOI does not apply' do
      allow(@body).to receive(:not_apply?).and_return true
      expect(@body.not_requestable_reason).to eq('not_apply')
    end

    it 'should return "bad_contact" there is no request_email' do
      allow(@body).to receive(:has_request_email?).and_return false
      expect(@body.not_requestable_reason).to eq('bad_contact')
    end

    it 'should raise an error if the body is not defunct, FOI applies and has an email address' do
      expected_error =
        "not_requestable_reason called with type that has no reason"
      expect { @body.not_requestable_reason }.to raise_error(expected_error)
    end
  end
end

RSpec.describe PublicBody::Translation do
  it 'requires a locale' do
    translation = PublicBody::Translation.new
    translation.valid?
    expect(translation.errors[:locale]).to eq(["can't be blank"])
  end

  it 'is valid if all required attributes are assigned' do
    translation = PublicBody::Translation.new(
      locale: AlaveteliLocalization.default_locale,
      globalized_model: PublicBody.first
    )
    expect(translation).to be_valid
  end
end

RSpec.describe PublicBody::Version do
  let(:public_body) { FactoryBot.create(:public_body) }

  describe 'saving a public body' do
    def snapshot(version)
      version.attributes.slice('public_body_id', 'version', 'name',
                               'short_name', 'url_name', 'request_email',
                               'last_edit_editor', 'last_edit_comment')
    end

    it 'records version 1 with the new body' do
      expect(public_body.version).to eq(1)
      expect(public_body.versions.map { snapshot(_1) }).to eq(
        [{ 'public_body_id' => public_body.id,
           'version' => 1,
           'name' => public_body.name,
           'short_name' => public_body.short_name,
           'url_name' => public_body.url_name,
           'request_email' => 'request@example.com',
           'last_edit_editor' => 'admin user',
           'last_edit_comment' => 'Making an edit' }]
      )
    end

    it 'records nothing for a save that changes nothing' do
      public_body
      expect { public_body.save! }.
        not_to(change { [public_body.versions.count, public_body.version] })
    end

    it 'records nothing when reloaded and saved unchanged' do
      body = PublicBody.find(public_body.id)
      expect { body.save! }.not_to change(described_class, :count)
      expect(body.reload.version).to eq(1)
    end

    it 'numbers the next version one past the highest recorded' do
      public_body.update!(name: 'Second name')
      public_body.update!(name: 'Third name')
      expect(public_body.version).to eq(3)
      expect(public_body.versions.order(:version).pluck(:version, :name)).
        to eq([[1, public_body.versions.first.name],
               [2, 'Second name'], [3, 'Third name']])
    end

    it 'numbers from the recorded versions, not the body' do
      public_body.update!(name: 'Second name')
      public_body.versions.find_by(version: 2).delete
      public_body.update!(name: 'Third name')
      expect(public_body.version).to eq(2)
      expect(public_body.versions.order(:version).pluck(:version)).
        to eq([1, 2])
    end

    it 'has no previous version for a row without a number' do
      row = described_class.create!(public_body: public_body, version: nil)
      expect(row.previous).to be_nil
    end

    it 'finds the latest version and the one before it' do
      public_body.update!(name: 'Second name')
      latest = public_body.versions.latest
      expect([latest.version, latest.name]).to eq([2, 'Second name'])
      expect(latest.previous.version).to eq(1)
      expect(latest.previous.previous).to be_nil
      expect(latest.public_body).to eq(public_body)
    end

    it 'records a version when only a non-versioned column changes' do
      public_body
      expect { public_body.update!(first_letter: 'Z') }.
        to change { public_body.versions.count }.by(1)
    end

    it 'records a version when only the edit comment changes' do
      public_body
      expect { public_body.update!(last_edit_comment: 'Another edit') }.
        to change { public_body.versions.count }.by(1)
      expect(public_body.versions.latest.last_edit_comment).
        to eq('Another edit')
    end

    it 'records the values of the locale the body is saved in' do
      english = public_body.name
      AlaveteliLocalization.with_locale(:es) do
        public_body.name = 'Nombre'
        public_body.save!
      end
      expect(public_body.versions.order(:version).pluck(:version, :name)).
        to eq([[1, english], [2, 'Nombre']])
    end

    it 'counts the change made in another locale like any other change' do
      public_body
      expect do
        AlaveteliLocalization.with_locale(:es) do
          public_body.name = 'Nombre'
          public_body.save!
        end
      end.to change { public_body.versions.count }.by(1)
    end

    it 'removes its versions when the body is destroyed' do
      public_body.update!(name: 'Second name')
      id = public_body.id
      public_body.destroy!
      expect(described_class.where(public_body_id: id)).to be_empty
    end
  end

  describe '#compare' do
    describe 'when no block is given' do
      describe 'when there is no other version' do
        it 'returns an empty list' do
          current = public_body.versions.latest
          expect(current.compare(current.previous)).to eq([])
        end
      end

      describe 'when there are no significant changes' do
        it 'returns an empty list' do
          public_body.last_edit_comment = 'Just tinkering'
          public_body.save!
          current = public_body.versions.latest
          expect(current.compare(current.previous)).to eq([])
        end
      end

      describe 'when there are significant changes' do
        it 'returns a list of changes as hashes with keys :name, :from and
           :to' do
          public_body.request_email = 'new@example.com'
          public_body.save!
          current = public_body.versions.latest
          expected = { name: "Request email",
                       from: "request@example.com",
                       to: "new@example.com" }
          expect(current.compare(current.previous)).to eq([expected])
        end
      end
    end

    describe 'when no block is given' do
      describe 'when there is no other version' do
        it 'does not yield' do
          current = public_body.versions.latest
          expect { |b| current.compare(current.previous, &b) }.
            not_to yield_control
        end
      end

      describe 'when there are no significant changes' do
        it 'returns an empty list' do
          public_body.last_edit_comment = 'Just tinkering'
          public_body.save!
          current = public_body.versions.latest
          expect { |b| current.compare(current.previous, &b) }.
            not_to yield_control
        end
      end

      describe 'when there are significant changes' do
        it 'returns a list of changes as hashes with keys :name, :from and
           :to' do
          public_body.request_email = 'new@example.com'
          public_body.save!
          current = public_body.versions.latest
          expected = { name: "Request email",
                       from: "request@example.com",
                       to: "new@example.com" }
          expect { |b| current.compare(current.previous, &b) }.
            to yield_with_args(expected)
        end
      end
    end
  end

  describe '#editor' do
    subject { described_class.new(last_edit_editor: url_name).editor }

    context 'when a user exists with the given last_edit_editor' do
      let!(:user) { FactoryBot.create(:user, url_name: url_name) }
      let(:url_name) { 'test_admin' }
      it { is_expected.to eq(user) }
    end

    context 'when no user exists with the given last_edit_editor' do
      let(:url_name) { 'no_user_with_this_url_name' }
      it { is_expected.to be_nil }
    end
  end
end
