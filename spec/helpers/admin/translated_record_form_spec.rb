require 'spec_helper'

RSpec.describe Admin::TranslatedRecordForm do
  let(:builder) { described_class.new(:mock, resource, template, {}) }
  let(:template) { self }

  describe '#translated_fields' do
    subject do
      builder.translated_fields { |t| template.concat(t.text_field(:name)) }.
        to_s
    end

    let(:resource) do
      AlaveteliLocalization.with_locale(AlaveteliLocalization.default_locale) do
        FactoryBot.create(:outgoing_message_snippet, name: 'Foo')
      end
    end

    context 'with a single locale' do
      let(:html) do
        <<~HTML.gsub(/\n\s*/, '').strip
        <div id="div-locales" data-controller="locale-tabs">
          <ul class="locales nav nav-tabs" role="tablist">
            <li class="active" role="presentation"><a role="tab" aria-controls="div-locale-en" aria-selected="true" data-locale-tabs-target="tab" data-action="click-&gt;locale-tabs#select" href="#div-locale-en">English</a></li>
          </ul>
          <div class="tab-content">
            <div id="div-locale-en" class="tab-pane active" role="tabpanel" data-locale-tabs-target="panel">
              <input value="en" type="hidden" name="outgoing_message_snippet[locale]" id="outgoing_message_snippet_locale" />
              <input type="text" value="Foo" name="outgoing_message_snippet[name]" id="outgoing_message_snippet_name" />
            </div>
          </div>
        </div>
        HTML
      end

      it { is_expected.to eq(html) }
    end

    context 'with multiple locales' do
      before do
        AlaveteliLocalization.with_locale(:es) do
          resource.update!(name: 'El Foo', body: 'El cuerpo')
        end

        @translation_id = resource.translations.find_by(locale: 'es')&.id
      end

      let(:html) do
        <<~HTML.gsub(/\n\s*/, '').strip
        <div id="div-locales" data-controller="locale-tabs">
          <ul class="locales nav nav-tabs" role="tablist">
            <li class="active" role="presentation"><a role="tab" aria-controls="div-locale-en" aria-selected="true" data-locale-tabs-target="tab" data-action="click-&gt;locale-tabs#select" href="#div-locale-en">English</a></li>
            <li role="presentation"><a role="tab" aria-controls="div-locale-es" aria-selected="false" data-locale-tabs-target="tab" data-action="click-&gt;locale-tabs#select" href="#div-locale-es">español</a></li>
          </ul>
          <div class="tab-content">
            <div id="div-locale-en" class="tab-pane active" role="tabpanel" data-locale-tabs-target="panel">
              <input value="en" type="hidden" name="outgoing_message_snippet[locale]" id="outgoing_message_snippet_locale" />
              <input type="text" value="Foo" name="outgoing_message_snippet[name]" id="outgoing_message_snippet_name" />
            </div>
            <div id="div-locale-es" class="tab-pane" role="tabpanel" data-locale-tabs-target="panel">
              <input value="es" type="hidden" name="mock[translations_attributes][es][locale]" id="mock_translations_attributes_es_locale" />
              <input type="text" value="El Foo" name="mock[translations_attributes][es][name]" id="mock_translations_attributes_es_name" />
              <input type="hidden" value="#{@translation_id}" name="mock[translations_attributes][es][id]" id="mock_translations_attributes_es_id" />
            </div>
          </div>
        </div>
        HTML
      end

      it { is_expected.to eq(html) }
    end
  end

  describe '#error_messages' do
    subject { builder.error_messages }

    before { resource.valid?  }

    context 'when the default locale has errors' do
      let(:resource) do
        FactoryBot.build(:outgoing_message_snippet, name: nil)
      end

      let(:html) do
        <<~HTML.gsub(/\n\s*/, '').strip
        <div class="error-messages">
          <div>
            English
            <ul>
              <li>name can&#39;t be blank</li>
            </ul>
          </div>
        </div>
        HTML
      end

      it { is_expected.to eq(html) }
    end

    context 'when a non-default locale has errors' do
      let(:resource) do
        resource = FactoryBot.build(:outgoing_message_snippet)
        resource.translations.build(locale: :es, body: 'No name')
        resource
      end

      let(:html) do
        <<~HTML.gsub(/\n\s*/, '').strip
        <div class="error-messages">
          <div>
            español
            <ul>
              <li>name can&#39;t be blank</li>
            </ul>
          </div>
        </div>
        HTML
      end

      it { is_expected.to eq(html) }
    end

    context 'when multiple locales have errors' do
      let(:resource) do
        resource = FactoryBot.build(:outgoing_message_snippet, name: nil)
        resource.translations.build(locale: :es, body: 'No name')
        resource
      end

      let(:html) do
        <<~HTML.gsub(/\n\s*/, '').strip
        <div class="error-messages">
          <div>
            English
            <ul>
              <li>name can&#39;t be blank</li>
            </ul>
          </div>
          <div>
            español
            <ul>
              <li>name can&#39;t be blank</li>
            </ul>
          </div>
        </div>
        HTML
      end

      it { is_expected.to eq(html) }
    end
  end
end
