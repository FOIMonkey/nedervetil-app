require 'concurrent/map'
require 'yaml'

module HelpSite
  # The refusal checker at /help/refusals. For each reason a public body can
  # give for refusing a request, a visitor answers a few questions about its
  # letter, and the questions end at the first thing it got wrong. Where a
  # letter gives several parts of one reason, each part is followed to its
  # own end and the outcomes are shown together.
  #
  # A theme's help pack holds the content (doc/FORK.md describes it): the
  # reasons in refusal_reasons.yml, and the questions for one reason under one
  # law in refusals/<id>.yml. HelpRefusalsController shows it.
  class Refusals
    # The laws a public body answers under, as Deadlines names them, by where
    # the body is.
    LAWS = { 'scotland' => %w[foisa eisr], 'uk' => %w[foi eir] }.freeze

    # The key in refusal_reasons.yml that holds a reason's section or
    # regulation number under each law.
    NUMBER_KEYS = { 'foi' => 'uk', 'foisa' => 'scotland',
                    'eir' => 'uk_eir', 'eisr' => 'scotland_eir' }.freeze

    KINDS = %w[challenge clarify correct].freeze

    ID = /\A[a-z0-9_]+\z/

    # One answer in an address: the position of the option chosen, or the
    # positions ticked joined by dashes.
    ANSWER = /\A\d{1,2}(-\d{1,2})*\z/

    # The answers so far, as an address carries them: "1.0-2.1" is option 1,
    # then options 0 and 2 ticked together, then option 1.
    def self.address(answers)
      answers.map { Array(_1).join('-') }.join('.')
    end

    # The answers an address carries, or nil when it isn't a run of answers.
    def self.answers(address)
      given = address.to_s.split('.')
      return unless given.all? { _1.match?(ANSWER) }

      given.map do |answer|
        positions = answer.split('-').map(&:to_i)
        positions.one? ? positions.first : positions
      end
    end

    # One reason, as a visitor would say it: "It would cost too much".
    # `numbers` and `trees` are keyed by law; `trees` names the questions file.
    Reason = Struct.new(:slug, :name, :means, :group, :numbers, :trees,
                        :common, :keywords, :search_terms,
                        keyword_init: true) do
      # The laws, of those that apply where the body is, that have this
      # reason: it has a number or questions there.
      def laws_in(where)
        LAWS.fetch(where).select { numbers[_1] || trees[_1] }
      end

      def search_terms_in(where)
        LAWS.fetch(where).flat_map { Array(search_terms[_1]) }
      end
    end

    attr_reader :reasons

    # `rows` is refusal_reasons.yml as read; `folder` holds the questions.
    # Only a reason with a `slug` has a page.
    def initialize(rows, folder)
      @folder = folder
      @reasons = rows.flat_map do |group|
        group['reasons'].select { _1['slug'] }.
          map { reason_from(_1, group['group']) }
      end.freeze
      @trees = Concurrent::Map.new
    end

    def reason(slug) = reasons.find { _1.slug == slug }

    # The reasons a body there can give, under the pack's group titles.
    def groups(where)
      reasons.reject { _1.laws_in(where).empty? }.group_by(&:group)
    end

    # High-frequency reasons marked `common: true` for quick access above the
    # full grouped list.
    def common(where)
      reasons.select { _1.common && _1.laws_in(where).any? }
    end

    # Whether any reason has questions for a body there. A pack may cover
    # one part of the UK before the other.
    def written?(where)
      reasons.any? { |reason| LAWS.fetch(where).any? { reason.trees[_1] } }
    end

    # The questions for a reason under a law, or nil when none are written.
    def questions(reason, law)
      id = reason.trees[law]
      tree(id) if id
    end

    # The letter wording a finished run of answers offers. A link from the
    # checker names the run as "<questions file>:<answers>", so the wording is
    # always the pack's own. Nil for a run the pack doesn't have, or one that
    # hasn't reached its end.
    def letter(point)
      id, address = point.to_s.split(':', 2)
      return unless reasons.any? { _1.trees.value?(id) }

      answers = self.class.answers(address)
      answers && tree(id).after(answers)&.letter
    end

    # Every questions file a reason names, read and checked: for a spec.
    def trees = reasons.flat_map { _1.trees.values }.uniq.map { tree(_1) }

    private

    def reason_from(row, group)
      terms = (row['search_terms'] || {}).slice(*NUMBER_KEYS.keys).
                transform_values { Array(_1).map(&:to_s) }
      Reason.new(
        slug: row['slug'], name: row['name'], means: row['means'], group: group,
        numbers: NUMBER_KEYS.transform_values { number(row[_1]) }.compact,
        trees: (row['check'] || {}).slice(*NUMBER_KEYS.keys),
        common: row['common'] == true,
        keywords: Array(row['keywords']).map(&:to_s),
        search_terms: terms
      )
    end

    # The pack writes None where a law has no such reason.
    def number(value)
      value.to_s unless value.nil? || value.to_s == 'None'
    end

    def tree(id)
      raise ArgumentError, "Bad questions file name: #{id}" unless id.match?(ID)

      @trees.compute_if_absent(id) do
        Tree.new(id, YAML.safe_load_file(File.join(@folder, "#{id}.yml")))
      end
    end

    # The questions for one reason under one law. Each option of a question
    # leads to another question or to an outcome, and an outcome ends the run.
    class Tree
      # `several` lists the options a visitor may tick together, by position,
      # on a question a letter can fit more than one answer to ("Which parts
      # of section 33 did they give?"). It is empty for any other question.
      Question = Struct.new(:id, :text, :help, :several, :options,
                            keyword_init: true)
      Option = Struct.new(:label, :leads_to, keyword_init: true)

      # What the answers add up to. `kind` is the pack's: `challenge`,
      # `clarify`, or `correct`.
      Outcome = Struct.new(:id, :kind, :heading, :explanation, :next_steps,
                           :letter, keyword_init: true)

      # Wording for the visitor to send. `send_as` is `review` for a request
      # to look again and `reply` for an ordinary reply; `opening` says which
      # request the letter is about, and `grounds` is the rest.
      Letter = Struct.new(:send_as, :opening, :grounds, keyword_init: true)

      # One question already answered, with the answers array before it so the
      # visitor can jump straight back to change it, and the raw choice so a
      # multi-part question can restore its ticks when going back.
      Step = Struct.new(:question, :answer, :before, :part, :choice,
                        keyword_init: true)

      # The outcome a ticked part came to. `parts` holds that option's label,
      # or several labels when more than one part came to the same outcome,
      # and is empty when nothing was ticked together.
      Finding = Struct.new(:parts, :outcome) do
        def part = parts.to_sentence.presence
      end

      # Where a run of answers has got to. While there is a `question` to
      # ask, `part` says which ticked part it is about, as [number, of how
      # many, label]. At the end `findings` holds each outcome reached: one
      # for a plain run, and one when every part came to the same. `trail`
      # records every answer given so far.
      Place = Struct.new(:question, :part, :findings, :trail,
                         keyword_init: true) do
        # One letter for everything found. A single finding's letter is sent
        # as the pack wrote it. When several parts were checked and reached
        # different outcomes, even a single letter names the part it addresses
        # so the requester does not challenge a part they accepted. Several
        # letters are joined under one opening, and go as a review when any of
        # them is one.
        def letter
          found = findings.select { _1.outcome.letter }
          return if found.empty?
          return found.first.outcome.letter if findings.one?

          letters = found.map { _1.outcome.letter }
          lead = letters.find { _1.send_as == 'review' } || letters.first
          grounds = found.one? ? for_one_part(found.first) : joined(found)
          Letter.new(send_as: lead.send_as, opening: lead.opening,
                     grounds: grounds)
        end

        private

        def for_one_part(finding)
          [PlainTextTranslation._('Regarding {{part}}:', part: finding.part),
           finding.outcome.letter.grounds].join("\n\n")
        end

        def joined(found)
          sections = found.flat_map do |finding|
            [PlainTextTranslation._('Regarding {{part}}:', part: finding.part),
             finding.outcome.letter.grounds]
          end
          [PlainTextTranslation._('Your response raised more than one point, ' \
                                  'so I have addressed each below.'),
           *sections].join("\n\n")
        end
      end

      attr_reader :id, :questions

      def initialize(id, data)
        @id = id
        @questions = data.fetch('questions').map { question_from(_1) }
        @outcomes = data.fetch('results').to_h do |key, row|
          [key, outcome_from(key, row)]
        end
        @steps = @questions.to_h { [_1.id, _1] }.merge(@outcomes)
        check!
      end

      def outcome(id) = @outcomes[id]

      # Where a run of answers leads, from the first question: a Place, or
      # nil for answers this tree can't have been given. An answer is the
      # position of the option chosen. On a question that takes several it
      # may be the positions ticked: each of those parts is then followed to
      # its own outcome, one after another, by the answers that come next.
      def after(answers)
        step = questions.first
        parts = []
        found = []
        trail = []
        answers.each_with_index do |answer, index|
          return nil unless step.is_a?(Question)

          step, parts, entry = advance(step, answer, parts, found,
                                       answers[0...index])
          return nil unless step

          trail << entry
          step = collect_outcomes(step, parts, found)
        end
        place(step, parts, found, trail)
      end

      private

      def advance(step, answer, parts, found, before)
        if answer.is_a?(Array)
          return nil unless parts.empty? && ticked?(step, answer)

          picked = step.options.values_at(*answer)
          entry = Step.new(question: step,
                           answer: picked.map(&:label).to_sentence,
                           before: before, part: nil, choice: answer)
          [@steps.fetch(picked.first.leads_to), picked, entry]
        else
          option = step.options[answer] or return nil
          entry = Step.new(question: step, answer: option.label,
                           before: before, part: parts[found.size]&.label,
                           choice: answer)
          [@steps.fetch(option.leads_to), parts, entry]
        end
      end

      # A part that has reached its outcome hands on to the next.
      def collect_outcomes(step, parts, found)
        while parts.any? && step.is_a?(Outcome)
          found << Finding.new([parts[found.size].label], step)
          break if found.size == parts.size

          step = @steps.fetch(parts[found.size].leads_to)
        end
        step
      end

      def place(step, parts, found, trail)
        if step.is_a?(Question)
          part = parts[found.size]
          Place.new(question: step, findings: [], trail: trail,
                    part: part && [found.size + 1, parts.size, part.label])
        elsif parts.any?
          Place.new(findings: together(found), trail: trail)
        else
          Place.new(findings: [Finding.new([], step)], trail: trail)
        end
      end

      # Parts that came to the same outcome share one finding, so that it is
      # shown, and said in the letter, once.
      def together(found)
        found.group_by(&:outcome).map do |outcome, same|
          Finding.new(same.flat_map(&:parts), outcome)
        end
      end

      # Two or more of the options the question lets a visitor tick together,
      # each once and in order.
      def ticked?(question, positions)
        positions.size > 1 && positions == positions.uniq.sort &&
          (positions - question.several).empty?
      end

      def question_from(row)
        Question.new(
          id: row.fetch('id'), text: row.fetch('text'), help: row['help'],
          several: Array(row['several']),
          options: row.fetch('options').map do |option|
            Option.new(label: option.fetch('label'),
                       leads_to: option.fetch('next'))
          end
        )
      end

      def outcome_from(key, row)
        letter = row['letter']
        Outcome.new(
          id: key, kind: row.fetch('type'), heading: row.fetch('heading'),
          explanation: row['explanation'], next_steps: row['next_steps'],
          letter: letter && Letter.new(send_as: letter.fetch('send'),
                                       opening: letter['opening'],
                                       grounds: letter.fetch('grounds'))
        )
      end

      # A mistake in the file is found when the file is read, not when a
      # visitor reaches it.
      def check!
        raise ArgumentError, "#{id}: no questions" if questions.empty?

        questions.flat_map(&:options).each do |option|
          next if @steps.key?(option.leads_to)

          raise ArgumentError, "#{id}: nothing called #{option.leads_to}"
        end
        @outcomes.each_value do |outcome|
          unless KINDS.include?(outcome.kind)
            raise ArgumentError,
                  "#{id}: #{outcome.id} has bad type #{outcome.kind}"
          end
          next if !outcome.letter ||
                  %w[review reply].include?(outcome.letter.send_as)

          raise ArgumentError, "#{id}: #{outcome.id} has a bad letter"
        end
        questions.select { _1.several.any? }.each { check_several!(_1) }
      end

      # The options ticked together must be two or more of the question's
      # own, and no part may lead to another question that takes several:
      # parts are followed one at a time.
      def check_several!(question)
        several = question.several
        own = (0...question.options.size)
        unless several.size > 1 && several == several.uniq.sort &&
               several.all? { _1.is_a?(Integer) && own.cover?(_1) }
          raise ArgumentError, "#{id}: #{question.id} has bad several"
        end

        parts = question.options.values_at(*several)
        return unless beyond(parts).any? { _1.several.any? }

        raise ArgumentError, "#{id}: #{question.id} leads to another several"
      end

      # Every question that can follow these options.
      def beyond(options, seen = [])
        options.each do |option|
          step = @steps.fetch(option.leads_to)
          next unless step.is_a?(Question) && seen.exclude?(step)

          seen << step
          beyond(step.options, seen)
        end
        seen
      end
    end
  end
end
