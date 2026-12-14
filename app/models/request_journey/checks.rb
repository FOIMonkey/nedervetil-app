module RequestJourney
  # One optional edit on Check and send. Match the words the writer can change,
  # never the generated address or signature. Nothing here changes a draft.
  module Checks
    Check = Struct.new(:line, :note, :link, keyword_init: true)

    LONG = 800
    VERY_LONG = 2_000
    LONG_NOTE = N_('Keep the records, dates and reference numbers. ' \
                   'Can you cut any background?')
    VERY_LONG_NOTE = N_('Put your main question first. Remove less important ' \
                        'questions, repeated instructions and background.')
    SUBJECT_ACCESS = 'https://ico.org.uk/for-the-public/getting-copies-of-your-information-subject-access-request/'.freeze

    module_function

    def review(subject:, body:, recipient:, signer:)
      middle = RequestLetter.split(body, recipient, signer)
      self.for(middle || body, subject: subject, template: !middle.nil?)
    end

    def for(text, subject: nil, template: false)
      fields = [subject, text].map { |s| s.to_s.tr("\u00a0‑‐", ' -') }
      draft_check(fields, template) || content_check(fields) ||
        length_check(RequestLetter::Length.count(text))
    end

    def draft_check(fields, template)
      if fields.any?(Phrases::GAP)
        Check.new(line: _('Fill in the gaps'),
                  note: _('Check the text in brackets. Replace it with ' \
                          'details that help find the records or delete it.'))
      elsif fields.any? { |field| Phrases.drafting?(field) }
        Check.new(line: _('Remove drafting instructions'),
                  note: _('Check the opening and closing lines. Keep only ' \
                          'the words you want the public body to read.'))
      elsif fields.any?(Phrases::CITATION)
        Check.new(line: _('Check your references'),
                  note: _('A citation marker may not work in email. Check ' \
                          'the source and give its title or a link.'))
      elsif template && Phrases::LETTER.match?(fields.last)
        Check.new(line: _('Check the greeting and sign-off'),
                  note: _('We add the subject, greeting and your name. ' \
                          'Remove any extra copies from your message.'))
      end
    end

    def content_check(fields)
      parts = Phrases.clauses(fields)
      return about_you if Phrases.asks_for?(parts, Phrases::PERSONAL)

      if parts.any? { |part| Phrases.broad?(part) }
        Check.new(
          line: _('Name the records'),
          note: _('Limit it to the people, dates and records you need.')
        )
      elsif Phrases.asks_for?(parts, Phrases::OWN_CASE)
        about_you
      elsif fields.any?(Phrases::NEW_EXPLANATION) &&
            fields.none?(Phrases::RECORD_REQUEST)
        Check.new(line: _('Ask for existing records'),
                  note: _('Try asking for the report, minutes or recorded ' \
                          'reasons behind the decision.'))
      end
    end

    def about_you
      Check.new(
        line: _('About you?'),
        note: _('For your own personal information, make a subject access ' \
                'request directly to the organisation.'),
        link: [_('How to ask'), SUBJECT_ACCESS]
      )
    end

    def length_check(length)
      if length >= VERY_LONG
        Check.new(line: _('Start with the essentials'), note: _(VERY_LONG_NOTE))
      elsif length >= LONG
        Check.new(line: _('Keep it focused'), note: _(LONG_NOTE))
      end
    end
  end
end
