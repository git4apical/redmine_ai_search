# frozen_string_literal: true

module AiSearchHelper
  # 上のメニューから、今いるプロジェクトの AI検索へ進む。
  def ai_search_menu_url
    allowed = RedmineAiSearch.projects
    if @project && allowed.any? { |project| project.id == @project.id }
      project_ai_search_path(@project)
    else
      ai_search_path
    end
  end

  def current_search_project_for_view
    return unless @project && Array(@allowed_projects).any? { |project| project.id == @project.id }

    @project
  end
end
