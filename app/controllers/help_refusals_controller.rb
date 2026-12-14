# The refusal checker in the help pages (HelpSite::Refusals): the reasons a
# public body can give for refusing, and for each a few questions about its
# letter. Anyone can use it. Every answer is in the address, so nothing is
# stored and Back works.
class HelpRefusalsController < ApplicationController
  before_action { HelpSite.reload_in_development! }
  before_action :set_refusals, :set_info_request, :set_where
  before_action :set_no_crawl_headers, if: -> { request.query_string.present? }

  def index
    return unless @where

    @common = @refusals.common(@where)
    @groups = @refusals.groups(@where)
  end

  def show
    @reason = @refusals.reason(params[:reason])
    raise ActiveRecord::RecordNotFound unless @reason
    return unless @where

    @laws = @reason.laws_in(@where)
    @law = @laws.one? ? @laws.first : @laws.find { _1 == params[:law] }
    @law_unsure = @laws.many? && @law.nil? && params[:law] == 'unsure'
    @tree = @law && @refusals.questions(@reason, @law)
    walk if @tree
  end

  private

  def set_refusals
    raise ActiveRecord::RecordNotFound unless HelpSite.refusals?

    @refusals = HelpSite.content.refusals
  end

  # A requester who comes from their own request is not asked where the
  # public body is, and can put the wording into a letter on that request.
  # Requests are private, so anyone else's is ignored without comment.
  def set_info_request
    found = InfoRequest.find_by(url_title: params[:request].to_s)
    return unless found&.is_actual_owning_user?(current_user) &&
                  can?(:read, found)

    @info_request = found
    response.headers['cache-control'] = 'private, no-store'
  end

  def set_where
    @where = if @info_request
               scottish = Deadlines.scottish_body?(@info_request.public_body)
               scottish ? 'scotland' : 'uk'
             elsif HelpSite::Refusals::LAWS.key?(params[:where])
               params[:where]
             end
  end

  # The answers so far (HelpSite::Refusals.address) plus the one the form
  # just sent. Answers that don't fit the questions (an old or mistyped
  # address) start again from the first question.
  def walk
    given = [params[:a].presence, picked].compact.join('.')
    @answers = HelpSite::Refusals.answers(given) || []
    @place = @tree.after(@answers)
    unless @place
      @answers = []
      @place = @tree.after(@answers)
    end
    restore_previous_selection
  end

  def restore_previous_selection
    question = @place&.question
    return unless question&.several&.any? && params[:was].present?

    parsed = HelpSite::Refusals.answers(params[:was].to_s)
    return unless parsed&.one?

    apply_previous_choice(question, parsed.first)
  end

  def apply_previous_choice(question, choice)
    if choice.is_a?(Array)
      @previous_parts = choice if (choice - question.several).empty?
    elsif question.several.include?(choice)
      @previous_parts = [choice]
    elsif (0...question.options.size).cover?(choice)
      @previous_pick = choice
    end
  end

  # What a question's form sent: the option picked, or the parts ticked on a
  # question that takes several. A visitor without scripts can't clear a
  # radio button once chosen, so ticks count over one.
  def picked
    parts = params[:parts].is_a?(Array) ? params[:parts].map(&:to_s).uniq : []
    return params[:pick].to_s.presence if parts.empty?

    parts.sort_by(&:to_i).join('-')
  end
end
