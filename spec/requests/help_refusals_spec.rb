require 'spec_helper'

RSpec.describe 'The refusal checker', type: :request do
  # Read afresh each time: several examples fetch more than one page.
  def page = Nokogiri::HTML(response.body)
  def frame = page.at_css('turbo-frame#refusal-check')

  after { HelpSite.reset_root! }

  def rows
    page.css('.help-rows a').
      reject { _1.ancestors('.refusal-common').any? }.
      map { _1.text.squish }
  end

  context 'with no pack' do
    it 'has no pages' do
      %w[/help/refusals /help/refusals/cost].each do |path|
        get path
        expect(response).to have_http_status(:not_found), path
      end
    end

    it 'has no link from the page on challenging a reply' do
      get '/help/unhappy'
      expect(response.body).not_to include('/help/refusals')
    end
  end

  context 'with a pack that has one' do
    before { HelpSite.root = Rails.root.join('spec/fixtures/help_site').to_s }

    describe 'the list of reasons' do
      it 'first asks where the public body is' do
        get '/help/refusals'
        expect(page.at_css('h1.page-band__title').text).to eq('Check a refusal')
        expect(rows.size).to eq(2)
        expect(page.css('.help-rows a').map { _1['href'] }).
          to eq(%w[/help/refusals?where=uk /help/refusals?where=scotland])
        expect(response.headers['x-robots-tag']).to be_nil
      end

      it 'lists the reasons a body there can give, with their numbers and switch' do
        get '/help/refusals', params: { where: 'scotland' }
        tabs = page.css('.refusal-switch a').map { [_1.text, _1['href']] }
        expect(tabs).to eq(
          [['UK-wide, England, Wales, NI', '/help/refusals?where=uk'],
           ['Scottish authorities', '/help/refusals?where=scotland']]
        )
        expect(page.css('.refusal-common .help-rows a').map { _1.text.squish }).
          to eq(['It would cost too much Section 12 or Regulation 10(4)(b)'])
        expect(page.css('.refusal-group h3').map(&:text)).
          to eq(['Cost', 'Other reasons'])
        expect(rows).to eq(
          ['It would cost too much Section 12 or Regulation 10(4)(b)',
           'It is already on the shelf Section 25', 'They did not reply']
        )
        expect(page.at_css('.help-rows a')['href']).
          to eq('/help/refusals/cost?where=scotland')
        expect(response.headers['x-robots-tag']).to eq('noindex, nofollow')
      end

      it 'says so when no questions are written for bodies there' do
        get '/help/refusals', params: { where: 'uk' }
        expect(page.at_css('.refusal-unwritten h2').text).
          to eq('We don’t have questions for public bodies there yet')
        expect(rows).to eq([])
        expect(page.css('.refusal-unwritten a').map { _1['href'] }).
          to eq(%w[/help/unhappy?where=uk])
      end

      it 'asks again for a place it does not know' do
        get '/help/refusals', params: { where: 'mars' }
        expect(rows.size).to eq(2)
      end
    end

    describe 'a reason' do
      it 'is not found when the pack has no such reason' do
        get '/help/refusals/nothing'
        expect(response).to have_http_status(:not_found)
      end

      it 'asks where the body is when it has not been told' do
        get '/help/refusals/cost'
        expect(page.at_css('h1.page-band__title').text).
          to eq('It would cost too much')
        expect(frame.css('a').map { _1['href'] }).
          to eq(%w[/help/refusals/cost?where=uk
                   /help/refusals/cost?where=scotland])
      end

      it 'asks which law the reply mentioned when two laws have questions' do
        get '/help/refusals/cost', params: { where: 'scotland' }
        expect(frame.at_css('h2').text).
          to eq('Which law did their reply mention?')
        choices = frame.css('.refusal-choices a').map do |link|
          [link.at_css('b').text, link['href']]
        end
        expect(choices).to eq(
          [['Section 12', '/help/refusals/cost?law=foisa&where=scotland'],
           ['Regulation 10(4)(b)',
            '/help/refusals/cost?law=eisr&where=scotland'],
           ['I’m not sure', '/help/refusals/cost?law=unsure&where=scotland']]
        )
      end

      it 'asks a plain-language question when the visitor is unsure of the law' do
        get '/help/refusals/cost', params: { where: 'scotland', law: 'unsure' }
        expect(frame.at_css('h2').text).
          to eq('What is the withheld information about?')
        expect(frame.text).to include('financial, cost or contract records')
        hrefs = frame.css('.refusal-choices a').map { _1['href'] }
        expect(hrefs).to eq(
          ['/help/refusals/cost?law=eisr&where=scotland',
           '/help/refusals/cost?law=foisa&where=scotland']
        )
        expect(frame.at_css('.refusal-actions a')['href']).
          to eq('/help/refusals/cost?where=scotland')
      end

      it 'goes straight to the questions when only one law has the reason' do
        get '/help/refusals/on-the-shelf', params: { where: 'scotland' }
        expect(frame.at_css('legend').text).to eq('Which did they say?')
      end

      it 'says so for a reason bodies there cannot give' do
        get '/help/refusals/no-reply', params: { where: 'uk' }
        expect(frame.at_css('h2').text).
          to eq('We don’t have questions for this reason yet')
      end

      it 'says so when no questions are written for that law' do
        get '/help/refusals/cost', params: { where: 'uk' }
        expect(frame.at_css('h2').text).
          to eq('We don’t have questions for this reason yet')
        expect(frame.css('a').map { _1['href'] }).
          to eq(%w[/help/refusals /help/unhappy?law=foi&where=uk
                   /help/refusals?where=uk])
      end
    end

    describe 'the questions' do
      let(:asked) { { where: 'scotland', law: 'foisa' } }

      it 'start with the first, as one-click links carrying canonical answers' do
        get '/help/refusals/cost', params: asked
        expect(frame.at_css('h2.refusal-question__title').text).
          to eq('Did they give an estimate of the cost?')
        choices = frame.css('.refusal-choices a').map do |link|
          [link.text.squish, link['href']]
        end
        expect(choices).to eq(
          [['Yes, they gave a figure',
            '/help/refusals/cost?a=0&law=foisa&where=scotland'],
           ['No, they only said it would cost too much',
            '/help/refusals/cost?a=1&law=foisa&where=scotland']]
        )
        expect(frame.css('.refusal-help li').map(&:text)).
          to eq(['A number of hours', 'A list of the work'])
        expect(frame.css('input[type=checkbox]')).to be_empty
      end

      it 'go on to the next question, showing the answer trail' do
        get '/help/refusals/cost', params: asked.merge(a: '0')
        expect(frame.at_css('h2.refusal-question__title').text).
          to eq('Did they suggest how to ask for less?')
        expect(frame.css('.refusal-trail li').size).to eq(1)
        expect(frame.at_css('.refusal-trail a')['href']).
          to eq('/help/refusals/cost?law=foisa&where=scotland')
        expect(frame.at_css('.refusal-actions a')['href']).
          to eq('/help/refusals/cost?law=foisa&where=scotland')
      end

      it 'also accepts pick= for compatibility' do
        get '/help/refusals/cost', params: asked.merge(pick: '0')
        expect(frame.at_css('h2.refusal-question__title').text).
          to eq('Did they suggest how to ask for less?')
      end

      it 'start again for answers that do not fit' do
        ['9', '1.0', 'x', '0.-1', '0' * 40, '0-1', '0.0-1'].each do |answers|
          get '/help/refusals/cost', params: asked.merge(a: answers)
          expect(response).to have_http_status(:ok), answers
          expect(frame.at_css('h2.refusal-question__title').text).
            to eq('Did they give an estimate of the cost?'), answers
          expect(frame.css('.refusal-trail li')).to be_empty, answers
        end
      end
    end

    describe 'a question that takes several answers' do
      let(:asked) { { where: 'scotland' } }

      def heading = (frame.at_css('legend') || frame.at_css('h2.refusal-question__title')).text

      def answers_so_far
        frame.at_css('form input[name=a]')&.[]('value') ||
          frame.at_css('.refusal-choices a')&.[]('href')&.then { Rack::Utils.parse_query(URI.parse(_1).query)['a']&.sub(/\.\d+\z/, '') }
      end

      def inputs(type)
        frame.css("input[type=#{type}]").map { [_1['name'], _1['value']] }
      end

      it 'has tick boxes for the parts, and the other choices below' do
        get '/help/refusals/on-the-shelf', params: asked
        expect(inputs('checkbox')).to eq([['parts[]', '0'], ['parts[]', '1']])
        expect(inputs('radio')).to eq([%w[pick 2]])
        expect(frame.at_css('input[type=radio]')['required']).to be_nil
        expect(frame.css('.refusal-hint, .refusal-or').map(&:text)).
          to eq(['Tick each one that applies.', 'Or'])
        expect(frame.css('.refusal-option').map { _1.text.squish }).to eq(
          ['It is in the catalogue', 'It is in another library',
           'They did not say']
        )
      end

      it 'takes one tick as one answer' do
        get '/help/refusals/on-the-shelf', params: asked.merge(parts: %w[1])
        expect(heading).to eq('Did they name the library?')
        expect(answers_so_far).to eq('1')
        expect(frame.at_css('.refusal-part')).to be_nil
      end

      it 'asks about each part ticked in turn, saying which' do
        get '/help/refusals/on-the-shelf', params: asked.merge(parts: %w[1 0])
        expect(heading).to eq('Did they tell you where to find it?')
        expect(frame.at_css('.refusal-part').text).
          to eq('Part 1 of 2: It is in the catalogue')
        expect(answers_so_far).to eq('0-1')
        expect(frame.at_css('.refusal-actions a')['href']).
          to eq('/help/refusals/on-the-shelf?was=0-1&where=scotland')
        expect(frame.at_css('.refusal-trail a')['href']).
          to eq('/help/refusals/on-the-shelf?was=0-1&where=scotland')

        get '/help/refusals/on-the-shelf',
            params: asked.merge(a: '0-1.1')
        expect(heading).to eq('Did they name the library?')
        expect(frame.at_css('.refusal-part').text).
          to eq('Part 2 of 2: It is in another library')
        expect(frame.at_css('.refusal-actions a')['href']).
          to eq('/help/refusals/on-the-shelf?a=0-1&where=scotland')
      end

      it 'restores previous ticks or pick when returning via was=' do
        get '/help/refusals/on-the-shelf', params: asked.merge(was: '0-1')
        checked = frame.css('input[type=checkbox][checked]').map { _1['value'] }
        expect(checked).to eq(%w[0 1])
        expect(frame.css('input[type=radio][checked]')).to be_empty

        get '/help/refusals/on-the-shelf', params: asked.merge(was: '1')
        expect(frame.css('input[type=checkbox][checked]').map { _1['value'] }).
          to eq(%w[1])

        get '/help/refusals/on-the-shelf', params: asked.merge(was: '2')
        expect(frame.css('input[type=checkbox][checked]')).to be_empty
        expect(frame.css('input[type=radio][checked]').map { _1['value'] }).
          to eq(%w[2])

        %w[9 x 0-2].each do |bad|
          get '/help/refusals/on-the-shelf', params: asked.merge(was: bad)
          expect(frame.css('input[checked]')).to be_empty, bad
        end
      end

      it 'counts ticks over the other choice when both are sent' do
        get '/help/refusals/on-the-shelf',
            params: asked.merge(parts: %w[0 1], pick: 2)
        expect(answers_so_far).to eq('0-1')
      end

      it 'ends with what each part came to, and one letter for them all' do
        get '/help/refusals/on-the-shelf', params: asked.merge(a: '0-1.1.1')
        expect(frame.at_css('h2').text).to eq('What your answers show')
        found = frame.css('.refusal-finding').map do |finding|
          [finding.at_css('h3').text,
           finding.at_css('.refusal-finding__heading').text]
        end
        expect(found).
          to eq([['It is in the catalogue', 'They did not say where it is'],
                 ['It is in another library', 'Ask which library has it']])
        expect(frame.css('.refusal-letter p').map(&:text)).to eq(
          ['Dear [AUTHORITY NAME],',
           'I am requesting a review of your decision dated ' \
           '[DATE OF RESPONSE].',
           'Your response raised more than one point, so I have addressed ' \
           'each below.',
           'Regarding It is in the catalogue:',
           'You did not tell me where the information is published.',
           'Please reply within 20 working days.',
           'Regarding It is in another library:',
           'Please tell me which library holds the book.',
           'Please reply within 20 working days.',
           'Yours faithfully']
        )
        expect(frame.at_css('.refusal-actions--after a')['href']).
          to eq('/help/refusals/on-the-shelf?a=0-1.1&where=scotland')
      end

      it 'says it once when every part came to the same' do
        get '/help/refusals/on-the-shelf', params: asked.merge(a: '0-1.2.2')
        expect(frame.at_css('h2').text).
          to eq('They gave no reason for the secrecy')
        expect(frame.at_css('.refusal-finding')).to be_nil
        expect(frame.css('.refusal-letter p').map(&:text)).not_to include(
          a_string_starting_with('Regarding')
        )
      end

      it 'says what else to do for a part that looks right' do
        get '/help/refusals/on-the-shelf', params: asked.merge(a: '0-1.0.1')
        expect(frame.css('.refusal-finding').size).to eq(2)
        expect(frame.at_css('.refusal-finding').text).
          to include('The refusal looks right', 'Ask the other library.')
        expect(frame.css('.refusal-letter p').map(&:text)).to eq(
          ['Dear [AUTHORITY NAME],',
           'I am writing about your response dated [DATE OF RESPONSE].',
           'Regarding It is in another library:',
           'Please tell me which library holds the book.',
           'Please reply within 20 working days.', 'Yours faithfully']
        )
      end

      it 'says so once when every part looks right' do
        get '/help/refusals/on-the-shelf', params: asked.merge(a: '0-1.0.0')
        expect(frame.at_css('h2').text).to eq('The refusal looks right')
        expect(frame.at_css('.refusal-letter')).to be_nil
        expect(frame.text).to include('Ask the other library.')
      end

      it 'starts again for ticks that do not fit' do
        ['0-2', '1-0', '0-0', '0-1.1.1.0', '0-1.0-1'].each do |answers|
          get '/help/refusals/on-the-shelf', params: asked.merge(a: answers)
          expect(response).to have_http_status(:ok), answers
          expect(heading).to eq('Which did they say?'), answers
          expect(answers_so_far).to be_nil, answers
        end
        get '/help/refusals/on-the-shelf', params: asked.merge(parts: 'x')
        expect(heading).to eq('Which did they say?')
      end
    end

    describe 'an outcome' do
      let(:asked) { { where: 'scotland', law: 'foisa' } }

      it 'stops at the first problem, with deadline and letter' do
        get '/help/refusals/cost', params: asked.merge(a: '1')
        expect(frame.at_css('.refusal-outcome h2').text).
          to eq('They did not explain the cost')
        expect(frame.at_css('.refusal-deadline').text).
          to include('40 working days of when their reply was due')
        expect(frame.css('.refusal-letter p').map(&:text)).to eq(
          ['Dear [AUTHORITY NAME],',
           'I am requesting a review of your decision dated ' \
           '[DATE OF RESPONSE].',
           'You did not give a cost estimate.',
           'Please send one, showing [WHAT YOU WANT TO SEE].',
           'Yours faithfully']
        )
        copy = frame.at_css('.refusal-copy button')
        expect(copy['data-clipboard-text-value']).
          to include("You did not give a cost estimate.\n\nPlease send one")
        expect(frame.css('a').map(&:text)).not_to include('Use in review')
        unhappy = frame.at_css('.refusal-actions--after a[href*="/unhappy"]')
        expect(unhappy['href']).to eq('/help/unhappy?law=foisa&where=scotland')
      end

      it 'keeps the FOISA review deadline visible on an informal reply' do
        get '/help/refusals/cost', params: asked.merge(a: '0.1')
        expect(frame.at_css('.refusal-deadline').text).
          to include('Asking a question does not extend your review deadline',
                     'when their reply was due')
      end

      it 'says when the refusal looks right, and what else to do' do
        get '/help/refusals/cost', params: asked.merge(a: '0.0')
        expect(frame.at_css('.refusal-outcome h2').text).
          to eq('The refusal looks right')
        expect(frame.at_css('.refusal-letter')).to be_nil
        expect(frame.text).to include('Ask for less, or ask in smaller parts.')
      end
    end

    describe 'the page on challenging a reply' do
      def checks = page.css('#left_column_flip a').map { _1['href'] }.grep(/refusals/)

      it 'links to the checker for the part of the UK it has questions for' do
        get '/help/unhappy'
        expect(checks).to eq(%w[/help/refusals?where=scotland])
      end

      it 'links to it from a Scottish request, and not from any other' do
        user = FactoryBot.create(:user)
        scottish = FactoryBot.create(:public_body, tag_string: 'scotland')
        theirs = FactoryBot.create(:info_request, user: user,
                                                  public_body: scottish)
        other = FactoryBot.create(:info_request, user: user)
        sign_in user

        get "/help/unhappy/#{theirs.url_title}"
        expect(checks).to eq(["/help/refusals?request=#{theirs.url_title}"])

        get "/help/unhappy/#{other.url_title}"
        expect(response).to have_http_status(:ok)
        expect(checks).to eq([])
      end
    end

    describe 'coming from a request' do
      let(:user) { FactoryBot.create(:user) }
      let(:body) { FactoryBot.create(:public_body, tag_string: 'scotland') }
      let(:info_request) do
        FactoryBot.create(:info_request_with_incoming,
                          user: user, public_body: body)
      end
      let(:from_request) { { request: info_request.url_title } }

      context 'when it is the requester’s own' do
        before { sign_in user }

        it 'knows where the body is, and is never stored by a cache' do
          get '/help/refusals', params: from_request
          expect(page.at_css('.refusal-about').text).
            to include(info_request.title)
          expect(rows).to include('They did not reply')
          expect(page.at_css('.help-rows a')['href']).
            to eq("/help/refusals/cost?request=#{info_request.url_title}")
          expect(response.headers['cache-control']).to eq('private, no-store')
        end

        it 'offers to put review wording in a review of that request' do
          get '/help/refusals/cost',
              params: from_request.merge(law: 'foisa', a: '1')
          link = frame.at_css('a.help-button')
          expect(link.text).to eq('Use in review')
          expect(link['href']).to eq(
            "/request/#{info_request.url_title}/followups/new?" \
            'internal_review=1&point=cost_scotland%3A1#followup'
          )
          expect(frame.css('.refusal-letter p').map(&:text)).
            to eq(['You did not give a cost estimate.',
                   'Please send one, showing [WHAT YOU WANT TO SEE].'])
        end

        it 'offers to put reply wording in a reply' do
          get '/help/refusals/cost',
              params: from_request.merge(law: 'foisa', a: '0.1')
          link = frame.at_css('a.help-button')
          expect(link.text).to eq('Use in reply')
          expect(link['href']).to eq(
            "/request/#{info_request.url_title}/followups/new?" \
            'point=cost_scotland%3A0.1#followup'
          )
        end
      end

      describe 'the letter on that request' do
        let(:grounds) do
          "You did not give a cost estimate.\n\n" \
            'Please send one, showing [WHAT YOU WANT TO SEE].'
        end

        def write(**params)
          get new_request_followup_path(info_request.url_title, **params)
          expect(response).to have_http_status(:ok)
        end

        before { sign_in user }

        it 'is a Scottish review showing the checker grounds directly' do
          write(internal_review: 1, point: 'cost_scotland:1')
          hidden = page.at_css('input[type=hidden][name=review_reason]')
          expect(hidden['value']).to eq('other')
          expect(page.css('.followup-choices')).to be_empty
          expect(page.at_css('textarea[name=review_more]').text.strip).
            to eq(grounds)
          expect(page.at_css('[data-review-letter-target=more]').text).
            to eq(grounds)
          expect(page.at_css('.followup-letter').text).
            not_to include('Your reason, from your choice above.')
        end

        it 'keeps what the requester typed over the wording' do
          write(internal_review: 1, point: 'cost_scotland:1',
                review_reason: 'late', review_more: '')
          expect(page.at_css('input[name=review_reason][checked]')['value']).
            to eq('late')
          expect(page.at_css('textarea[name=review_more]').text.strip).to eq('')
        end

        it 'is a review with every ticked part’s wording' do
          write(internal_review: 1, point: 'shelf_scotland:0-1.1.1')
          more = page.at_css('textarea[name=review_more]').text.strip
          expect(more).to start_with('Your response raised more than one point')
          expect(more).to include(
            "Regarding It is in the catalogue:\n\nYou did not tell me",
            "Regarding It is in another library:\n\nPlease tell me which"
          )
        end

        it 'sends every ticked part’s wording, with its paragraphs' do
          write(internal_review: 1, point: 'shelf_scotland:0-1.1.1')
          more = page.at_css('textarea[name=review_more]').text.strip
          post request_followups_path(info_request.url_title),
               params: { submitted_followup: 1, internal_review: 1,
                         review_reason: 'other', review_more: more }
          review = info_request.reload.outgoing_messages.
                     find_by(what_doing: 'internal_review')
          expect(review.body).to include(
            "so I have addressed each below.\n\n" \
            "Regarding It is in the catalogue:\n\n" \
            "You did not tell me where the information is published.\n\n" \
            "Please reply within 20 working days.\n\n" \
            "Regarding It is in another library:\n\n" \
            "Please tell me which library holds the book.\n\n" \
            "Please reply within 20 working days.\n\nYours faithfully,"
          )
        end

        it 'is a reply that starts with reply wording' do
          write(point: 'cost_scotland:0.1')
          expect(page.at_css('textarea#outgoing_message_letter').text.strip).
            to eq('Please tell me what you could provide within the limit.')
        end

        it 'adds review wording under the standard letter elsewhere' do
          info_request.public_body.update!(tag_string: '')
          write(internal_review: 1, point: 'cost_scotland:1')
          letter = page.at_css('textarea#outgoing_message_letter').text.strip
          expect(letter).to start_with('Please pass this to the person')
          expect(letter).to end_with(grounds)
        end

        it 'adds nothing for wording of the other kind, or an unknown name' do
          write(point: 'cost_scotland:1')
          expect(page.at_css('textarea#outgoing_message_letter').text.strip).
            to eq('')
          %w[cost_scotland:0.1 cost_scotland:0 cost_scotland:9
             x].each do |point|
            write(internal_review: 1, point: point)
            expect(page.at_css('input[name=review_reason][checked]')).
              to be_nil, point
            expect(page.at_css('textarea[name=review_more]').text.strip).
              to eq(''), point
          end
        end
      end

      # Requests are private: the checker tells nobody else that one exists.
      it 'is the plain checker for anyone else' do
        visits = [-> {}, -> { sign_in FactoryBot.create(:user) }]
        visits.each do |visit|
          visit.call
          get '/help/refusals', params: from_request
          expect(response.body).not_to include(info_request.title)
          # The layout repeats the address the visitor typed; the checker's
          # own links drop the request.
          expect(page.css('.help-site a').map { _1['href'] }.join).
            not_to include(info_request.url_title)
          expect(page.at_css('h2').text).
            to eq('Which type of public body did you write to?')
        end
      end

      it 'is the plain checker for the owner when the request is hidden' do
        info_request.update!(prominence: 'hidden',
                             title: 'Hidden edited request title')
        sign_in info_request.user
        get '/help/refusals', params: from_request
        expect(response.body).not_to include('Hidden edited request title')
        expect(page.at_css('h2').text).
          to eq('Which type of public body did you write to?')
      end
    end
  end
end
