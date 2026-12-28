# frozen_string_literal: true

require "json"
require "open3"
require "pathname"
require "timeout"

module RedmineAiSearch
  # 通常検索に足りない項目を、ベクトル検索で足す。
  # 手元の e5-small / e5-base、または外の埋め込み API を使う。
  # 索引やモデルが無いとき、設定と索引が違うとき、メモリが足りないときは何もしない。
  # 候補は多めに取り、見られない項目は題名を出す前に除く。
  class Vectors
    DIR = "/opt/redmine-ai-search"
    SEARCH_SCRIPT = File.expand_path("vector_search.py", __dir__)
    BUILD_SCRIPT = File.expand_path("build_vectors.py", __dir__)
    LIMIT = 50
    TIMEOUT = 45
    MIN_AVAILABLE_KB = 400_000
    LOCAL_MODELS = {
      "small" => { "name" => "multilingual-e5-small", "dim" => 384 },
      "base" => { "name" => "multilingual-e5-base", "dim" => 768 }
    }.freeze

    def self.records(question, projects)
      new(question, projects).records
    end

    def self.settings
      RedmineAiSearch.settings
    end

    def self.enabled?
      settings["vector_enabled"].to_s != "0"
    end

    def self.source
      value = settings["vector_source"].to_s
      %w[small base api].include?(value) ? value : "small"
    end

    def self.dir
      normalize_dir(settings["vector_dir"])
    end

    def self.normalize_dir(value)
      raw = value.to_s.strip.presence || DIR
      path = Pathname.new(raw)
      (path.absolute? ? path : Rails.root.join(path)).to_s
    end

    def self.available_memory_kb
      return unless File.readable?("/proc/meminfo")

      value = File.read("/proc/meminfo")[/MemAvailable:\s+(\d+)/, 1]
      value&.to_i
    rescue StandardError
      nil
    end

    def self.python
      [
        File.join(dir, "venv", "bin", "python"),
        File.join(dir, "venv", "bin", "python3"),
        File.join(dir, "venv", "Scripts", "python.exe")
      ].find { |path| File.executable?(path) }
    end

    def self.local?
      source != "api"
    end

    def self.model_name
      return settings["vector_api_model"].to_s.strip if source == "api"

      LOCAL_MODELS.fetch(source)["name"]
    end

    def self.model_dim
      return index["dim"].to_i if source == "api"

      LOCAL_MODELS.fetch(source)["dim"]
    end

    def self.index
      path = File.join(dir, "index.json")
      return {} unless File.readable?(path)

      JSON.parse(File.read(path))
    rescue JSON::ParserError
      {}
    end

    def self.onnx_path
      folder = File.join(dir, "model", "onnx")
      %w[model_O4.onnx model.onnx].each do |name|
        path = File.join(folder, name)
        return path if File.readable?(path)
      end
      Dir.glob(File.join(folder, "*.onnx")).find { |path| File.readable?(path) }
    end

    def self.ready?
      status[:ok]
    end

    def self.status
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_disabled) } unless enabled?
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_rebuilding) } if VectorBuild.running?
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_dir_missing) } unless File.directory?(dir)
      share_dir
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_lock) } unless lock_usable?
      return api_status unless local?

      local_status
    end

    # 画面の Redmine は apache で動く。確認などで root が動かしても、ファイルは apache に渡す。
    def self.runtime_uid
      File.stat(Rails.root.join("tmp")).uid
    rescue StandardError
      File.stat(Rails.root).uid
    end

    def self.share_dir
      path = dir
      return unless File.directory?(path)

      stat = File.stat(path)
      return unless Process.euid.zero? || stat.uid == Process.euid

      File.chmod((stat.mode & 0o7777) | 0o2070, path)
    rescue StandardError
      nil
    end

    def self.share_path(path, mode)
      return unless File.exist?(path)

      dir_gid = File.stat(File.dirname(path)).gid
      stat = File.stat(path)
      uid = Process.euid.zero? ? runtime_uid : stat.uid
      return unless Process.euid.zero? || stat.uid == Process.euid

      File.chown(uid, dir_gid, path) if stat.uid != uid || stat.gid != dir_gid
      File.chmod(mode, path)
    rescue StandardError
      nil
    end

    def self.lock_usable?
      path = File.join(dir, "query.lock")
      return true unless File.exist?(path)

      share_path(path, 0o660)
      File.readable?(path) && File.writable?(path)
    end

    def self.local_status
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_python_missing) } unless python
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_script_missing) } unless File.readable?(SEARCH_SCRIPT)
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_model_missing) } unless onnx_path && File.readable?(File.join(dir, "model", "onnx", "tokenizer.json"))
      return index_status
    end

    def self.api_status
      client = EmbeddingClient.new(settings)
      return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_api_incomplete) } unless client.ready?

      index_status
    end

    def self.index_status
      info = index
      chunks = info["chunks"].to_i
      model = info["model"].to_s
      dim = info["dim"].to_i
      unless File.readable?(File.join(dir, "chunks.jsonl")) && File.readable?(File.join(dir, "vectors.f32")) && chunks.positive?
        return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_index_missing) }
      end
      if model != model_name || (local? && dim != model_dim) || dim <= 0
        return { ok: false, message: RedmineAiSearch.t(:error_ai_search_vector_index_mismatch) }
      end

      { ok: true, message: RedmineAiSearch.t(:text_ai_search_vector_ready, model: model, chunks: chunks), model: model, dim: dim, chunks: chunks }
    end

    attr_reader :skip_reason

    def initialize(question, projects)
      @question = question.to_s.strip
      @projects = projects
      @skip_reason = nil
    end

    def records
      @skip_reason = nil
      return [] if @question.empty? || @projects.empty?
      unless self.class.enabled?
        return []
      end
      unless self.class.ready?
        @skip_reason = :unavailable
        return []
      end
      unless memory_ok?
        @skip_reason = :memory
        Rails.logger.info("[redmine_ai_search] vectors skipped: memory")
        return []
      end

      hits = query
      if hits == :busy
        @skip_reason = :busy
        Rails.logger.info("[redmine_ai_search] vectors skipped: busy")
        return []
      end
      hits.filter_map { |hit| load_visible(hit) }
    rescue StandardError => e
      @skip_reason = :error
      Rails.logger.info("[redmine_ai_search] vectors skipped: #{e.class}")
      []
    end

    private

    def memory_ok?
      available = self.class.available_memory_kb
      available.nil? || available >= MIN_AVAILABLE_KB
    end

    def query
      self.class.share_dir
      lock_path = File.join(self.class.dir, "query.lock")
      File.open(lock_path, File::RDWR | File::CREAT, 0o660) do |lock|
        self.class.share_path(lock_path, 0o660)
        return :busy unless lock.flock(File::LOCK_EX | File::LOCK_NB)

        self.class.local? ? local_query : api_query
      end
    end

    def local_query
      stdout = nil
      Timeout.timeout(TIMEOUT) do
        stdout, status = Open3.capture2(
          self.class.python, SEARCH_SCRIPT,
          "--dir", self.class.dir,
          "--projects", @projects.map(&:id).join(","),
          "--limit", LIMIT.to_s,
          "--dim", self.class.model_dim.to_s,
          stdin_data: @question
        )
        raise "vector search failed" unless status.success?
      end
      JSON.parse(stdout.to_s)
    end

    def api_query
      vector = EmbeddingClient.new(self.class.settings).embed([@question], kind: "query", timeout: TIMEOUT).first
      rank(vector)
    end

    def rank(query_vector)
      dir = self.class.dir
      dim = query_vector.size
      chunks = File.readlines(File.join(dir, "chunks.jsonl"), chomp: true).map { |line| JSON.parse(line) }
      data = File.binread(File.join(dir, "vectors.f32"))
      raise "vector size mismatch" unless dim.positive? && data.bytesize == chunks.size * dim * 4

      allowed = @projects.map(&:id)
      best = {}
      chunks.each_with_index do |chunk, index|
        project_id = chunk["project_id"].to_i
        next unless allowed.include?(project_id)

        values = data.byteslice(index * dim * 4, dim * 4).unpack("e#{dim}")
        score = 0.0
        dim.times { |offset| score += values[offset] * query_vector[offset] }
        key = [chunk["type"].to_s, chunk["id"].to_i]
        best[key] = score if best[key].nil? || score > best[key]
      end
      best.sort_by { |key, score| [-score, key[0], key[1]] }.first(LIMIT).map do |key, score|
        { "type" => key[0], "id" => key[1], "score" => score }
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
