# frozen_string_literal: true

require "fileutils"

namespace :redmine_ai_search do
  desc "Rebuild the local e5-small index used as auxiliary search"
  task build_vectors: :environment do
    dir = RedmineAiSearch::Vectors::DIR
    python = RedmineAiSearch::Vectors::PYTHON
    script = File.expand_path("../redmine_ai_search/build_vectors.py", __dir__)
    abort "vector runtime is missing" unless File.executable?(python) && File.readable?(script)

    User.current = User.admin.active.first
    abort "admin user is missing" unless User.current

    ids = Array(RedmineAiSearch.settings["project_ids"]).reject(&:blank?).map(&:to_i)
    projects = Project.active.where(id: ids).to_a
    abort "no projects" if projects.empty?

    FileUtils.mkdir_p(dir)
    path = File.join(dir, "corpus.jsonl")
    count = 0
    File.open(path, "w") do |file|
      WikiPage.joins(:wiki).preload(:content, :wiki).where(wikis: { project_id: ids }).find_each do |page|
        next unless page.visible?

        file.puts({
          type: "WikiPage",
          id: page.id,
          project_id: page.wiki.project_id,
          title: page.event_title,
          text: [page.title, page.content&.text.to_s].join("\n")
        }.to_json)
        count += 1
      end

      Issue.visible.where(project_id: ids).find_each do |issue|
        file.puts({
          type: "Issue",
          id: issue.id,
          project_id: issue.project_id,
          title: issue.event_title,
          text: issue_text(issue)
        }.to_json)
        count += 1
      end

      News.where(project_id: ids).find_each do |news|
        next unless news.visible?

        file.puts({
          type: "News",
          id: news.id,
          project_id: news.project_id,
          title: news.event_title,
          text: [news.title, news.summary, news.description].compact.join("\n")
        }.to_json)
        count += 1
      end

      Document.where(project_id: ids).find_each do |document|
        next unless document.visible?

        file.puts({
          type: "Document",
          id: document.id,
          project_id: document.project_id,
          title: document.event_title,
          text: [document.title, document.description].compact.join("\n")
        }.to_json)
        count += 1
      end

      Message.joins(:board).preload(:board).where(boards: { project_id: ids }).find_each do |message|
        next unless message.visible?

        file.puts({
          type: "Message",
          id: message.id,
          project_id: message.board.project_id,
          title: message.event_title,
          text: [message.subject, message.content].compact.join("\n")
        }.to_json)
        count += 1
      end

      Changeset.joins(:repository).preload(:repository).where(repositories: { project_id: ids }).find_each do |changeset|
        next unless changeset.visible?

        file.puts({
          type: "Changeset",
          id: changeset.id,
          project_id: changeset.repository.project_id,
          title: changeset.event_title,
          text: changeset.comments.to_s
        }.to_json)
        count += 1
      end

      projects.each do |project|
        file.puts({
          type: "Project",
          id: project.id,
          project_id: project.id,
          title: project.event_title,
          text: [project.name, project.identifier, project.description].compact.join("\n")
        }.to_json)
        count += 1
      end
    end
    File.chmod(0o640, path)
    puts "exported=#{count}"

    ok = system(python, script, "--dir", dir)
    abort "vector build failed" unless ok
  end
end

def issue_text(issue)
  parts = [issue.subject, issue.description]
  issue.custom_field_values.each do |value|
    next unless value.custom_field.visible?

    text = Array(value.value).reject(&:blank?).join(" ")
    parts << "#{value.custom_field.name}: #{text}" if text.present?
  end
  notes = issue.journals.where(private_notes: false).where.not(notes: [nil, ""]).order(:id).pluck(:notes)
  parts.concat(notes)
  parts.compact.join("\n")
end
