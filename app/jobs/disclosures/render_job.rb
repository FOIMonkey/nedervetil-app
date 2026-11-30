module Disclosures
  # Reads the original text for the requester name check once per file version.
  class RenderJob < DocumentWorkJob
    private

    def process(work, documents)
      ability = Ability.new(work.user)
      pages = documents.each_with_index.to_h do |document, index|
        unless ability.can?(:publish_own_document, document)
          raise Error::Refused, _('You can’t check this document now.')
        end

        matches = Checks.personal(document).map(&:page).uniq
        work.progress!(index + 1) if documents.many?
        [document.id, matches]
      end
      work.documents!
      work.finish!(pages: pages)
    end
  end
end
