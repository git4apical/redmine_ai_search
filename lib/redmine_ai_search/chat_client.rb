# frozen_string_literal: true

require "net/http"

module RedmineAiSearch
  # OpenAI 互換の API を呼ぶ。
  class ChatClient
    NETWORK_ERRORS = [JSON::ParserError, SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError].freeze
    NOT_CHAT = /whisper|embedding|e5-/i # 文章を作らないモデル

    def initialize(settings, usage)
      @base = settings["base_url"].to_s.strip.chomp("/")
      @key = settings["api_password"].to_s.strip
      @usage = usage
    end

    # timeout 秒で返事がなければ打ち切る。
    def ask(system, user, model:, timeout:, options: {})
      raise Unusable, "AIのAPIキーが設定されていません。" if @key.empty?

      @usage.take!
      request = Net::HTTP::Post.new(URI("#{@base}/chat/completions"), "Content-Type" => "application/json")
      request.body = JSON.generate({
        model: model,
        messages: [{ role: "system", content: system }, { role: "user", content: user }],
        max_tokens: 8000
      }.merge(options))
      started = Time.now
      response = send_request(request, timeout)
      seconds = (Time.now - started).round(1)
      unless response.is_a?(Net::HTTPSuccess)
        Rails.logger.warn("[redmine_ai_search] #{model} HTTP #{response.code} #{seconds}s: #{response.body.to_s.first(300)}")
        raise error_for(response)
      end

      body = JSON.parse(response.body)
      Rails.logger.info("[redmine_ai_search] #{model} #{seconds}s " \
                        "in=#{body.dig('usage', 'prompt_tokens')} out=#{body.dig('usage', 'completion_tokens')}")
      body.dig("choices", 0, "message", "content").to_s.sub(%r{\A.*</think>}m, "")
    rescue *NETWORK_ERRORS => e
      Rails.logger.warn("[redmine_ai_search] #{model} #{e.class}: #{e.message}")
      raise Unavailable, "AIから時間内に回答がありませんでした。"
    end

    # 文章を作るモデルの名前。取得できなければ空。
    def models
      return [] if @key.empty?

      response = send_request(Net::HTTP::Get.new(URI("#{@base}/models")), 5)
      return [] unless response.is_a?(Net::HTTPSuccess)

      Array(JSON.parse(response.body)["data"]).filter_map { |model| model["id"] }.grep_v(NOT_CHAT).sort
    rescue *NETWORK_ERRORS, URI::InvalidURIError => e
      Rails.logger.warn("[redmine_ai_search] models #{e.class}: #{e.message}")
      []
    end

    private

    # 待つ秒数はサーバの指示に従う。指示がなければ 5 秒、長くても 10 秒。
    def error_for(response)
      if response.code == "429"
        wait = response["Retry-After"].to_i
        return RateLimited.new("AIが混み合っています。数分後にもう一度お試しください。", wait.positive? ? [wait, 10].min : 5)
      end

      (response.code.start_with?("4") ? Unusable : Unavailable).new("AIがエラーを返しました（#{response.code}）。")
    end

    def send_request(request, timeout)
      uri = request.uri
      request["Authorization"] = "Bearer #{@key}"
      Timeout.timeout(timeout) do
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                        open_timeout: timeout, read_timeout: timeout, max_retries: 0) { |http| http.request(request) }
      end
    end
  end
end
