require 'cgi'
require 'concurrent/delay'
require 'concurrent/map'
require 'json'
require 'yaml'
require 'redcarpet'

# The help pages at /help, built from a theme's help pack: a folder of Markdown
# answers and YAML (doc/FORK.md describes it). This reads the pack;
# HelpSiteController and the help_site views show it. With no pack there are
# no pages, and /help lists the older help pages instead.
module HelpSite
  DEFAULTS = File.expand_path('help_site', __dir__)

  # Shared by /search and the browser-only filter on /help. Keep the pattern
  # compatible with RegExp in JavaScript. A plain day count isn't a citation.
  REFUSAL_QUERY = Regexp.new([
    /\b(?:refusals?|refused|exemptions?|cost limits?|vexatious)\b/,
    /\b(?:manifestly unreasonable|public interest test)\b/,
    /\b(?:s(?:ec(?:tion)?)?|reg(?:ulation)?)\.? ?\d{1,2}[a-z]?\b/,
    /^\d{1,2}[a-z]?(?:\([a-z0-9]+\))+$/
  ].map(&:source).join('|'))

  def self.refusal_result
    return unless refusals?

    { url: '/help/refusals', question: _('Check a refusal'),
      short: _('Find the section or regulation in your reply and see ' \
               'what to do next.'),
      section: _('Help tools') }
  end

  Section = Struct.new(:slug, :title, :description, :sign, :answers, :glance,
                       :glance_title, :group, keyword_init: true) do
    def path = "/help/#{slug}"
  end

  Answer = Struct.new(:id, :section, :question, :short, :related, :extra,
                      :searches, :markdown, keyword_init: true) do
    def path = "#{section.path}/#{id}"
  end

  # A page of the pack: its address, and the help_site view that shows it.
  Page = Struct.new(:path, :title, :view, :section, :answer, keyword_init: true)

  # One pack's answers and words, read from its folder.
  class Content
    attr_reader :root, :groups, :sections, :answers, :glossary, :reasons,
                :guide, :signs, :pages

    def initialize(root = nil)
      @root = root
      @glossary = load_yaml('glossary.yml') || {}
      @reasons = load_yaml('refusal_reasons.yml') || []
      @guide = load_yaml('guide.yml')
      @signs = HelpSite.signs_in(root)
      @answers = {}
      rows = (load_yaml('sections.yml') || {}).fetch('groups', [])
      @groups = rows.map do |group|
        { title: group['title'],
          sections: group['sections'].map { section_from(_1, group['title']) } }
      end
      @sections = @groups.flat_map { _1[:sections] }
      # One Content serves every thread in the process (HelpSite.content).
      # Every help request needs the pages, so they are built here. The rest
      # is built on first use, once and safely across threads, so a fault in
      # the glossary, the search or one answer breaks only what uses it.
      @pages = build_pages.freeze
      @pages_by_path = @pages.to_h { [_1.path, _1] }.freeze
      @meanings = Concurrent::Delay.new { build_meanings.freeze }
      @search_index = Concurrent::Delay.new { build_search_index.freeze }
      @search_json = Concurrent::Delay.new do
        JSON.generate(search_index).freeze
      end
      @refusals = Concurrent::Delay.new do
        Refusals.new(reasons, File.join(root.to_s, 'refusals'))
      end
      @html = Concurrent::Map.new
    end

    def pack? = !root.nil?

    def section(slug) = sections.find { _1.slug == slug }

    def page(path) = @pages_by_path[path]

    def answer_at(section_and_id)
      answers.values.find { _1.path == "/help/#{section_and_id}" }
    end

    # A word's explanation, however the answer capitalises it.
    def meaning(word) = @meanings.value![word.downcase]

    def search_index = @search_index.value!

    def search_json = @search_json.value!

    # The refusal checker's reasons and questions (HelpSite::Refusals).
    def refusals = @refusals.value!

    # An answer's HTML, rendered the first time its page is shown, so a
    # mistake in one answer breaks only its own page.
    def html(source)
      @html.compute_if_absent(source) { Markdown.render(source, self).freeze }
    end

    private

    def build_pages
      return [] unless pack?

      [home, *sections.map { section_page(_1) },
       *answers.values.map { answer_page(_1) }, words, guide_page].compact
    end

    def build_meanings
      glossary.each_with_object({}) do |(key, means), all|
        all[key.downcase] ||= means
      end
    end

    def build_search_index
      answers.values.map do |answer|
        { url: answer.path, question: answer.question, short: answer.short,
          section: answer.section.title, text: search_text(answer.markdown),
          searches: answer.searches.presence }.compact
      end
    end

    def read(name)
      path = root && File.join(root, name)
      File.read(path) if path && File.exist?(path)
    end

    def load_yaml(name)
      source = read(name)
      YAML.safe_load(source) if source
    end

    # What a reader sees: no notes still to be written, link addresses or
    # [[shown|word]] targets.
    def search_text(markdown)
      markdown.gsub(/^> .*$/, '').gsub(/\]\([^)]*\)/, ' ').
        gsub(/\|[^\]]+\]\]/, ' ').gsub(/[\[\]*#]/, ' ').squeeze(" \n").strip
    end

    def section_from(row, group)
      section = Section.new(slug: row['slug'], title: row['title'],
                            description: row['description'], sign: row['sign'],
                            glance: row['glance'],
                            glance_title: row['glance_title'], group: group)
      section.answers = row['answers'].map { answer_from(_1, section) }
      section
    end

    def answer_from(id, section)
      source = read(File.join('answers', section.slug, "#{id}.md")) ||
               raise(Errno::ENOENT, "answers/#{section.slug}/#{id}.md")
      # Related answers and search name an answer by its ID alone.
      raise ArgumentError, "The answer ID #{id} is used twice" if
        @answers.key?(id)

      _, front, markdown = source.split(/^---\s*$/, 3)
      data = YAML.safe_load(front)
      @answers[id] = Answer.new(
        id: id, section: section, question: data['question'],
        short: data['short'], related: data['related'] || [],
        extra: data['extra'], markdown: markdown.strip,
        searches: Array(data['searches']).map(&:to_s)
      )
    end

    def home = Page.new(path: '/help', view: 'home')

    def section_page(section)
      Page.new(path: section.path, title: section.title, view: 'section',
               section: section)
    end

    def answer_page(answer)
      Page.new(path: answer.path, title: answer.question, view: 'answer',
               section: answer.section, answer: answer)
    end

    def words
      Page.new(path: '/help/words', view: 'words') unless glossary.empty?
    end

    # The one-page guide is the theme's own: the pack's guide.yml, shown by
    # the theme's help_site/guide view.
    def guide_page
      Page.new(path: '/help/guide', title: guide['title'], view: 'guide') if
        guide
    end
  end

  # Matches the addresses of the pack's pages, and anything under one of its
  # sections, so every other /help address goes on to the older help pages.
  class PageConstraint
    def self.matches?(request)
      HelpSite.reload_in_development!
      content = HelpSite.content
      parts = request.path_parameters.values_at(:section, :answer).compact
      !(content.section(parts.first) ||
        content.page(['/help', *parts].join('/'))).nil?
    end
  end

  # The pack's folder. The theme loader lists each theme's lib/help_site; the
  # first theme in THEME_URLS with a sections.yml there provides the pack.
  def self.root
    return @root if defined?(@root)
    return unless defined?(Rails)

    @found ||= [Rails.configuration.paths['help_site'].existent.reverse.find do
      File.exist?(File.join(_1, 'sections.yml'))
    end]
    @found.first
  end

  # Whether a theme has a pack, without reading it: a mistake in a pack
  # breaks its own pages, not the menu on every other page.
  def self.pack? = !root.nil?

  # Whether the pack has a refusal checker, without reading it.
  def self.refusals? = pack? && File.directory?(File.join(root, 'refusals'))

  # Names the folder outright, for a spec. Use `reset_root!` to go back to
  # the loaded themes' pack.
  def self.root=(path)
    @root = path
    reload!
  end

  def self.reset_root!
    remove_instance_variable(:@root) if defined?(@root)
    reload!
  end

  def self.content = (@content ||= Content.new(root))

  # Core's pictograms and the pack's, read without the rest of the pack, for
  # a view elsewhere on the site that draws one.
  def self.signs = (@signs ||= signs_in(root))

  def self.signs_in(root)
    own = root && File.join(root, 'signs.yml')
    signs = YAML.safe_load_file(File.join(DEFAULTS, 'signs.yml'))
    own && File.exist?(own) ? signs.merge(YAML.safe_load_file(own)) : signs
  end

  def self.reload!
    @found = nil
    @content = nil
    @signs = nil
  end

  # In development the pack is read again for each help request, so an edit
  # shows without a restart.
  def self.reload_in_development!
    reload! if defined?(Rails) && Rails.env.development?
  end

  # Turns an answer's Markdown into HTML. A link out of the site is marked,
  # and a quote is a note still to be written.
  class Markdown < Redcarpet::Render::HTML
    # [[word]] or [[shown|word]] in an answer.
    WORD = /\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/

    def initialize
      super({})
    end

    def link(url, _title, text)
      out = ' class="help-out"' if url.start_with?('http')
      %(<a href="#{CGI.escapeHTML(url)}"#{out}>#{text}</a>)
    end

    def block_quote(quote) = %(<div class="help-todo">#{quote}</div>\n)

    # Each marked word is a link to its explanation on the words page, which
    # the help-words controller opens in place.
    def self.render(source, content)
      with_words = source.gsub(WORD) do
        shown = Regexp.last_match(1)
        word = Regexp.last_match(2) || shown
        means = content.meaning(word) ||
                raise(KeyError, "No such word: #{word}")
        %(<a class="help-word" href="/help/words##{word_id(word)}" ) +
          %(data-means="#{CGI.escapeHTML(means)}">#{shown}</a>)
      end
      Redcarpet::Markdown.new(new, no_intra_emphasis: true, lax_spacing: true).
        render(with_words)
    end

    # Letters and digits of any script, so two words never share an anchor
    # because neither is written in Latin letters.
    def self.word_id(word) = word.downcase.gsub(/[^\p{L}\p{N}]+/, '-')
  end
end
