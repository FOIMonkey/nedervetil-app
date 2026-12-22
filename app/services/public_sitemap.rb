require 'builder'

# Generates static XML sitemaps (/sitemap.xml and /sitemap-N.xml) under
# cache/sitemaps for public pages, help, authorities, topics, and listed
# documents (excluding requests, users, downloads, and external releases).
class PublicSitemap
  include Rails.application.routes.url_helpers

  NAMESPACE = 'http://www.sitemaps.org/schemas/sitemap/0.9'.freeze
  # Sitemap protocol limit per file.
  LIMIT = 50_000

  def self.origin
    scheme = AlaveteliConfiguration.force_ssl ? 'https' : 'http'
    "#{scheme}://#{AlaveteliConfiguration.domain}"
  end

  def self.dir
    Rails.root.join('cache', 'sitemaps')
  end

  def self.file(number = nil)
    dir.join(number ? "sitemap-#{Integer(number)}.xml" : 'sitemap.xml')
  end

  # Write numbered sitemaps before updating the index, then prune stale files.
  def self.write!
    *parts, index = new(origin, Topics::Content.current, HelpSite.content,
                        authority_names, document_ids).files
    FileUtils.mkdir_p(dir)
    kept = parts.each_with_index.map do |xml, i|
      file(i + 1).tap { replace(_1, xml) }
    end
    replace(file, index)
    (dir.glob('sitemap-*.xml') - kept).each(&:delete)
  end

  # Atomic write via temp file and rename.
  def self.replace(path, xml)
    scratch = path.sub_ext(".#{Process.pid}.tmp")
    File.write(scratch, xml, perm: 0o644)
    File.rename(scratch, path)
  end
  private_class_method :replace

  # Canonical default-locale url_names for visible authorities.
  def self.authority_names
    PublicBody::Translation.
      where(locale: AlaveteliLocalization.default_locale,
            public_body_id: PublicBody.visible.select(:id)).
      order(:url_name).
      pluck(:url_name)
  end

  def self.document_ids
    Disclosures::Document.listed.order(:id).pluck(:public_id)
  end

  def initialize(origin, content, help, authorities, document_ids)
    @origin = origin
    @topics = content.topics
    @help = help
    @authorities = authorities
    @document_ids = document_ids
  end

  # Returns [numbered_xml..., index_xml].
  def files
    parts = paths.uniq.each_slice(LIMIT).map { urlset(_1) }
    [*parts, index(parts.size)]
  end

  private

  def urlset(slice)
    document do |xml|
      xml.urlset(xmlns: NAMESPACE) do
        slice.each { |path| xml.url { xml.loc("#{@origin}#{path}") } }
      end
    end
  end

  def index(count)
    document do |xml|
      xml.sitemapindex(xmlns: NAMESPACE) do
        (1..count).each do |number|
          xml.sitemap do
            xml.loc("#{@origin}#{numbered_sitemap_path(number: number)}")
          end
        end
      end
    end
  end

  def document
    xml = Builder::XmlMarkup.new(indent: 2)
    xml.instruct!
    yield xml
    xml.target!
  end

  def paths
    [root_path, topics_path, authority_groups_path,
     list_public_bodies_default_path, disclosure_documents_path,
     external_releases_path, external_releases_about_path, help_path,
     help_about_path, help_officers_path, help_privacy_path, help_terms_path,
     help_api_path,
     *@help.pages.map(&:path), *refusal_paths,
     *@topics.flat_map { topic_paths(_1) },
     *@authorities.map { show_public_body_path(url_name: _1) },
     *@document_ids.map { disclosure_document_path(_1) }]
  end

  def refusal_paths
    return [] unless HelpSite.refusals?

    reasons = @help.refusals.reasons.map { help_refusal_path(_1.slug) }
    [help_refusals_path, *reasons]
  end

  def topic_paths(topic)
    questions = Topics::Topic::NATIONS.keys.flat_map do |nation|
      topic.questions.filter_map do |question|
        next unless question.for?(nation) && question.published_for?(nation)

        topic_question_path(topic.slug, question.slug,
                            nation: (nation unless nation == 'england'))
      end
    end
    [topic_path(topic.slug), *questions]
  end
end
