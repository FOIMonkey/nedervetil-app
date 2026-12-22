# Public search at /search across authorities, topics, help answers, published
# documents, and external disclosure-log releases (never private requests or
# user accounts).
class SiteSearch
  INITIALS = /\b[[:alpha:]]\s*&\s*[[:alpha:]]\b/
  SHOWN = 4
  SHOWN_DOCUMENTS = 3
  SHOWN_RELEASES = 5
  STOPWORDS = %w[
    the and for how many much what who whom where when which why with from
    about are was were did does has have can not you your our their this that
    there into any all
  ].freeze

  Group = Struct.new(:kind, :total, :items, :capped, keyword_init: true) do
    def more? = capped || total > items.size
    def count_label = capped ? "#{total}+" : total
  end

  attr_reader :query

  def initialize(query)
    @query = query.to_s.squish.first(200)
  end

  def query? = query.present?

  def groups
    # Promote help above documents only for direct question or citation matches.
    if help.items.first&.fetch(:url) == '/help/refusals' ||
       familiar_search?(help.items.first)
      [help, authorities, topics, documents, releases]
    elsif direct_help_match?
      [authorities, topics, help, documents, releases]
    else
      [authorities, topics, documents, releases, help]
    end
  end

  def found
    # A count can succeed even if the results query is then cancelled.
    groups.select { _1.items.any? }
  end

  # Matches the authority A-Z query so "see all" shows the same count.
  def authorities
    @authorities ||= begin
      bodies = if query?
                 PublicBody.visible.with_query(query, 'all').
                   preload(:translations, :tags).
                   paginate(page: 1, per_page: SHOWN)
               end
      Group.new(kind: :authorities, total: bodies&.total_entries.to_i,
                items: bodies.to_a)
    end
  end

  # Extract a single explicit nation name for topic filtering without dropping
  # it from authority, document, or release searches.
  def topic_nation
    return @topic_nation if defined?(@topic_nation)

    named = Topics::Topic::NATIONS.select do |_, name|
      query.match?(/\b#{Regexp.escape(name)}\b/i)
    end
    @topic_nation = named.one? ? named.keys.first : nil
  end

  # Includes question keywords alongside titles, summaries, holders, and text.
  def topics
    @topics ||= begin
      found = ranked(Topics::Topic.all) do |topic|
        holders = topic.holders
        questions = topic.questions
        if topic_nation
          holders = holders.select { _1.for?(topic_nation) }
          questions = questions.select { _1.useful_for?(topic_nation) }
        end
        [[topic.title_for(topic_nation), topic.summary],
         [matching_route(topic)&.what,
          *holders.map { [_1.who, _1.what].join(' ') },
          *questions.map { [_1.text, *_1.keywords].join(' ') }]]
      end
      group(:topics, found, SHOWN)
    end
  end

  # Return a single unambiguous public service route; never interpolate
  # queries into URLs or match generic link labels.
  def matching_route(topic)
    return if patterns.size < 2

    routes = topic.elsewhere.select do |row|
      row.for?(topic_nation || 'england') && row.to&.key?('url') &&
        patterns.all? { row.what.match?(_1) }
    end
    routes.first if routes.one?
  end

  # Link directly when a query matches one unique topic question; fall back to
  # the topic summary on ambiguous matches.
  def matching_question(topic)
    return if patterns.empty?
    return if Topics::Lookup.words(query).empty? && !query.match?(INITIALS)

    matches = topic.questions.select { question_matches?(_1) }
    return unless matches.map(&:slug).uniq.one?

    return [matches.first, topic_nation] if topic_nation

    Topics::Topic::NATIONS.each_key do |nation|
      question = matches.find { _1.useful_for?(nation) }
      return [question, nation] if question
    end
    nil
  end

  def matching_holder(topic, nation)
    return if patterns.size < 2

    holders = topic.holders.select do |holder|
      holder.for?(nation) && patterns.all? { holder.what.match?(_1) }
    end
    holders.first if holders.one?
  end

  # On a miss, suggest at most two topic pages from the loaded catalogue.
  # Keep partial matches separate from results and never repeat the search.
  def related_topics
    words = Topics::Lookup.words(query) - STOPWORDS
    return group(:topics, [], 2) if words.empty?

    terms = words.map(&:singularize).uniq
    matches = Topics::Topic.all.filter_map do |topic|
      title = topic.title_for(topic_nation)
      text = Topics::Lookup.words("#{title} #{topic.summary}")
      score = (terms & text.map(&:singularize)).size
      [topic, score] if score.positive?
    end
    matches.sort_by! { |topic, score| [-score, topic.title] }
    group(:topics, matches.first(2).map(&:first), 2)
  end

  # Matches help_find_controller.js filtering so "see all" returns the same set.
  def help
    @help ||= begin
      text = help_phrase
      words = text.split
      direct, others = help_answers.partition { familiar_search?(_1) }
      titles, mentions = others.partition do |answer|
        title_match?(answer, words)
      end
      found = direct + titles + mentions.select do |answer|
        body = plain(answer.values_at(:question, :short, :text).join(' '))
        words.all? { body.include?(_1) }
      end
      if HelpSite::REFUSAL_QUERY.match?(text)
        checker = HelpSite.refusal_result
        found.unshift(checker) if checker
      end
      group(:help, found, SHOWN)
    end
  end

  # Only load the displayed slice of documents; total still reflects all hits.
  def documents_search
    @documents_search ||=
      Disclosures::Search.new({ q: query }, SHOWN_DOCUMENTS)
  end

  def documents
    @documents ||=
      if query?
        Group.new(kind: :documents, total: documents_search.total,
                  items: documents_search.results,
                  capped: documents_search.total_capped?)
      else
        group(:documents, [], SHOWN_DOCUMENTS)
      end
  end

  def releases_search
    @releases_search ||=
      AuthorityGroups::ReleaseSearch.new({ q: query }, SHOWN_RELEASES)
  end

  def releases
    @releases ||=
      if query?
        Group.new(kind: :releases, total: releases_search.total,
                  items: releases_search.results)
      else
        group(:releases, [], SHOWN_RELEASES)
      end
  end

  private

  def question_matches?(question)
    return false if topic_nation && !question.useful_for?(topic_nation)

    text = [question.text, *question.keywords].join(' ')
    patterns.all? { text.match?(_1) }
  end

  def group(kind, found, shown)
    Group.new(kind: kind, total: found.size, items: found.first(shown))
  end

  # Word-prefix match across all terms; title/summary matches rank first.
  def ranked(items)
    return [] if patterns.empty?

    items.each_with_index.filter_map do |item, index|
      heading, rows = yield(item)
      main = heading.compact.join(' ')
      # Require remaining terms to match within a single entry rather than
      # across unrelated questions or routes.
      rest = patterns.reject { main.match?(_1) }
      next unless rest.empty? || rows.compact.any? { |row|
        rest.all? { row.match?(_1) }
      }

      [rest.empty? ? 0 : 1, index, item]
    end.sort.map(&:last)
  end

  def help_phrase
    @help_phrase ||= plain(query).delete_suffix('?').strip
  end

  # Match whole help-pack search phrases rather than substrings.
  def familiar_search?(answer)
    return false unless answer && answer[:searches]

    answer[:searches].any? { plain(_1) == help_phrase }
  end

  def direct_help_match?
    first = help.items.first
    first && title_match?(first, help_phrase.split)
  end

  def title_match?(answer, words)
    title = plain(answer[:question])
    words.all? { title.include?(_1) }
  end

  # Log and skip if the help pack fails to load rather than breaking /search.
  def help_answers
    return [] unless help_phrase.present? && HelpSite.pack?

    HelpSite.content.search_index
  rescue StandardError => e
    Rails.logger.error("SiteSearch: help pack unreadable: #{e.class}: " \
                       "#{e.message}")
    []
  end

  # Normalise curly apostrophes in help copy to match straight keyboard input.
  def plain(text)
    text.to_s.downcase.tr("\u2018\u2019", "''")
  end

  # Keep ampersand terms (A&E) and numbers (section 12); require full-word
  # matches for 3-character terms.
  def patterns
    @patterns ||= begin
      words = query.downcase.scan(/#{INITIALS}|[[:alnum:]]+/).uniq
      useful = words.select { _1.length > 2 || _1.match?(/\A\d\d\z/) }
      useful -= STOPWORDS
      # A nation alone should never make every topic a result.
      if topic_nation
        rest = useful - topic_nation.split('_')
        useful = rest unless rest.empty?
      end
      useful = words if useful.empty?
      useful.map do |word|
        next /\b#{word.first}\s*&\s*#{word.last}\b/i if word.match?(INITIALS)

        others = [word.singularize, word.pluralize].select { _1.length > 2 }
        forms = [word, *others].uniq.map { Regexp.escape(_1) }
        ending = word.size <= 3 ? /\b/ : //
        /\b(?:#{forms.join('|')})#{ending}/i
      end
    end
  end
end
