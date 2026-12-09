require 'spec_helper'

RSpec.describe HelpSite::Refusals do
  let(:pack) { Rails.root.join('spec/fixtures/help_site').to_s }
  let(:refusals) { HelpSite::Content.new(pack).refusals }
  let(:cost) { refusals.reason('cost') }

  describe 'the reasons' do
    it 'are the rows of refusal_reasons.yml that have a slug' do
      expect(refusals.reasons.map(&:slug)).to eq(%w[cost on-the-shelf no-reply])
      expect(cost.name).to eq('It would cost too much')
      expect(cost.group).to eq('Cost')
    end

    it 'have a number under each law that has the reason' do
      expect(cost.numbers).
        to eq('foi' => '12', 'foisa' => '12', 'eisr' => '10(4)(b)')
      expect(refusals.reason('no-reply').numbers).to eq({})
    end

    it 'apply under a law where they have a number or questions' do
      expect(cost.laws_in('scotland')).to eq(%w[foisa eisr])
      expect(cost.laws_in('uk')).to eq(%w[foi])
      expect(refusals.reason('no-reply').laws_in('scotland')).to eq(%w[foisa])
      expect(refusals.reason('no-reply').laws_in('uk')).to eq([])
    end

    it 'are grouped for one part of the UK, leaving out those it lacks' do
      expect(refusals.groups('scotland').transform_values { _1.map(&:slug) }).
        to eq('Cost' => %w[cost], 'Other reasons' => %w[on-the-shelf no-reply])
      expect(refusals.groups('uk').transform_values { _1.map(&:slug) }).
        to eq('Cost' => %w[cost], 'Other reasons' => %w[on-the-shelf])
    end

    it 'lists common reasons for one part of the UK' do
      expect(refusals.common('scotland').map(&:slug)).to eq(%w[cost])
      expect(refusals.common('uk').map(&:slug)).to eq(%w[cost])
    end

    it 'are written for a part of the UK when any has questions there' do
      expect(refusals.written?('scotland')).to be(true)
      expect(refusals.written?('uk')).to be(false)
    end

    it 'have questions only under the laws the pack has written them for' do
      expect(refusals.questions(cost, 'foisa').id).to eq('cost_scotland')
      expect(refusals.questions(cost, 'eisr').id).to eq('unreasonable_scotland')
      expect(refusals.questions(cost, 'foi')).to be_nil
    end
  end

  describe 'a run of answers' do
    let(:tree) { refusals.questions(cost, 'foisa') }

    def finding(answers) = tree.after(answers).findings.sole.outcome

    it 'starts at the first question' do
      place = tree.after([])
      expect(place.question.id).to eq('estimate')
      expect([place.part, place.findings, place.letter]).to eq([nil, [], nil])
    end

    it 'goes on to the question an option leads to' do
      expect(tree.after([0]).question.id).to eq('help_offered')
    end

    it 'ends at the first thing the public body got wrong' do
      place = tree.after([1])
      expect(place.question).to be_nil
      expect(place.trail.map { [_1.question.id, _1.answer, _1.before] }).
        to eq([['estimate', 'No, they only said it would cost too much', []]])
      expect(finding([1]).kind).to eq('challenge')
      expect(finding([1]).heading).to eq('They did not explain the cost')
      expect(place.letter.send_as).to eq('review')
      expect(place.letter.grounds).to start_with('You did not give')
    end

    it 'ends by saying so when the refusal looks right' do
      place = tree.after([0, 0])
      expect(place.trail.map(&:before)).to eq([[], [0]])
      expect(finding([0, 0]).kind).to eq('correct')
      expect(finding([0, 0]).next_steps).
        to eq('Ask for less, or ask in smaller parts.')
      expect(place.letter).to be_nil
    end

    it 'is nil for answers the questions could not have been given' do
      [[5], [1, 0], [[0, 1]], [0, [0, 1]]].each do |answers|
        expect(tree.after(answers)).to be_nil, answers.inspect
      end
    end
  end

  describe 'a question that takes several answers' do
    let(:tree) { refusals.questions(refusals.reason('on-the-shelf'), 'foisa') }

    it 'lists the options that can be ticked together' do
      expect(tree.questions.map(&:several)).to eq([[0, 1], [], []])
    end

    it 'takes one answer like any other question' do
      expect(tree.after([0]).question.id).to eq('told_where')
      expect(tree.after([0]).part).to be_nil
      expect(tree.after([2]).findings.sole.part).to be_nil
      expect(tree.after([2]).findings.sole.parts).to eq([])
    end

    it 'follows each part ticked to its own outcome, one after another' do
      first = tree.after([[0, 1]])
      expect(first.question.id).to eq('told_where')
      expect(first.part).to eq([1, 2, 'It is in the catalogue'])

      second = tree.after([[0, 1], 1])
      expect(second.question.id).to eq('named')
      expect(second.part).to eq([2, 2, 'It is in another library'])

      done = tree.after([[0, 1], 1, 0])
      expect(done.question).to be_nil
      expect(done.findings.map { [_1.part, _1.outcome.id] }).
        to eq([['It is in the catalogue', 'not_told'],
               ['It is in another library', 'looks_right']])
    end

    it 'names the challenged part when only one of several parts has a letter' do
      letter = tree.after([[0, 1], 1, 0]).letter
      expect(letter.send_as).to eq('review')
      expect(letter.grounds.split("\n\n")).to eq(
        ['Regarding It is in the catalogue:',
         'You did not tell me where the information is published.',
         'Please reply within 20 working days.']
      )
    end

    it 'joins several parts’ letters under one opening, as a review' do
      letter = tree.after([[0, 1], 1, 1]).letter
      expect(letter.send_as).to eq('review')
      expect(letter.opening).to start_with('I am requesting a review')
      expect(letter.grounds.split("\n\n")).to eq(
        ['Your response raised more than one point, so I have addressed each ' \
         'below.',
         'Regarding It is in the catalogue:',
         'You did not tell me where the information is published.',
         'Please reply within 20 working days.',
         'Regarding It is in another library:',
         'Please tell me which library holds the book.',
         'Please reply within 20 working days.']
      )
    end

    it 'gives parts that came to the same outcome one finding between them' do
      place = tree.after([[0, 1], 2, 2])
      expect(place.findings.map { [_1.part, _1.outcome.id] }).to eq(
        [['It is in the catalogue and It is in another library', 'no_reason']]
      )
      expect(place.letter.grounds).to eq('You did not say why this is secret.')
    end

    it 'has no letter when every part looks right' do
      place = tree.after([[0, 1], 0, 0])
      expect(place.findings.sole.outcome.id).to eq('looks_right')
      expect(place.letter).to be_nil
    end

    it 'is nil for ticks the question could not have been given' do
      [[[0, 2]], [[1, 0]], [[0, 0]], [[0]], [[0, 1], 1, 1, 0],
       [[0, 1], [0, 1]]].each do |answers|
        expect(tree.after(answers)).to be_nil, answers.inspect
      end
    end
  end

  describe 'the answers in an address' do
    it 'are positions joined by dots, with ticks joined by dashes' do
      answers = [1, [0, 2], 10]
      expect(described_class.address(answers)).to eq('1.0-2.10')
      expect(described_class.answers('1.0-2.10')).to eq(answers)
      expect(described_class.answers('')).to eq([])
    end

    it 'are nil for anything else' do
      ['x', '1.x', '1..2', '-1', '1-', '100', '1.2 '].each do |address|
        expect(described_class.answers(address)).to be_nil, address
      end
    end
  end

  describe '#letter' do
    it 'finds the wording a run of answers leads to' do
      expect(refusals.letter('cost_scotland:0.1').send_as).to eq('reply')
      expect(refusals.letter('shelf_scotland:0-1.1.1').grounds).
        to include('Regarding It is in another library:')
    end

    it 'is nil for a run the pack does not have, or one not finished' do
      ['cost_scotland:9', 'cost_scotland:0', 'cost_scotland:0.0',
       'cost_scotland', 'cost_scotland:x', 'cost_scotland.no_estimate',
       'nothing:1', '../sections:1', '', nil].each do |point|
        expect(refusals.letter(point)).to be_nil, point.inspect
      end
    end
  end

  describe 'a mistake in a questions file' do
    def tree(questions, results)
      HelpSite::Refusals::Tree.new(
        'broken', 'questions' => questions, 'results' => results
      )
    end

    let(:question) do
      { 'id' => 'first', 'text' => 'Well?',
        'options' => [{ 'label' => 'Yes', 'next' => 'done' }] }
    end
    let(:done) { { 'type' => 'correct', 'heading' => 'Fine' } }

    it 'is an option that leads nowhere' do
      expect { tree([question], {}) }.
        to raise_error(ArgumentError, 'broken: nothing called done')
    end

    it 'is a file with no questions' do
      expect { tree([], 'done' => done) }.
        to raise_error(ArgumentError, 'broken: no questions')
    end

    it 'is a letter that is neither a review nor a reply' do
      letter = { 'send' => 'post', 'grounds' => 'Please look again.' }
      expect { tree([question], 'done' => done.merge('letter' => letter)) }.
        to raise_error(ArgumentError, 'broken: done has a bad letter')
    end

    it 'is an outcome with an unknown type' do
      expect { tree([question], 'done' => done.merge('type' => 'maybe')) }.
        to raise_error(ArgumentError, 'broken: done has bad type maybe')
    end

    describe 'in the options ticked together' do
      def parts(several, leads_to = %w[done done done])
        options = leads_to.map { { 'label' => _1, 'next' => _1 } }
        first = { 'id' => 'first', 'text' => 'Which?', 'several' => several,
                  'options' => options }
        again = { 'id' => 'again', 'text' => 'Which now?', 'several' => [0, 1],
                  'options' => [{ 'label' => 'A', 'next' => 'done' },
                                { 'label' => 'B', 'next' => 'done' }] }
        tree([first, again], 'done' => done)
      end

      it 'is fewer than two, one the question lacks, or a list out of order' do
        [[0], [0, 3], [1, 0], [0, 0], true, %w[0 1]].each do |several|
          expect { parts(several) }.
            to raise_error(ArgumentError, 'broken: first has bad several'),
               several.inspect
        end
      end

      it 'is a part that leads to another question taking several' do
        expect { parts([0, 1], %w[done again done]) }.to raise_error(
          ArgumentError, 'broken: first leads to another several'
        )
      end

      it 'is not one that leads there by an option that is not a part' do
        expect { parts([0, 1], %w[done done again]) }.not_to raise_error
      end
    end
  end

  it 'reads every questions file a reason names' do
    expect(refusals.trees.map(&:id)).
      to eq(%w[cost_scotland unreasonable_scotland shelf_scotland])
  end

  it 'has no reasons without a pack' do
    expect(HelpSite::Content.new(nil).refusals.reasons).to eq([])
  end
end
