module Disclosures
  # Serves progress over the same authenticated routes as the HTML receipt.
  module DocumentProgress
    private

    def prepare_document_work(work, path)
      @work = work
      @work_path = path
      @title = _('Document progress')
      response.headers['Cache-Control'] = 'private, no-store'
      set_no_crawl_headers
    end

    def show_document_work(work, path)
      prepare_document_work(work, path)
      respond_to do |format|
        format.html do
          if work.active?
            render 'disclosures/work/show'
          else
            yield
          end
        end
        format.turbo_stream do
          render turbo_stream: turbo_stream.update(
            "disclosure-work-#{work.id}",
            partial: 'disclosures/work/status',
            locals: { work: work, path: path }
          )
        end
      end
    end

    def document_work_error(work)
      work.result['error'] || _('Processing stopped. Please try again.')
    end
  end
end
