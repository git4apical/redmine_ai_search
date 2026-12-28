# frozen_string_literal: true

require "fileutils"
require "json"

module RedmineAiSearch
  # 索引の作り直し。画面からは裏で始め、状態をファイルに残す。
  class VectorBuild
    MIN_AVAILABLE_KB = 500_000

    def self.status
      new.status
    end

    def self.running?
      new.running?
    end

    def self.start!
      new.start!
    end

    def self.mark_running!
      new.write_state("running", "text_ai_search_rebuild_running", "pid" => Process.pid)
    end

    def self.mark_done!(chunks)
      new.write_state("done", "text_ai_search_rebuild_done", "chunks" => chunks)
    end

    def self.mark_failed!(message = nil)
      Rails.logger.warn("[redmine_ai_search] vector rebuild failed: #{message}") if message.present?
      new.write_state("failed", "error_ai_search_rebuild_failed")
    end

    def status
      data = read_state
      if data["state"] == "running" && data["pid"].to_i.positive? && !alive?(data["pid"])
        write_state("failed", "error_ai_search_rebuild_stopped")
        data = read_state
      end
      {
        state: data["state"].to_s.presence || "idle",
        message: localized_message(data),
        running: data["state"] == "running"
      }
    end

    def running?
      status[:running]
    end

    def start!
      return fail_now(:error_ai_search_vector_disabled) unless Vectors.enabled?
      return fail_now(:error_ai_search_rebuild_dir) unless ensure_dir
      Vectors.share_dir
      return fail_now(:error_ai_search_rebuild_memory) unless memory_ok?
      return fail_now(:error_ai_search_rebuild_running) if running?

      VectorBuild.mark_running!
      log = File.join(Vectors.dir, "build-ui.log")
      options = {
        chdir: Rails.root.to_s,
        out: [log, "a"],
        err: [:child, :out]
      }
      options[:pgroup] = true unless Gem.win_platform?
      pid = Process.spawn(
        RbConfig.ruby, Rails.root.join("bin/rake").to_s, "redmine_ai_search:build_vectors",
        options
      )
      Process.detach(pid)
      current = read_state
      write_state("running", "text_ai_search_rebuild_running", "pid" => pid) unless %w[done failed].include?(current["state"])
      { ok: true, message: RedmineAiSearch.t(:text_ai_search_rebuild_started), state: "running", running: true }
    rescue StandardError => e
      VectorBuild.mark_failed!(e.message)
      Rails.logger.warn("[redmine_ai_search] vector rebuild #{e.class}")
      { ok: false, message: RedmineAiSearch.t(:error_ai_search_rebuild_start_failed), state: "failed", running: false }
    end

    def write_state(state, message_key, extra = {})
      ensure_dir
      data = extra.merge(
        "state" => state,
        "message_key" => message_key,
        "updated_at" => Time.now.utc.iso8601
      )
      File.write(state_path, JSON.generate(data))
      File.chmod(0o640, state_path)
    rescue StandardError
      nil
    end

    private

    def fail_now(key)
      { ok: false, message: RedmineAiSearch.t(key), state: status[:state], running: running? }
    end

    def localized_message(data)
      key = data["message_key"].to_s
      return data["message"].to_s if key.empty?

      RedmineAiSearch.t(key, chunks: data["chunks"], default: data["message"].to_s)
    end

    def ensure_dir
      FileUtils.mkdir_p(Vectors.dir)
      File.directory?(Vectors.dir) && File.writable?(Vectors.dir)
    rescue StandardError
      false
    end

    def memory_ok?
      available = Vectors.available_memory_kb
      available.nil? || available >= MIN_AVAILABLE_KB
    end

    def alive?(pid)
      pid = pid.to_i
      return false if pid <= 0

      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    rescue StandardError
      true
    end

    def read_state
      return {} unless File.readable?(state_path)

      JSON.parse(File.read(state_path))
    rescue JSON::ParserError
      {}
    end

    def state_path
      File.join(Vectors.dir, "build-ui.json")
    end
  end
end
