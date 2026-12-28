# frozen_string_literal: true

class AiSearchController < ApplicationController
  MAX_QUESTION = 300

  menu_item :ai_search
  helper :ai_search
  before_action :require_login, :find_optional_ai_project, :require_target, only: [:index, :ask]
  before_action :require_admin, only: [:test, :rebuild_vectors, :rebuild_vectors_status]

  def index
    @scope = default_scope
    @projects = RedmineAiSearch.projects_for(@scope, current_search_project, @allowed_projects)
    @usage = usage_status
  end

  def ask
    question = params[:question].to_s.strip.first(MAX_QUESTION)
    return render(json: { message: l(:error_ai_search_question_blank) }, status: :unprocessable_entity) if question.empty?

    projects = RedmineAiSearch.projects_for(ask_scope, current_search_project, @allowed_projects)
    return render(json: { message: l(:error_ai_search_scope) }, status: :forbidden) if projects.empty?

    result = RedmineAiSearch::Answerer.new(question, projects).call
    result[:pages] = result[:pages].map { |record| link(record) }
    result[:quotes] = result[:quotes].map { |quote| link(quote[:page]).merge(text: quote[:text]) }
    status = usage_status
    if status
      result[:remaining] = status[:remaining]
      result[:limit] = status[:limit]
    end
    render json: result
  end

  # 管理画面のテスト。保存済みのキーは画面に出さない。
  def test
    settings = RedmineAiSearch.settings
    settings["base_url"] = params[:base_url].to_s.strip if params[:base_url].present?
    settings["api_password"] = params[:api_password].to_s.strip if params[:api_password].present?
    # URL を変えて試すときは、保存済みの呼び方を使わず Chat Completions からやり直す。
    if settings["base_url"].to_s.strip.chomp("/") != RedmineAiSearch.settings["base_url"].to_s.strip.chomp("/")
      settings["api_style"] = "chat"
    end
    model = params[:answer_model].to_s.strip.presence || settings["answer_model"].to_s
    client = RedmineAiSearch::ChatClient.new(settings, RedmineAiSearch::Usage.new(settings["daily_calls"], settings["monthly_calls"]))
    models = client.models
    reply = client.ask("短く答えてください。", "「テスト」とだけ返してください。",
                       model: model, timeout: settings["answer_timeout"].to_i.clamp(5, 60))
    style = client.style == "responses" ? "Responses" : "Chat Completions"
    render json: {
      ok: reply.present?,
      message: reply.present? ? l(:text_ai_search_test_ok, style: style) : l(:text_ai_search_test_empty),
      models: models.size
    }
  rescue RedmineAiSearch::Unavailable => e
    render json: { ok: false, message: e.message }, status: :unprocessable_entity
  end

  def rebuild_vectors
    result = RedmineAiSearch::VectorBuild.start!
    render json: result, status: result[:ok] ? :ok : :unprocessable_entity
  end

  def rebuild_vectors_status
    render json: RedmineAiSearch::VectorBuild.status.merge(vector: RedmineAiSearch::Vectors.status)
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

  def link(record)
    { title: record.event_title, url: url_for(record.event_url(only_path: true)) }
  end

  # どちらも無制限なら nil。画面には出さない。
  def usage_status
    settings = RedmineAiSearch.settings
    usage = RedmineAiSearch::Usage.new(settings["daily_calls"], settings["monthly_calls"])
    return unless usage.limited?

    { remaining: usage.remaining.to_i, limit: usage.cap, hint: usage.limit_hint }
  end
end
