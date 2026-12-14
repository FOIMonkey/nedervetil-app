require 'spec_helper'

RSpec.describe HasTagString::HasTagStringTag do
  describe '.from_string' do
    subject { described_class.from_string(tag) }

    context 'with a name' do
      let(:tag) { 'foo' }
      it { is_expected.to be_a(described_class) }
      it { is_expected.to have_attributes(name: 'foo', value: nil) }
    end

    context 'with a name and value' do
      let(:tag) { 'foo:bar' }
      it { is_expected.to be_a(described_class) }
      it { is_expected.to have_attributes(name: 'foo', value: 'bar') }
    end
  end
end

# Named models for the tag specs, kept off the top level.
module TagSpecModels
  class ModelWithTag < ApplicationRecord
    has_tag_string
    after_initialize { self.name ||= 'test' }
  end

  class AnotherModelWithTag < ApplicationRecord
    has_tag_string
    after_initialize { self.name ||= 'test' }
  end

  class GlobalizeModelWithTag < ApplicationRecord
    translates :name
    has_tag_string
    after_initialize { self.name ||= 'test' }
  end

  class CreateModelsWithTags < ActiveRecord::Migration[4.2] # 1.2
    def self.up
      self.verbose = false

      create_table :model_with_tags, force: true do |t|
        t.string :name
        t.timestamps null: false
      end

      create_table :another_model_with_tags, force: true do |t|
        t.string :name
        t.timestamps null: false
      end

      create_table :globalize_model_with_tags, force: true do |t|
        t.timestamps null: false
      end

      create_table :globalize_model_with_tag_translations, force: true do |t|
        t.references 'globalize_model_with_tag',
                     null: false,
                     index: {
                       name: 'index_globalize_tagged_translations_with_tag_id'
                     }
        t.string :locale, null: false
        t.string :name
        t.timestamps null: false
      end
    end

    def self.down
      self.verbose = false
      drop_table :model_with_tags, force: true
      drop_table :another_model_with_tags, force: true
    end
  end
end

