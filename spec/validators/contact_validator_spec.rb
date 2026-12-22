require 'spec_helper'

RSpec.describe ContactValidator do
  describe '.new' do
    let(:valid_params) do
      { name: "Vinny Vanilli",
        email: "vinny@localhost",
        subject: "Why do I have such an ace name?",
        message: "You really should know!!!\n\nVinny" }
    end

    it 'validates specified attributes' do
      expect(ContactValidator.new(valid_params)).to be_valid
    end

    it 'rejects controls in quoted addresses and encoded headers' do
      ["\0", "\x01", "\x1f", "\x7f"].each do |control|
        email = "\"a#{control}b\"@example.org"
        expect(ContactValidator.new(valid_params.merge(email: email))).
          not_to be_valid
      end
      ['=?UTF-8?Q?foo=0Abar?=', '=?utf-8?B?Zm9vCmJhcg==?='].each do |text|
        expect(ContactValidator.new(valid_params.merge(subject: text))).
          not_to be_valid
      end
    end

    it 'treats a non-text header as a form error' do
      form = ContactValidator.new(valid_params.merge(subject: Object.new))
      expect(form).not_to be_valid
      expect(form.errors[:subject]).to be_present
    end

    it 'validates name is present' do
      valid_params.except!(:name)
      validator = ContactValidator.new(valid_params)
      validator.valid?
      expect(validator.errors[:name].size).to eq(1)
    end

    it 'validates email is present' do
      valid_params.except!(:email)
      validator = ContactValidator.new(valid_params)
      validator.valid?
      expect(validator.errors[:email]).
        to eq(['Please enter your email address'])
    end

    it 'validates email format' do
      valid_params[:email] = 'not-an-email'
      validator = ContactValidator.new(valid_params)
      validator.valid?
      expect(validator.errors[:email]).
        to include("Email doesn't look like a valid address")
    end

    it 'checks single-line names and subjects before mailing' do
      validator = ContactValidator.new(
        valid_params.merge(name: "Alex\nExample", subject: 'x' * 999)
      )
      expect(validator).not_to be_valid
      expect(validator.errors.attribute_names).to include(:name, :subject)
    end

    it 'checks the reply address can be used for email' do
      validator = ContactValidator.new(
        valid_params.merge(email: '"a b"@example.org')
      )
      expect(validator).not_to be_valid
      expect(validator.errors.attribute_names).to eq([:email])
    end

    it 'validates subject is present' do
      valid_params.except!(:subject)
      validator = ContactValidator.new(valid_params)
      validator.valid?
      expect(validator.errors[:subject].size).to eq(1)
    end

    it 'validates message is present' do
      valid_params.except!(:message)
      validator = ContactValidator.new(valid_params)
      validator.valid?
      expect(validator.errors[:message].size).to eq(1)
    end
  end
end
