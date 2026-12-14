module AuthorityGroups
  # Full-text search and faceted browsing across visible external releases.
  class ReleaseSearch
    PER_PAGE = 25
    MAX_PAGE = 200
    FILTERS = %i[group body year].freeze
    FILTER_TITLES = {
      group: N_('Place or type'),
      body: N_('Authority'),
      year: N_('Year')
    }.freeze
    SIDE_FACETS = %i[group body year].freeze
    GROUP_HEADINGS = %w[place type].freeze
    SORTS = %w[relevance newest].freeze
    FACET_LIMIT = 30
    BODY_FACET_LIMIT = 15
    YEAR_RANGE = (1900..2100)
    TIMEOUT = '3s'.freeze
    CACHE_KEY = 'external_releases/unfiltered_counts/v1'.freeze
    CACHE_TTL = 5.minutes
    HEADLINE = (
      %(StartSel="#{Disclosures::Search::START_MARK}", ) +
      %(StopSel="#{Disclosures::Search::STOP_MARK}", ) +
      'HighlightAll=true'
    ).freeze

    attr_reader :query, :filters, :page, :per_page, :sort

    def self.clear_facet_cache!
      Rails.cache.delete(CACHE_KEY)
    end

    def initialize(params, per_page = PER_PAGE)
      @per_page = per_page
      params = params.to_h.with_indifferent_access
      @query = params[:q].to_s.strip.first(200)
      @filters = FILTERS.
        index_with { |key| params[key].to_s.strip.presence }.compact
      clean_filters
      @page = params[:page].to_i.clamp(1, MAX_PAGE)
      @sort = SORTS.include?(params[:sort]) ? params[:sort] : SORTS.first
    end

    def query?
      query.present?
    end

    def filtered?
      query? || filters.any?
    end

    def total
      @total ||= if filtered?
                   searching { scope.count } || 0
                 else
                   unfiltered_counts[:total]
                 end
    end

    def too_broad?
      total
      results
      timed_out?
    end

    def timed_out?
      @too_broad == true
    end

    def results
      @results ||= searching do
        ordered(scope).
          includes(public_body: :translations).
          limit(per_page).offset((page - 1) * per_page).to_a
      end || []
    end

    def pages
      [(total.to_f / per_page).ceil, MAX_PAGE].min
    end

    def highlighted_title(release)
      return release.title unless query?

      headlines.dig(release.id, :title) || release.title
    end

    # Disclose why the result is here, never the imported keyword list.
    def keyword_match?(release)
      query? && headlines.dig(release.id, :keyword) == true
    end

    def facet(key)
      @facets ||= {}
      @facets[key] ||=
        if !filtered? && SIDE_FACETS.include?(key)
          unfiltered_facet(key)
        else
          compute_facet(key)
        end
    end

    def shown_facets
      SIDE_FACETS.filter_map do |key|
        values = facet(key)
        next if values.empty?

        limit = key == :body ? BODY_FACET_LIMIT : FACET_LIMIT
        [key, values.first(limit)]
      end
    end

    def title_for(key)
      _(FILTER_TITLES.fetch(key))
    end

    def label_for(key, value)
      entry = facet(key).find { |candidate, _, _| candidate.to_s == value.to_s }
      return entry[1] if entry
      return group_titles[value] if key == :group && group_titles[value]
      return _(Topics::Topic::NATIONS[value]) if key == :group && nation?(value)
      return PublicBody.find_by_url_name(value)&.name || value if key == :body

      value
    end

    def params_with(key, value)
      params = filters.merge(q: query.presence)
      params[:sort] = sort if query? && sort != SORTS.first
      value.nil? ? params.delete(key) : params[key] = value
      params.delete(:sort) if key == :q && value.nil?
      params.compact
    end

    private

    def clean_filters
      year = @filters[:year]
      if year && (!year.match?(/\A\d{4}\z/) || !YEAR_RANGE.cover?(year.to_i))
        @filters.delete(:year)
      end
      return unless @filters[:group]
      return if nation?(@filters[:group]) || group_titles.key?(@filters[:group])

      @filters.delete(:group)
    end

    def scope(except: nil)
      relation = ExternalRelease.visible
      relation = relation.search(query) if query?
      filters.each do |key, value|
        next if key == except

        relation = apply(relation, key, value)
      end
      relation
    end

    def apply(relation, key, value)
      case key
      when :year
        year = value.to_i
        range = Date.new(year, 1, 1)..Date.new(year, 12, 31)
        relation.where(released_on: range)
      when :body
        body = PublicBody.find_by_url_name(value)
        relation.where(public_body_id: body&.id || 0)
      when :group
        relation.where(<<~SQL.squish, filter_tags(value))
          EXISTS (SELECT 1 FROM has_tag_string_tags group_tags
                  WHERE group_tags.model_type = 'PublicBody'
                    AND group_tags.model_id = external_releases.public_body_id
                    AND group_tags.name IN (?))
        SQL
      else relation
      end
    end

    def ordered(relation)
      return relation.newest_first if !query? || sort == 'newest'

      rank = ExternalRelease.sanitize_sql_array(
        ["ts_rank(external_releases.search_vector, " \
         "websearch_to_tsquery('english', :q))", { q: query }]
      )
      relation.order(Arel.sql("#{rank} DESC"), released_on: :desc, id: :desc)
    end

    def headlines
      @headlines ||= begin
        ids = results.map(&:id)
        if ids.empty?
          {}
        else
          sql = <<~SQL.squish
            SELECT id,
                   NOT (to_tsvector('english', title) @@
                        websearch_to_tsquery('english', :q)) AS keyword,
                   ts_headline('english', title,
                               websearch_to_tsquery('english', :q),
                               :headline) AS headline
            FROM external_releases
            WHERE id IN (:ids)
          SQL
          rows = ExternalRelease.connection.select_all(
            ExternalRelease.sanitize_sql_array(
              [sql, { q: query, headline: HEADLINE, ids: ids }]
            )
          )
          rows.to_h do |row|
            title = Disclosures::Search.highlight(row['headline'])
            [row['id'], { title: title, keyword: row['keyword'] }]
          end
        end
      end
    end

    def unfiltered_counts
      @unfiltered_counts ||= Rails.cache.fetch(
        CACHE_KEY, expires_in: CACHE_TTL, skip_nil: true
      ) do
        by_body = counts_by_body(except: :body)
        years = year_counts
        next if timed_out?

        { total: by_body.values.sum, by_body: by_body, year: years }
      end || { total: 0, by_body: {}, year: [] }
    end

    def unfiltered_facet(key)
      counts = unfiltered_counts
      case key
      when :group then group_counts_from(counts[:by_body])
      when :body then body_counts_from(counts[:by_body])
      when :year then counts[:year]
      else []
      end
    end

    def compute_facet(key)
      case key
      when :group then group_counts_from(counts_by_body(except: :group))
      when :body then body_counts_from(counts_by_body(except: :body))
      when :year then year_counts
      else []
      end
    end

    def counts_by_body(except:)
      @counts_by_body ||= {}
      cache_key = filters.except(except)
      @counts_by_body[cache_key] ||=
        searching { scope(except: except).group(:public_body_id).count } || {}
    end

    def body_counts_from(counted)
      return [] if counted.empty?

      bodies = PublicBody.where(id: counted.keys).includes(:translations).
        index_by(&:id)
      rows = counted.filter_map do |id, count|
        body = bodies[id] or next
        [body.url_name, body.name, count]
      end
      rows.sort_by { |_, name, count| [-count, name] }
    end

    # Aggregate per-body counts in Ruby using only the matching authorities'
    # tags so faceting stays fast across hundreds of thousands of releases.
    def group_counts_from(by_body)
      return [] if group_titles.empty? || by_body.empty?

      totals = Hash.new(0)
      HasTagString::HasTagStringTag.
        where(model_type: 'PublicBody',
              model_id: by_body.keys,
              name: group_titles.keys).
        distinct.pluck(:name, :model_id).each do |tag, body_id|
          totals[tag] += by_body[body_id]
        end
      totals.map { |tag, count| [tag, group_titles.fetch(tag), count] }.
        sort_by { |_, title, count| [-count, title] }
    end

    def year_counts
      year_sql = 'EXTRACT(YEAR FROM external_releases.released_on)::int'
      counted = searching do
        scope(except: :year).group(Arel.sql(year_sql)).count
      end || {}
      counted.
        reject { |year, _| year.nil? }.
        sort_by { |year, _| -year }.
        map { |year, count| [year.to_s, year.to_s, count] }
    end

    # Match Disclosures::Search: 3s statement timeout and GIN-forced word
    # queries so broad queries never stall a worker.
    def searching
      return if timed_out?

      ExternalRelease.transaction(requires_new: true) do
        connection = ExternalRelease.connection
        connection.execute("SET LOCAL statement_timeout = '#{TIMEOUT}'")
        connection.execute('SET LOCAL enable_seqscan = off') if query?
        yield
      end
    rescue ActiveRecord::QueryCanceled
      @too_broad = true
      nil
    end

    def filter_tags(value)
      nation?(value) ? Topics::Holds.nation_tags(value) : [value]
    end

    def nation?(value)
      value != 'england' && Topics::Topic::NATIONS.key?(value)
    end

    def group_titles
      @group_titles ||= Group.headings.
        slice(*GROUP_HEADINGS).values.
        flat_map { |heading| Group.listing(heading).to_a }.
        to_h { |category| [category.category_tag, category.title] }
    end
  end
end
