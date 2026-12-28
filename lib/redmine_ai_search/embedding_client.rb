# frozen_string_literal: true

require "json"
require "net/http"
require "timeout"

module RedmineAiSearch
  # OpenAI 互換の /embeddings を呼ぶ。チャットの利用回数には数えない。
  class EmbeddingClient
    NETWORK_ERRORS = [JSON::ParserError, SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError].freeze
    BATCH = 4

    def initialize(settings)
      url = settings["vector_api_url"].to_s.strip
      url = settings["base_url"].to_s.strip if url.empty?
      @base = url.chomp("/")
      @key = settings["api_password"].to_s.strip
      @model = settings["vector_api_model"].to_s.strip
    end

    attr_reader :model

    def ready?
      @base.present? && @key.present? && @model.present?
    end

    def embed(texts, kind:, timeout:)
      raise Unusable, RedmineAiSearch.t(:error_ai_search_embedding_incomplete) unless ready?

      texts.each_slice(BATCH).flat_map { |batch| embed_batch(batch, kind, timeout) }
    end

    private

    def embed_batch(texts, kind, timeout)
      request = Net::HTTP::Post.new(URI("#{@base}/embeddings"), "Content-Type" => "application/json")
      request["Authorization"] = "Bearer #{@key}"
      request.body = JSON.generate(model: @model, input: texts.map { |text| prefixed(kind, text) })
      response = send_request(request, timeout)
      raise Unavailable, RedmineAiSearch.t(:error_ai_search_embedding_api, code: response.code) unless response.is_a?(Net::HTTPSuccess)

      rows = Array(JSON.parse(response.body)["data"]).sort_by { |row| row["index"].to_i }
      raise Malformed, RedmineAiSearch.t(:error_ai_search_embedding_malformed) unless rows.size == texts.size

      rows.map { |row| normalize(Array(row["embedding"]).map(&:to_f)) }
    rescue *NETWORK_ERRORS => e
      Rails.logger.warn("[redmine_ai_search] embeddings #{e.class}")
      raise Unavailable, RedmineAiSearch.t(:error_ai_search_embedding_timeout)
    end

    def prefixed(kind, text)
      return text unless @model.match?(/e5/i)

      "#{kind}: #{text}"
    end

    def normalize(vector)
      norm = Math.sqrt(vector.sum { |value| value * value })
      return vector if norm <= 0

      vector.map { |value| value / norm }
    end

    def send_request(request, timeout)
      uri = request.uri
      Timeout.timeout(timeout) do
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                        open_timeout: timeout, read_timeout: timeout, max_retries: 0) { |http| http.request(request) }
      end
    end
  end
end
