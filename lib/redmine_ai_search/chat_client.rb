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
      @style = settings["api_style"].to_s == "responses" ? "responses" : "chat"
    end

    attr_reader :style

    # timeout 秒で返事がなければ打ち切る。
    # Chat Completions の受け口がなければ、Responses を試す。
    def ask(system, user, model:, timeout:, options: {})
      raise Unusable, RedmineAiSearch.t(:error_ai_search_no_api_key) if @key.empty?

      @usage.take!
      started = Time.now
      response = post_ask(@style, system, user, model, timeout, options)
      if @style == "chat" && endpoint_missing?(response)
        @style = "responses"
        response = post_ask(@style, system, user, model, timeout, options)
      end
      seconds = (Time.now - started).round(1)
      unless response.is_a?(Net::HTTPSuccess)
        Rails.logger.warn("[redmine_ai_search] #{model} HTTP #{response.code} #{seconds}s: #{response.body.to_s.first(300)}")
        raise error_for(response)
      end

      body = JSON.parse(response.body)
      Rails.logger.info("[redmine_ai_search] #{model} #{@style} #{seconds}s " \
                        "in=#{token_count(body, 'prompt_tokens', 'input_tokens')} " \
                        "out=#{token_count(body, 'completion_tokens', 'output_tokens')}")
      RedmineAiSearch.remember_api_style(@style, @base)
      reply_text(body).sub(%r{\A.*</think>}m, "")
    rescue *NETWORK_ERRORS => e
      Rails.logger.warn("[redmine_ai_search] #{model} #{e.class}: #{e.message}")
      raise Unavailable, RedmineAiSearch.t(:error_ai_search_timeout)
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

    def post_ask(style, system, user, model, timeout, options)
      path = style == "responses" ? "responses" : "chat/completions"
      request = Net::HTTP::Post.new(URI("#{@base}/#{path}"), "Content-Type" => "application/json")
      request.body = JSON.generate(ask_body(style, system, user, model, options))
      send_request(request, timeout)
    end

    def ask_body(style, system, user, model, options)
      effort = options[:reasoning_effort] || options["reasoning_effort"]
      if style == "responses"
        body = {
          model: model,
          instructions: system,
          input: user,
          max_output_tokens: 8000,
          store: false
        }
        body[:reasoning] = { effort: effort } if effort
        body
      else
        {
          model: model,
          messages: [{ role: "system", content: system }, { role: "user", content: user }],
          max_tokens: 8000
        }.merge(options)
      end
    end

    def reply_text(body)
      text = body.dig("choices", 0, "message", "content").to_s
      return text unless text.empty?

      Array(body["output"]).each do |item|
        next unless item.is_a?(Hash) && item["type"] == "message"

        Array(item["content"]).each do |part|
          next unless part.is_a?(Hash)

          value = part["text"].to_s
          return value unless value.empty?
        end
      end
      body["output_text"].to_s
    end

    def token_count(body, chat_key, responses_key)
      body.dig("usage", chat_key) || body.dig("usage", responses_key)
    end

    # モデル名の誤りによる 404 では、呼び方を切り替えない。
    def endpoint_missing?(response)
      return false unless response && %w[404 405].include?(response.code)

      response.body.to_s !~ /model_not_found|does not exist|model .* not found/i
    end

    # 待つ秒数はサーバの指示に従う。指示がなければ 5 秒、長くても 10 秒。
    def error_for(response)
      if response.code == "429"
        wait = response["Retry-After"].to_i
        return RateLimited.new(RedmineAiSearch.t(:error_ai_search_rate_limited), wait.positive? ? [wait, 10].min : 5)
      end

      (response.code.start_with?("4") ? Unusable : Unavailable).new(RedmineAiSearch.t(:error_ai_search_api, code: response.code))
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
