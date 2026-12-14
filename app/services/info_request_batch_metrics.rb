##
# This service returns basic metric information for a given info request batch.
#
class InfoRequestBatchMetrics
  include DownloadHelper

  include Rails.application.routes.url_helpers
  self.default_url_options =
    default_url_options.merge(host: AlaveteliConfiguration.domain)

  attr_reader :info_request_batch, :ability

  def initialize(info_request_batch, ability:)
    @info_request_batch = info_request_batch
    @ability = ability
  end

  def metrics
    @metrics ||= info_request_batch.readable_info_requests(ability).
      includes(public_body: :translations).map do |info_request|
      url = show_request_url(info_request.url_title)
      status = InfoRequest::State.short_description(
        info_request.calculate_status(true)
      )

      { request_url: url,
        authority_name: info_request.public_body.name,
        number_of_replies: info_request.incoming_messages.count { |message|
          ability.can?(:read, message)
        },
        request_status: status }
    end
  end

  def name
    generate_download_filename(
      resource: 'batch',
      id: info_request_batch.id,
      title: info_request_batch.title,
      type: 'dashboard',
      ext: 'csv'
    )
  end

  def to_csv
    CSV.generate do |csv|
      csv << metrics.first.keys.map(&:to_s) if metrics.first
      metrics.each { |d| csv << d.values }
    end
  end
end
