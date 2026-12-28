# frozen_string_literal: true

require "fileutils"

namespace :redmine_ai_search do
  desc "Rebuild the vector index used as auxiliary search"
  task build_vectors: :environment do
    RedmineAiSearch::VectorBuild.mark_running!
    begin
    abort "vector assist is disabled" unless RedmineAiSearch::Vectors.enabled?

    dir = RedmineAiSearch::Vectors.dir
    python = RedmineAiSearch::Vectors.python
    script = RedmineAiSearch::Vectors::BUILD_SCRIPT
    if RedmineAiSearch::Vectors.local?
      abort "python is missing" unless python && File.readable?(script)
    end

    User.current = User.admin.active.first
    abort "admin user is missing" unless User.current

    ids = RedmineAiSearch.configured_project_ids
    projects = Project.active.where(id: ids).to_a
    abort "no projects" if projects.empty?

    FileUtils.mkdir_p(dir)
    RedmineAiSearch::Vectors.share_dir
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
        next unless changeset_visible?(changeset)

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
    RedmineAiSearch::Vectors.share_path(path, 0o640)
    puts "exported=#{count}"

    if RedmineAiSearch::Vectors.local?
      model = RedmineAiSearch::Vectors.model_name
      dim = RedmineAiSearch::Vectors.model_dim
      ok = system(python, script, "--dir", dir, "--model", model, "--dim", dim.to_s)
      abort "vector build failed" unless ok
    else
      write_chunks(dir)
      build_api_vectors(dir)
    end
    %w[corpus.jsonl chunks.jsonl vectors.f32 index.json].each do |name|
      RedmineAiSearch::Vectors.share_path(File.join(dir, name), 0o640)
    end
    chunks = RedmineAiSearch::Vectors.index["chunks"].to_i
    RedmineAiSearch::VectorBuild.mark_done!(chunks)
    rescue SystemExit => e
      RedmineAiSearch::VectorBuild.mark_failed!(e.message)
      raise
    rescue StandardError => e
      RedmineAiSearch::VectorBuild.mark_failed!(e.message)
      raise
    end
  end
end

def changeset_visible?(changeset)
  project = changeset.repository&.project
  project && User.current.allowed_to?(:view_changesets, project)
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

def chunks_for(text)
  text = text.to_s.gsub(/\s+/, " ").strip
  return [" "] if text.empty?
  return [text] if text.size <= 400

  parts = []
  start = 0
  while start < text.size
    parts << text[start, 400]
    break if start + 400 >= text.size

    start += 320
  end
  parts
end

def write_chunks(dir)
  corpus_path = File.join(dir, "corpus.jsonl")
  chunks_path = File.join(dir, "chunks.jsonl")
  count = 0
  File.open(chunks_path, "w") do |out|
    File.foreach(corpus_path) do |line|
      record = JSON.parse(line)
      chunks_for(record["text"]).each_with_index do |piece, index|
        out.puts({
          type: record["type"],
          id: record["id"],
          project_id: record["project_id"],
          title: record["title"],
          chunk_index: index,
          text: piece
        }.to_json)
        count += 1
      end
    end
  end
  File.chmod(0o640, chunks_path)
  puts "chunked=#{count}"
end

def build_api_vectors(dir)
  client = RedmineAiSearch::EmbeddingClient.new(RedmineAiSearch.settings)
  abort "embedding api is not configured" unless client.ready?

  chunks_path = File.join(dir, "chunks.jsonl")
  vectors_path = File.join(dir, "vectors.f32")
  index_path = File.join(dir, "index.json")
  texts = File.readlines(chunks_path, chomp: true).map { |line| JSON.parse(line)["text"].to_s }
  abort "no chunks" if texts.empty?

  written = 0
  dim = nil
  File.open(vectors_path, "wb") do |out|
    texts.each_slice(RedmineAiSearch::EmbeddingClient::BATCH) do |batch|
      vectors = client.embed(batch, kind: "passage", timeout: 60)
      dim ||= vectors.first.size
      vectors.each do |vector|
        abort "embedding dim mismatch" unless vector.size == dim
        out.write(vector.pack("e#{dim}"))
        written += 1
      end
      puts "built=#{written}/#{texts.size}" if (written % 80).zero? || written == texts.size
    end
  end
  File.chmod(0o640, vectors_path)
  File.write(index_path, { "model" => client.model, "dim" => dim, "chunks" => written }.to_json)
  puts "finished chunks=#{written}"
end
