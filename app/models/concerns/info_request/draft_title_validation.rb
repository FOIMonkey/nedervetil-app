# Everything to do with validating a DraftInfoRequest title
module InfoRequest::DraftTitleValidation
  extend ActiveSupport::Concern

  MAX_TITLE_LENGTH = 200

  included do
    validates :title, length: {
      maximum: MAX_TITLE_LENGTH,
      message: _('Please keep the summary short, like in the subject of an ' \
                 'email. You can use a phrase, rather than a full sentence.')
    }
  end
end
