# frozen_string_literal: true

class AiSearchController < ApplicationController
  MAX_QUESTION = 300

  menu_item :ai_search
  helper :ai_search
  before_action :require_login, :find_optional_ai_project, :require_target

  def index
    @scope = default_scope
    @projects = RedmineAiSearch.projects_for(@scope, current_search_project, @allowed_projects)
  end

  def ask
    question = params[:question].to_s.strip.first(MAX_QUESTION)
    return render(json: { message: "質問を入力してください。" }, status: :unprocessable_entity) if question.empty?

    projects = RedmineAiSearch.projects_for(ask_scope, current_search_project, @allowed_projects)
    return render(json: { message: "この範囲は検索できません。" }, status: :forbidden) if projects.empty?

    result = RedmineAiSearch::Answerer.new(question, projects).call
    result[:pages] = result[:pages].map { |page| link(page) }
    result[:quotes] = result[:quotes].map { |quote| link(quote[:page]).merge(text: quote[:text]) }
    render json: result
  end

  private

  def find_optional_ai_project
    return if params[:id].blank?

    @project = Project.find(params[:id])
    render_403 unless @project.visible?
  rescue ActiveRecord::RecordNotFound
    render_404
  end

  def require_target
    @allowed_projects = RedmineAiSearch.projects
    render_403 if @allowed_projects.empty?
  end

  def current_search_project
    return unless @project && @allowed_projects.any? { |project| project.id == @project.id }

    @project
  end

  def default_scope
    current_search_project ? "" : "all"
  end

  def ask_scope
    scope = params[:scope].to_s
    return "all" if scope == "all"
    return "" if current_search_project

    "all"
  end

  def link(page)
    { title: page.pretty_title, url: project_wiki_page_path(page.project, page.title) }
  end
end