RSpec.describe HasTagString::HasTagStringTag, 'taggable model' do
  before(:all) do
    TagSpecModels::CreateModelsWithTags.up
  end

  after(:all) do
    TagSpecModels::CreateModelsWithTags.down
  end

  describe '.find_by_tag' do
    subject { TagSpecModels::ModelWithTag.find_by_tag('test') }

    context 'when a record with the tag does not exist' do
      let!(:model_1) { TagSpecModels::ModelWithTag.create(tag_string: 'foo') }
      it { is_expected.to be_empty }
    end

    context 'when a record with the tag exists' do
      let!(:model_1) { TagSpecModels::ModelWithTag.create(tag_string: 'test') }
      it { is_expected.to match_array([model_1]) }
    end

    context 'when a record with several tags exists' do
      let!(:model_1) do
        TagSpecModels::ModelWithTag.create(tag_string: 'foo test')
      end
      it { is_expected.to match_array([model_1]) }
    end

    context 'when several records with the tag exist' do
      let!(:model_1) { TagSpecModels::ModelWithTag.create(tag_string: 'test') }
      let!(:model_2) { TagSpecModels::ModelWithTag.create(tag_string: 'test') }
      let!(:model_3) do
        TagSpecModels::ModelWithTag.create(tag_string: 'foo test')
      end
      it { is_expected.to match_array([model_1, model_2, model_3]) }
    end

    context 'sorting the results' do
      let!(:model_1) do
        TagSpecModels::ModelWithTag.create(name: 'b', tag_string: 'test')
      end
      let!(:model_2) do
        TagSpecModels::ModelWithTag.create(name: 'c', tag_string: 'test')
      end
      let!(:model_3) do
        TagSpecModels::ModelWithTag.create(name: 'a', tag_string: 'foo test')
      end

      it 'sorts by name ASC' do
        expect(subject).to match([model_3, model_1, model_2])
      end
    end

    context 'when a model gets tagged twice with the same tag' do
      let!(:model_1) do
        TagSpecModels::ModelWithTag.create(tag_string: 'test test')
      end

      it 'does not return two instances' do
        expect(subject).to match_array([model_1])
      end
    end

    context 'when a different model with the tag exists' do
      let!(:model_1) do
        TagSpecModels::AnotherModelWithTag.create(tag_string: 'test')
      end
      it { is_expected.to be_empty }
    end

    context 'when a different model with a different tag exists' do
      let!(:model_1) do
        TagSpecModels::AnotherModelWithTag.create(tag_string: 'foo')
      end
      it { is_expected.to be_empty }
    end

    context 'when several records with the tag exist' do
      let!(:model_1) { TagSpecModels::ModelWithTag.create(tag_string: 'test') }
      let!(:model_2) do
        TagSpecModels::ModelWithTag.create(tag_string: 'foo test')
      end
      let!(:model_3) do
        TagSpecModels::AnotherModelWithTag.create(tag_string: 'test')
      end
      let!(:model_4) do
        TagSpecModels::AnotherModelWithTag.create(tag_string: 'foo test')
      end
      it { is_expected.to match_array([model_1, model_2]) }
    end

    context 'when several translated records with the tag exist' do
      let!(:model_1) do
        TagSpecModels::GlobalizeModelWithTag.
          create(name: 'b', tag_string: 'test')
      end
      let!(:model_2) do
        TagSpecModels::GlobalizeModelWithTag.
          create(name: 'c', tag_string: 'test')
      end
      let!(:model_3) do
        TagSpecModels::GlobalizeModelWithTag.
          create(name: 'a', tag_string: 'foo test')
      end

      it 'sorts by name ASC' do
        subject = TagSpecModels::GlobalizeModelWithTag.find_by_tag('test')
        expect(subject).to match([model_3, model_1, model_2])
      end
    end
  end

  describe '#add_tag_if_not_already_present' do
    subject { model.add_tag_if_not_already_present(tag) }

    let!(:model) do
      TagSpecModels::ModelWithTag.create(tag_string: 'foo testing')
    end

    context 'when the tag is already present' do
      let(:tag) { 'foo' }
      it { is_expected.to eq('foo testing') }
    end

    context 'when a similar tag is already present' do
      let(:tag) { 'test' }
      it { is_expected.to eq('foo testing test') }
    end

    context 'when the tag is not present' do
      let(:tag) { 'bar' }
      it { is_expected.to eq('foo testing bar') }
    end
  end
end

RSpec.describe HasTagString::HasTagStringTag, 'tags on different models' do
  # A request and an authority that share an id.
  let(:id) { 900_042 }
  let(:info_request) { FactoryBot.create(:info_request, id: id) }
  let(:public_body) { FactoryBot.create(:public_body, id: id) }

  it 'lets a request and an authority with the same id carry the same ' \
     'name:value tag' do
    expect(info_request.id).to eq(public_body.id)

    info_request.tag_string = 'source:feed'
    public_body.tag_string = 'source:feed'

    expect(info_request.reload.tag_string).to eq('source:feed')
    expect(public_body.reload.tag_string).to eq('source:feed')
  end

  it 'refuses the same name:value tag twice on one record' do
    public_body.tag_string = 'source:feed'

    expect do
      described_class.create!(model_type: 'PublicBody', model_id: id,
                              name: 'source', value: 'feed')
    end.to raise_error(ActiveRecord::RecordNotUnique)
  end
end

RSpec.describe HasTagString::HasTagStringTag, " when fiddling with tag strings" do
  it "should be able to make a new tag and save it" do
    @tag = HasTagString::HasTagStringTag.new
    @tag.model_type = 'PublicBody'
    @tag.model_id = public_bodies(:geraldine_public_body).id
    @tag.name = "moo"
    @tag.save!
  end
end
