# frozen_string_literal: true

class AiSearchController < ApplicationController
  MAX_QUESTION = 300

  before_action :require_login, :require_target

  def index
  end

  def ask
    question = params[:question].to_s.strip.first(MAX_QUESTION)
    return render(json: { message: "質問を入力してください。" }, status: :unprocessable_entity) if question.empty?

    result = RedmineAiSearch::Answerer.new(question, @projects).call
    result[:pages] = result[:pages].map { |page| link(page) }
    result[:quotes] = result[:quotes].map { |quote| link(quote[:page]).merge(text: quote[:text]) }
    render json: result
  end

  private

  def require_target
    @projects = RedmineAiSearch.projects
    render_403 if @projects.empty?
  end

  def link(page)
    { title: page.pretty_title, url: project_wiki_page_path(page.project, page.title) }
  end
end
