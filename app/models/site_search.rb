# Public search at /search across authorities, topics, help answers, published
# documents, and external disclosure-log releases (never private requests or
# user accounts).
class SiteSearch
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
    [authorities, topics, help, documents, releases]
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

  # Includes question keywords alongside titles, summaries, holders, and text.
  def topics
    @topics ||= begin
      found = ranked(Topics::Topic.all) do |topic|
        [[topic.title, topic.summary],
         [*topic.holders.flat_map { [_1.who, _1.what] },
          *topic.questions.flat_map { [_1.text, *_1.keywords] }]]
      end
      group(:topics, found, SHOWN)
    end
  end

  # On a miss, suggest at most two topic pages from the loaded catalogue.
  # Keep partial matches separate from results and never repeat the search.
  def related_topics
    words = Topics::Lookup.words(query) - STOPWORDS
    return group(:topics, [], 2) if words.empty?

    terms = words.map(&:singularize).uniq
    matches = Topics::Topic.all.filter_map do |topic|
      text = Topics::Lookup.words("#{topic.title} #{topic.summary}")
      score = (terms & text.map(&:singularize)).size
      [topic, score] if score.positive?
    end
    matches.sort_by! { |topic, score| [-score, topic.title] }
    group(:topics, matches.first(2).map(&:first), 2)
  end

  # Matches help_find_controller.js filtering so "see all" returns the same set.
  def help
    @help ||= begin
      words = plain(query).split
      found = help_answers.select do |answer|
        text = plain(answer.values_at(:question, :short, :text).join(' '))
        words.all? { text.include?(_1) }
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

  def group(kind, found, shown)
    Group.new(kind: kind, total: found.size, items: found.first(shown))
  end

  # Word-prefix match across all terms; title/summary matches rank first.
  def ranked(items)
    return [] if patterns.empty?

    items.each_with_index.filter_map do |item, index|
      main, rest = yield(item).map { _1.compact.join(' ') }
      next unless patterns.all? { "#{main} #{rest}".match?(_1) }

      [patterns.all? { main.match?(_1) } ? 0 : 1, index, item]
    end.sort.map(&:last)
  end

  # Log and skip if the help pack fails to load rather than breaking /search.
  def help_answers
    return [] unless query? && HelpSite.pack?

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

  # Match each term as typed plus singular/plural variants, skipping short words
  # and stopwords unless nothing else remains.
  def patterns
    @patterns ||= begin
      words = query.downcase.scan(/[[:alnum:]]+/).uniq
      useful = words.select { _1.length > 2 } - STOPWORDS
      useful = words if useful.empty?
      useful.map do |word|
        others = [word.singularize, word.pluralize].select { _1.length > 2 }
        forms = [word, *others].uniq
        /\b(?:#{forms.map { Regexp.escape(_1) }.join('|')})/i
      end
    end
  end
end
