module Disclosures
  # Full-text document search backed by disclosure_search_entries.
  class Search
    PER_PAGE = 20
    HITS_PER_DOCUMENT = 3
    START_MARK = "\u0002".freeze
    STOP_MARK = "\u0003".freeze
    HEADLINE = %(StartSel="#{START_MARK}", StopSel="#{STOP_MARK}", ) \
               'MaxWords=28, MinWords=12, ' +
               %(MaxFragments=2, FragmentDelimiter=" … ")
    FILTERS = %i[kind topic group sector body year file_type].freeze
    FILTER_TITLES = {
      kind: N_('Type'), topic: N_('Topic'), group: N_('Place or type'),
      sector: N_('Sector'), body: N_('Authority'), year: N_('Year'),
      file_type: N_('Format')
    }.freeze
    SIDE_FACETS = %i[topic group body year].freeze
    GROUP_HEADINGS = %w[place type].freeze
    SORTS = %w[released date].freeze
    FACET_LIMIT = 30
    BODY_FACET_LIMIT = 15
    # Fall back to title/description ranking above this match count to avoid
    # detoasting full_tsv across the corpus.
    FULL_RANK_LIMIT = 5_000
    # Cap candidate checks for broad quoted phrases before falling back to an
    # exact scan.
    PHRASE_CANDIDATES = 2_000
    CATALOGUE_SECONDS = 3
    TIMEOUT = "#{CATALOGUE_SECONDS}s".freeze
    # Strip phrase position operators (<N>, <->) for an index-only candidate
    # query.
    ALL_WORDS = "regexp_replace(websearch_to_tsquery('english', ?)::text, " \
                "'<(-|[0-9]+)>', '&', 'g')::tsquery".freeze
    DATE_SQL = 'COALESCE(disclosure_documents.document_date, ' \
               'disclosure_documents.released_on)'.freeze
    RELEASED_SQL = 'COALESCE(disclosure_documents.released_on, ' \
                   'disclosure_documents.document_date)'.freeze

    COLUMN_COUNTS = {
      'total' => nil, 'kind' => 'kind', 'file_type' => 'format',
      'year' => 'year', 'body' => 'public_body_id'
    }.freeze

    UNSET_LEFT_OUT = %w[year body].freeze

    Hit = Struct.new(:number, :label, :kind, :snippet, keyword_init: true) do
      def anchor
        kind == 'sheet' ? "sheet-#{number}" : "page-#{number}"
      end
    end

    Group = Struct.new(:batch, :documents) do
      def batch?
        batch.present? && documents.size > 1
      end

      def several?
        documents.size > 1
      end

      def authorities
        documents.map(&:public_body_id).uniq.size
      end
    end

    attr_reader :query, :filters, :page, :sort, :per_page

    # Optional per_page override for callers showing a subset (e.g. SiteSearch).
    def initialize(params, per_page = PER_PAGE)
      @per_page = per_page
      params = params.to_h.with_indifferent_access
      @query = params[:q].to_s.strip.first(200)
      @filters = filters_from(params)
      @filters.delete(:kind) unless KINDS.include?(@filters[:kind])
      unless Document::FORMATS.include?(@filters[:file_type])
        @filters.delete(:file_type)
      end
      @filters.delete(:year) unless @filters[:year].to_s.match?(/\A\d{4}\z/)
      @filters.delete(:topic) if @filters[:topic] && !topic
      if @filters[:group] && !nation?(@filters[:group]) &&
         !group_titles.key?(@filters[:group])
        @filters.delete(:group)
      end
      @page = params[:page].to_i.clamp(1, 10_000)
      @sort = SORTS.include?(params[:sort]) ? params[:sort] : SORTS.first
    end

    def query?
      query.present?
    end

    def filtered?
      query? || filters.any?
    end

    # For a word search, spend one budget on the ordered page first and
    # then its filter counts. A slow count must not discard a usable page.
    def prepare_catalogue
      return unless query? && !phrase?

      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) +
                  CATALOGUE_SECONDS
      entries
      counts unless timed_out?
    end

    def total
      @total ||= if phrase_capped?
                   capped_total
                 elsif @counts
                   counts.fetch('total', [[nil, 0]]).sum { |_, count| count }
                 else
                   searching { scope.count } || 0
                 end
    end

    def total_capped?
      phrase_capped? && capped_ids.size > page * per_page
    end

    def too_broad?
      total
      entries
      timed_out?
    end

    # Inspect work already done, without forcing a count for a metadata feed.
    def timed_out?
      @too_broad == true
    end

    def groups
      @groups ||= begin
        documents = documents_for_page do |relation|
          relation.preload(:thumbnail_attachment, :foi_attachment)
        end
        ActiveRecord::Associations::Preloader.new(
          records: documents, associations: { public_body: :translations },
          available_records: Array(@body)
        ).call
        release_sets(documents).flat_map do |same|
          if same.map(&:public_body_id).uniq.size > 1
            [Group.new(nil, same)]
          else
            same.map { |document| Group.new(nil, [document]) }
          end
        end
      end
    end

    # Atom follows the displayed order but needs no previews or authorities.
    def feed_results
      release_sets(documents_for_page).flatten(1)
    end

    def sheet_previews
      @sheet_previews ||= self.class.sheet_previews(results)
    end

    def self.sheet_previews(documents)
      ids = documents.filter_map do |doc|
        doc.id if %w[csv spreadsheet].include?(doc.format) &&
                  !doc.thumbnail.attached?
      end
      return {} if ids.empty?

      Page.where(document_id: ids, number: 1, kind: 'sheet').
        pluck(:document_id, Arel.sql('left(text, 4000)')).to_h
    end

    def results
      groups.flat_map(&:documents)
    end

    def metadata_results
      @metadata_results ||= documents_for_page do |relation|
        relation.preload(public_body: :translations)
      end
    end

    def pages
      return @more_results ? page + 1 : page if timed_out?
      return page + 1 if total_capped?

      (total.to_f / per_page).ceil
    end

    def hits
      return {} if timed_out? || !query? || results.empty?

      @hits ||= self.class.page_hits(
        Document.listed.where(id: results.map(&:id)).
          select('disclosure_documents.id'),
        "websearch_to_tsquery('english', :q)", query,
        limit: HITS_PER_DOCUMENT
      )
    end

    def self.page_hits(documents, tsquery, query, limit:)
      sql = <<~SQL.squish
        SELECT document_id, number, label, kind, left(body, 300) AS head,
               right(body, 300) AS tail,
               ts_headline('english', body, #{tsquery}, :headline) AS snippet
        FROM (
          SELECT p.document_id, p.number, p.label, p.kind,
                 regexp_replace(left(p.text, 50000), '(\\t| {2,})+', ' · ', 'g')
                   AS body,
                 row_number() OVER (
                   PARTITION BY p.document_id
                   ORDER BY ts_rank(p.search_vector, #{tsquery}) DESC, p.number
                 ) AS position
          FROM disclosure_pages p
          WHERE p.document_id IN (#{documents.to_sql})
            AND p.search_vector @@ #{tsquery}
        ) ranked WHERE position <= :limit ORDER BY document_id, position
      SQL
      rows = Page.connection.select_all(
        Page.sanitize_sql_array(
          [sql, { q: query, headline: HEADLINE, limit: limit }]
        )
      )
      hits = Hash.new { |hash, key| hash[key] = [] }
      rows.each_with_object(hits) do |row, by_document|
        snippet = highlight(clipped(row['snippet'], row['head'], row['tail']))
        by_document[row['document_id']] << Hit.new(
          number: row['number'], label: row['label'], kind: row['kind'],
          snippet: snippet
        )
      end
    end

    def self.clipped(snippet, head, tail)
      plain = snippet.to_s.delete(START_MARK + STOP_MARK).squish
      return snippet if plain.empty?

      before = head.to_s.squish.start_with?(plain.first(30)) ? '' : '… '
      after = tail.to_s.squish.end_with?(plain.last(30)) ? '' : ' …'
      "#{before}#{snippet.to_s.strip}#{after}"
    end

    def self.highlight(snippet)
      # rubocop:disable Rails/OutputSafety -- the snippet is escaped first; only the search's own marks become <mark> tags
      ERB::Util.html_escape(snippet.to_s).to_str.
        gsub(START_MARK, '<mark>').gsub(STOP_MARK, '</mark>').html_safe
      # rubocop:enable Rails/OutputSafety
    end

    def facets
      FILTERS.index_with { |key| facet(key) }
    end

    def facet(key)
      @facets ||= {}
      @facets[key] ||=
        case key
        when :kind then kind_counts
        when :topic then topic_counts
        when :group then group_counts
        when :sector then sector_counts
        when :body then body_counts
        when :year then year_counts
        when :file_type then file_type_counts
        else []
        end
    end

    def kind_total
      facet(:kind).sum { |_, _, count| count }
    end

    def label_for(key, value)
      entry = facet(key).find { |candidate, _, _| candidate.to_s == value.to_s }
      return entry[1] if entry
      return topic.title if key == :topic && topic
      return group_titles[value] if key == :group && group_titles[value]
      return _(Topics::Topic::NATIONS[value]) if key == :group && nation?(value)
      # A disclosure log can match even when no hosted file has this body.
      return PublicBody.listed_name(value) if key == :body

      value
    end

    def title_for(key)
      _(FILTER_TITLES.fetch(key))
    end

    def shown_facets
      SIDE_FACETS.filter_map do |key|
        values = facet(key)
        if values.any?
          [key, values.first(key == :body ? BODY_FACET_LIMIT : FACET_LIMIT)]
        end
      end
    end

    private

    def filters_from(params)
      # Accept a preloaded PublicBody while keeping the filter value a url_name.
      if params[:body].is_a?(PublicBody)
        @body = params[:body]
        params[:body] = @body.url_name
      end
      FILTERS.index_with { |key| params[key].to_s.strip.presence }.compact
    end

    def entries
      @entries ||= page_ids.map { |id| [[id, nil]] }
    end

    def page_ids
      return [] if timed_out?

      offset = (page - 1) * per_page
      if phrase_capped?
        capped_ids[offset, per_page] || []
      else
        searching do
          relation = ordered(scope)
          next if timed_out?

          limit = @deadline ? per_page + 1 : per_page
          ids = relation.limit(limit).offset(offset).pluck(:document_id)
          @more_results = ids.size > per_page
          ids.first(per_page)
        end || []
      end
    end

    def documents_for_page
      ids = entries.flatten(1).map(&:first)
      documents = Document.listed.where(id: ids)
      documents = yield(documents) if block_given?
      documents.index_by(&:id).values_at(*ids).compact
    end

    def scope(except: nil, match: match_sql)
      relation = SearchEntry.all
      relation = relation.where(match) if match
      filters.each do |key, value|
        relation = relation.where(filter_sql(key, value)) unless key == except
      end
      relation
    end

    # Run in a savepoint with a 3s timeout; disable seqscan on word queries so
    # Postgres uses the GIN index instead of detoasting full_tsv.
    def searching
      # A cancelled count must not trigger a second expensive result query.
      return if timed_out?

      timeout = TIMEOUT
      if @deadline
        left = @deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if left < 0.001
          @too_broad = true
          return
        end
        timeout = "#{(left * 1000).floor}ms"
      end

      SearchEntry.transaction(requires_new: true) do
        connection = SearchEntry.connection
        connection.execute("SET LOCAL statement_timeout = '#{timeout}'")
        connection.execute('SET LOCAL enable_seqscan = off') if query?
        yield
      end
    rescue ActiveRecord::QueryCanceled
      @too_broad = true
      nil
    end

    def filter_sql(key, value)
      column = ->(name) { "disclosure_search_entries.#{name}" }
      sql = case key
            when :kind then ["#{column[:kind]} = ?", value]
            when :file_type then ["#{column[:format]} = ?", value]
            when :year then ["EXTRACT(YEAR FROM #{column[:date_sort]}) = ?",
                             value.to_i]
            when :body
              @body ||= PublicBody.find_by_url_name(value)
              ["#{column[:public_body_id]} = ?", @body&.id || 0]
            when :topic
              ["#{column[:document_id]} IN (SELECT document_id " \
               'FROM disclosure_topic_matches WHERE topic = ?)', topic.slug]
            when :sector, :group
              [<<~SQL.squish, filter_tags(key, value)]
                EXISTS (SELECT 1 FROM has_tag_string_tags sector_tags
                        WHERE sector_tags.model_type = 'PublicBody'
                          AND sector_tags.model_id = #{column[:public_body_id]}
                          AND sector_tags.name IN (?))
              SQL
            end
      SearchEntry.sanitize_sql_array(sql)
    end

    def filter_tags(key, value)
      if key == :group && nation?(value)
        Topics::Holds.nation_tags(value)
      else
        [value]
      end
    end

    def nation?(value)
      value != 'england' && Topics::Topic::NATIONS.key?(value)
    end

    def match_sql(tsquery = "websearch_to_tsquery('english', ?)")
      return unless query?

      if negation_only?
        excluded = query.scan(/(?<!\S)-("[^"]*"|\S+)/).flatten.join(' or ')
        SearchEntry.sanitize_sql_array([<<~SQL.squish, excluded])
          disclosure_search_entries.document_id NOT IN (
            SELECT document_id FROM disclosure_search_entries
            WHERE full_tsv @@ websearch_to_tsquery('english', ?))
        SQL
      else
        SearchEntry.sanitize_sql_array(
          ["disclosure_search_entries.full_tsv @@ #{tsquery}", query]
        )
      end
    end

    def parsed
      @parsed ||= SearchEntry.connection.select_rows(
        SearchEntry.sanitize_sql_array([<<~SQL.squish, query])
          SELECT parsed::text, querytree(parsed)
          FROM websearch_to_tsquery('english', ?) parsed
        SQL
      ).first
    end

    # querytree() returns 'T' for both exclusion-only queries (-word) and empty
    # stopword queries ("the"), so also require '!' in the parsed tsquery.
    def negation_only?
      parsed.first.include?('!') && parsed.last == 'T' &&
        !query.match?(/(?<!\S)or(?!\S)/i)
    end

    def phrase?
      query? && parsed.first.include?('<')
    end

    def phrase_capped?
      return @phrase_capped if defined?(@phrase_capped)

      @phrase_capped = phrase? && !parsed.first.include?('!') &&
                       candidate_count > PHRASE_CANDIDATES
    end

    def candidate_count
      searching do
        scope(match: match_sql(ALL_WORDS)).limit(PHRASE_CANDIDATES + 1).count
      end || 0
    end

    # Check up to PHRASE_CANDIDATES first; run one exact fallback if fewer than
    # a page match.
    def capped_ids
      @capped_ids ||= begin
        wanted = (page * per_page) + 1
        ids = searching { bounded_ids(wanted) } || []
        if ids.size < wanted && !@too_broad
          ids = searching do
            ordered(scope).limit(wanted).pluck(:document_id)
          end || []
        end
        ids
      end
    end

    def bounded_ids(wanted)
      candidates = ordered(scope(match: match_sql(ALL_WORDS))).
        limit(PHRASE_CANDIDATES).
        select(:document_id,
               Arel.sql("row_number() OVER (ORDER BY #{order_sql}) " \
                        'AS position'))
      phrase = SearchEntry.sanitize_sql_array([<<~SQL.squish, query])
        (SELECT checked.full_tsv @@ websearch_to_tsquery('english', ?)
         FROM disclosure_search_entries checked
         WHERE checked.document_id = candidates.document_id)
      SQL
      SearchEntry.from(candidates, :candidates).where(phrase).
        order('candidates.position').limit(wanted).
        pluck('candidates.document_id')
    end

    def capped_total
      ids = capped_ids
      ids.size > page * per_page ? page * per_page : ids.size
    end

    def ordered(relation)
      relation.reorder(Arel.sql(order_sql))
    end

    def order_sql
      unless query?
        date = sort == 'date' ? 'date_sort' : 'released_sort'
        return "disclosure_search_entries.#{date} DESC NULLS LAST, " \
               'disclosure_search_entries.published_at DESC, ' \
               'disclosure_search_entries.document_id DESC'
      end

      tsquery = SearchEntry.sanitize_sql_array(
        ["websearch_to_tsquery('english', ?)", query]
      )
      rank = "ts_rank(#{ranking_vector}, #{tsquery})"
      "#{rank} DESC, disclosure_search_entries.date_sort DESC NULLS LAST, " \
        'disclosure_search_entries.document_id DESC'
    end

    def ranking_vector
      return 'disclosure_search_entries.head_tsv' if phrase_capped?

      if @deadline
        # An uncorrelated existence check only needs the first 5,001 matches.
        # Keep the ranking threshold without computing every facet up front.
        probe = scope.select('1').offset(FULL_RANK_LIMIT).limit(1)
        return "CASE WHEN EXISTS (#{probe.to_sql}) " \
               'THEN disclosure_search_entries.head_tsv ' \
               'ELSE disclosure_search_entries.full_tsv END'
      end
      if total > FULL_RANK_LIMIT
        'disclosure_search_entries.head_tsv'
      else
        'disclosure_search_entries.full_tsv'
      end
    end

    def counts
      @counts ||= begin
        match = if phrase_capped?
                  SearchEntry.sanitize_sql_array(
                    ['disclosure_search_entries.document_id IN (?)',
                     capped_ids.presence || [0]]
                  )
                else
                  match_sql
                end
        sql = counts_sql(match)
        rows = searching { SearchEntry.connection.select_rows(sql) }
        grouped = Hash.new { |hash, key| hash[key] = [] }
        (rows || []).each_with_object(grouped) do |(keys, value, count), all|
          keys.split(',').each do |key|
            next if value.nil? && UNSET_LEFT_OUT.include?(key)

            all[key] << [value, count.to_i]
          end
        end
      end
    end

    # Compute all facet counts and total in one pass over matched entries,
    # excluding each facet's own filter.
    def counts_sql(match)
      conditions = filters.to_h do |key, value|
        [key.to_s, filter_sql(key, value)]
      end
      flags = conditions.map { |key, sql| ", (#{sql}) AS #{key}_kept" }.join
      keys = COLUMN_COUNTS.keys + %w[topic group sector]
      passes = keys.group_by { |key| kept_sql(conditions.keys - [key]) }.
               each_with_index.map do |(where, shared), index|
                 count_passes(where, shared, "counts_#{index}")
               end
      <<~SQL.squish
        WITH matched AS MATERIALIZED (
          SELECT document_id, public_body_id, kind, format,
                 EXTRACT(YEAR FROM date_sort)::int AS year #{flags}
          FROM disclosure_search_entries WHERE #{match || 'TRUE'}
        )
        #{passes.flat_map(&:first).map { |sql| ", #{sql}" }.join}
        #{passes.flat_map(&:last).join(' UNION ALL ')}
      SQL
    end

    def kept_sql(keys)
      keys.empty? ? 'TRUE' : keys.map { |key| "#{key}_kept" }.join(' AND ')
    end

    def count_passes(where, keys, name)
      tags = keys & %w[group sector]
      columns = COLUMN_COUNTS.slice(*keys)
      by_body = columns.key?('body') ? 'body' : 'by_body'
      grouped = columns.merge(by_body => 'public_body_id') if tags.any?
      grouped ||= columns
      named = []
      rows = []
      if grouped.any?
        named << column_counts_sql(name, where, grouped)
        rows << "SELECT * FROM #{name} WHERE facet <> 'by_body'" if columns.any?
      end
      rows << topic_counts_sql(where) if keys.include?('topic')
      rows << tag_counts_sql(tags.join(','), name, by_body) if tags.any?
      [named, rows]
    end

    def column_counts_sql(name, where, columns)
      whens = columns.filter_map do |key, column|
        "WHEN GROUPING(#{column}) = 0 THEN '#{key}'" if column
      end
      label = "'total'"
      label = "CASE #{whens.join(' ')} ELSE 'total' END" if whens.any?
      values = columns.values.compact.uniq.map { |column| "#{column}::text" }
      sets = columns.values.map { |column| "(#{column})" }.join(', ')
      <<~SQL.squish
        #{name} AS (
          SELECT #{label} AS facet,
                 COALESCE(#{(values + ['NULL']).join(', ')}) AS value,
                 count(*) AS documents
          FROM matched WHERE #{where} GROUP BY GROUPING SETS (#{sets})
        )
      SQL
    end

    def topic_counts_sql(where)
      <<~SQL.squish
        SELECT 'topic', topic_matches.topic, count(*) FROM matched
        JOIN disclosure_topic_matches topic_matches
          ON topic_matches.document_id = matched.document_id
        WHERE #{where} GROUP BY topic_matches.topic
      SQL
    end

    # Derive tag counts from per-authority counts; DISTINCT avoids
    # double-counting repeated tag names on the same authority.
    def tag_counts_sql(keys, name, by_body)
      SearchEntry.sanitize_sql_array([<<~SQL.squish, keys, by_body])
        SELECT ?, tags.name, sum(by_body.documents)::bigint
        FROM #{name} by_body
        JOIN (SELECT DISTINCT model_id, name FROM has_tag_string_tags
              WHERE model_type = 'PublicBody') tags
          ON tags.model_id::text = by_body.value
        WHERE by_body.facet = ?
        GROUP BY tags.name
      SQL
    end

    def counted(key)
      return [] if total_capped?

      counts.fetch(key, []).sort_by { |value, count| [-count, value.to_s] }
    end

    def kind_counts
      counted('kind').map do |value, count|
        [value, _(Document::KIND_LABELS.fetch(value, value)), count]
      end
    end

    def year_counts
      counted('year').sort_by { |value, _| -value.to_i }.
        map { |value, count| [value, value, count] }
    end

    def file_type_counts
      counted('file_type').map do |value, count|
        [value, _(Document::FORMAT_LABELS.fetch(value.to_s, 'Other')), count]
      end
    end

    def body_counts
      by_id = counted('body').to_h { |id, count| [id.to_i, count] }
      bodies = PublicBody.where(id: by_id.keys).includes(:translations)
      rows = bodies.map { |body| [body.url_name, body.name, by_id[body.id]] }
      rows.sort_by { |_, name, count| [-count, name] }
    end

    def sector_counts
      tag_counts('sector', sector_categories)
    end

    def group_counts
      tag_counts('group', group_titles)
    end

    def tag_counts(key, categories)
      return [] if categories.empty?

      rows = counted(key).filter_map do |tag, count|
        [tag, categories[tag], count] if categories.key?(tag)
      end
      rows.sort_by { |_, title, count| [-count, title] }
    end

    def group_titles
      @group_titles ||= AuthorityGroups::Group.headings.
        slice(*GROUP_HEADINGS).values.
        flat_map { |heading| AuthorityGroups::Group.listing(heading).to_a }.
        to_h { |category| [category.category_tag, category.title] }
    end

    def topic_counts
      by_slug = counted('topic').to_h
      Topics::Topic.all.select(&:search).filter_map do |candidate|
        count = by_slug[candidate.slug].to_i
        [candidate.slug, candidate.title, count] if count.positive?
      end
    end

    def topic
      return @topic if defined?(@topic)

      found = filters[:topic] && Topics::Topic.find(filters[:topic])
      @topic = found&.search ? found : nil
    end

    def release_sets(documents)
      return documents.zip if query?

      documents.group_by { |document| release_key(document) }.values
    end

    def release_key(document)
      [document.title.to_s.squish.downcase,
       document.kind,
       document.released_on]
    end

    def sector_categories
      root = Category.roots.find { |category| category.title == 'PublicBody' }
      return {} unless root

      groups = root.children.
        select { |heading| %w[Place Type].include?(heading.title) }.
        flat_map { |heading| heading.children.map(&:category_tag) }
      sectors = root.list.select do |category|
        category.category_tag.present? && category.category_tag != 'other'
      end
      sectors.
        reject { |category| groups.include?(category.category_tag) }.
        to_h { |category| [category.category_tag, category.title] }
    end
  end
end
