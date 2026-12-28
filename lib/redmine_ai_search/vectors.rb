# frozen_string_literal: true

require "json"
require "open3"
require "timeout"

module RedmineAiSearch
  # 手元の multilingual-e5-small で、通常検索に足りない項目を足す。
  # 索引やモデルが無いとき、メモリが足りないときは何もしない。
  # 候補は多めに取り、見られない項目は題名を出す前に除く。
  class Vectors
    DIR = "/opt/redmine-ai-search"
    PYTHON = File.join(DIR, "venv", "bin", "python")
    SCRIPT = File.expand_path("vector_search.py", __dir__)
    LIMIT = 50
    TIMEOUT = 45
    MIN_AVAILABLE_KB = 400_000

    def self.records(question, projects)
      new(question, projects).records
    end

    def self.ready?
      File.executable?(PYTHON) &&
        File.readable?(SCRIPT) &&
        File.readable?(File.join(DIR, "chunks.jsonl")) &&
        File.readable?(File.join(DIR, "vectors.f32")) &&
        File.readable?(File.join(DIR, "model", "onnx", "model_O4.onnx"))
    end

    def initialize(question, projects)
      @question = question.to_s.strip
      @projects = projects
    end

    def records
      return [] if @question.empty? || @projects.empty? || !self.class.ready? || !memory_ok?

      hits = query
      hits.filter_map { |hit| load_visible(hit) }
    rescue StandardError => e
      Rails.logger.info("[redmine_ai_search] vectors skipped: #{e.class}")
      []
    end

    private

    def memory_ok?
      text = File.read("/proc/meminfo")
      available = text[/MemAvailable:\s+(\d+)/, 1].to_i
      available >= MIN_AVAILABLE_KB
    rescue StandardError
      false
    end

    def query
      lock_path = File.join(DIR, "query.lock")
      File.open(lock_path, File::RDWR | File::CREAT, 0o660) do |lock|
        return [] unless lock.flock(File::LOCK_EX | File::LOCK_NB)

        stdout = nil
        Timeout.timeout(TIMEOUT) do
          stdout, status = Open3.capture2(
            PYTHON, SCRIPT,
            "--dir", DIR,
            "--projects", @projects.map(&:id).join(","),
            "--limit", LIMIT.to_s,
            stdin_data: @question
          )
          raise "vector search failed" unless status.success?
        end
        JSON.parse(stdout.to_s)
      end
    end

    def load_visible(hit)
      record = find_record(hit["type"].to_s, hit["id"].to_i)
      return unless visible_to_current?(record)
      return unless @projects.any? { |project| project.id == project_id(record) }

      record
    end

    # 題名を返す前に、Redmine 本体と同じ見え方で判定する。
    def visible_to_current?(record)
      return false if record.nil?
      return record.visible? if record.respond_to?(:visible?)
      return false unless record.is_a?(Changeset)

      project = record.repository&.project
      project && User.current.allowed_to?(:view_changesets, project)
    end

    def find_record(type, id)
      case type
      when "WikiPage" then WikiPage.find_by(id: id)
      when "Issue" then Issue.find_by(id: id)
      when "News" then News.find_by(id: id)
      when "Document" then Document.find_by(id: id)
      when "Message" then Message.find_by(id: id)
      when "Changeset" then Changeset.find_by(id: id)
      when "Project" then Project.find_by(id: id)
      end
    end

    def project_id(record)
      case record
      when WikiPage then record.wiki.project_id
      when Message then record.board.project_id
      when Changeset then record.repository.project_id
      when Project then record.id
      else record.project_id
      end
    end
  end
end
