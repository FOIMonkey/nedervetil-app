# For the refusal checker's views (HelpRefusalsController).
module HelpRefusalsHelper
  # How a letter names a reason under a law: "Section 12", or "Regulation
  # 10(4)(b)" under the environmental rules. Nil for a reason with no number,
  # such as no reply at all.
  def refusal_number(reason, law)
    number = reason.numbers[law]
    return unless number

    if %w[eir eisr].include?(law)
      _('Regulation {{number}}', number: number)
    else
      _('Section {{number}}', number: number)
    end
  end

  def refusal_numbers(reason, where)
    reason.laws_in(where).filter_map { refusal_number(reason, _1) }
  end

  def refusal_law_label(law)
    case law
    when 'foi' then _('Freedom of Information Act (FOI)')
    when 'foisa' then _('Freedom of Information (Scotland) Act (FOISA)')
    when 'eir' then _('Environmental Information Regulations (EIR)')
    when 'eisr'
      _('Environmental Information (Scotland) Regulations (EIRs)')
    end
  end

  def refusal_law_hint(law)
    if %w[eir eisr].include?(law)
      _('Requests about the environment, land, planning, water, waste or ' \
        'emissions')
    else
      _('Most other requests to public bodies')
    end
  end

  def refusal_search_text(reason, where)
    [reason.name, reason.means, *refusal_numbers(reason, where),
     *reason.keywords, *reason.search_terms_in(where)].compact_blank.join(' ')
  end

  def refusal_back_was(step)
    return unless step&.question&.several&.any?

    HelpSite::Refusals.address([step.choice])
  end

  def refusal_unhappy_path
    return help_unhappy_path(@info_request.url_title) if @info_request

    help_unhappy_path({ where: @where, law: @law }.compact_blank)
  end

  def refusal_deadline_note(law, info_request)
    if (date = refusal_review_date(info_request))
      return refusal_dated_deadline(law, date)
    end

    case law
    when 'foisa'
      _('Under FOISA, ask for a review within 40 working days of when their ' \
        'reply was due, or of receiving their reply if they replied late (so ' \
        'an early reply gives you longer). They may accept a late review at ' \
        'their discretion, and have 20 working days to answer.')
    when 'eisr'
      _('Under the Scottish EIRs, make written representations within 40 ' \
        'working days of receiving their reply (even if it arrived early), ' \
        'or of when it was due if they did not reply. They have 20 working ' \
        'days to answer.')
    when 'eir'
      _('Under the Environmental Information Regulations, you have a ' \
        'statutory 40 working day limit from when you believe they failed ' \
        'to comply (such as receiving their reply or the date it was due) ' \
        'to make written representations. They must answer as soon as ' \
        'possible and within 40 working days.')
    else
      _('Under the section 45 Code of Practice guidance, ask for an ' \
        'internal review within 40 working days of receiving their reply. ' \
        'They should answer within 20 working days, or up to 40 if it’s ' \
        'complex.')
    end
  end

  def refusal_clarify_deadline_note(law, info_request)
    if (date = refusal_review_date(info_request))
      return refusal_dated_clarify_deadline(law, date)
    end

    case law
    when 'foisa'
      _('Asking a question does not extend your review deadline. Under ' \
        'FOISA, ask for a review within 40 working days of when their reply ' \
        'was due, or of receiving it if they replied late (they may accept a ' \
        'late review at their discretion).')
    when 'eisr'
      _('Asking a question does not extend your review deadline. Under the ' \
        'Scottish EIRs, make written representations within 40 working days ' \
        'of receiving their reply (or of when it was due if they did not ' \
        'reply).')
    when 'eir'
      _('Asking a question does not extend the statutory 40 working day ' \
        'limit under regulation 11 for making written representations from ' \
        'when you believe they failed to comply.')
    end
  end

  def refusal_dated_clarify_deadline(law, date)
    case law
    when 'foisa'
      _('Asking a question does not extend your review deadline. Under ' \
        'FOISA, ask for a review by {{date}} (they may still accept a late ' \
        'review at their discretion).', date: date)
    when 'eisr'
      _('Asking a question does not extend your review deadline. Under the ' \
        'Scottish EIRs, make written representations by {{date}}.', date: date)
    when 'eir'
      _('Asking a question does not extend the statutory 40 working day ' \
        'limit under regulation 11. Make written representations by ' \
        '{{date}}.', date: date)
    end
  end

  def refusal_review_date(info_request)
    return unless info_request

    reply = Deadlines::Reply.latest(info_request, current_ability)
    Deadlines::Overview.format_date(reply.review_by) if reply&.review_open?
  end

  def refusal_dated_deadline(law, date)
    case law
    when 'foisa'
      _('Ask for a review by {{date}} (they may still accept a late review ' \
        'at their discretion). They have 20 working days to answer.',
        date: date)
    when 'eisr'
      _('Make written representations for a review by {{date}}. They have ' \
        '20 working days to answer.', date: date)
    when 'eir'
      _('Make written representations for an internal review by {{date}} ' \
        '(the statutory 40 working day limit). They must answer within 40 ' \
        'working days.', date: date)
    else
      _('Under the section 45 Code of Practice guidance, ask for an ' \
        'internal review by {{date}}. They should answer within 20 working ' \
        'days, or 40 if it’s complex.', date: date)
    end
  end

  # What the visitor has told the checker so far, for the next address: where
  # the body is or which request this is, the law once chosen, and the
  # answers. `changes` replaces any of them; nil drops one.
  def refusal_params(**changes)
    { where: (@where unless @info_request),
      request: @info_request&.url_title,
      law: (@law if @laws&.many?),
      a: refusal_answers }.merge(changes).compact_blank
  end

  # The answers so far as an address carries them, all of them or without the
  # last: Back goes to the question before.
  def refusal_answers(answers = @answers)
    HelpSite::Refusals.address(answers) if answers
  end

  # This page's address with some of that changed: the list, or the page of
  # the reason being checked.
  def refusal_here(**changes)
    kept = refusal_params(**changes)
    @reason ? help_refusal_path(@reason.slug, kept) : help_refusals_path(kept)
  end

  # The whole letter for a visitor to copy, who fills in the square brackets.
  def refusal_letter_text(letter)
    [_('Dear [AUTHORITY NAME],'), letter.opening, letter.grounds,
     _('Yours faithfully')].compact_blank.join("\n\n")
  end

  # The checker for public bodies in one part of the UK, opened from a request
  # when there is one. Nil when the pack has no questions for bodies there.
  def refusal_check_path(where, info_request = nil)
    return unless HelpSite.refusals?
    return unless HelpSite.content.refusals.written?(where)

    from = info_request ? { request: info_request.url_title } : { where: where }
    help_refusals_path(from)
  end

  # Where a requester writes the letter on their own request, with the
  # wording their answers led to already in it. The link names the questions
  # file and the answers, and FollowupsController reads the wording from the
  # pack again.
  def refusal_letter_path(info_request, tree, letter)
    new_request_followup_path(
      info_request.url_title,
      internal_review: ('1' if letter.send_as == 'review'),
      point: "#{tree.id}:#{refusal_answers}", anchor: 'followup'
    )
  end
end
