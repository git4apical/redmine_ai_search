# frozen_string_literal: true

module RedmineAiSearch
  # 質問 → 検索語(AI 1回目) → プロジェクト内の検索 → 回答(AI 2回目)。
  # AI が使えなくても、見つかった項目の一覧は返す。
  class Answerer
    MAX_WORDS = 8
    MAX_TITLES = 200
    MAX_HEADINGS = 8
    WIKI_LEAD = 400
    MAX_CATALOG = 32_000
    MAX_CONCURRENT = 2 # AI の返事待ちで Redmine 全体が詰まらないようにする
    FORMAT_NOTE = "\nReturn only the specified JSON. Do not add an explanation."
    # 会話の言い回し。本文の検索語にはしない。
    COLLOQUIAL = /どうなって|どうしたら|どうすれば|どうする|んだっけ|んだろう|でしょうか|ですか|ますか|教えて|ください|お願い|なのか|とは\z/
    GRAMMAR = /\A(?:して|した|してる|しない|ある|いる|なる|ない|から|ので|ため|とき|など|よう)\z/
    # 英語の質問でよく出る語。検索語にも、質問文の強調にも使わない。
    ENGLISH_STOP = /\A(?:an|the|and|or|but|if|of|at|by|for|with|about|to|from|in|on|into|is|are|was|were|be|been|being|am|do|does|did|can|could|should|would|will|shall|may|might|must|have|has|had|what|which|who|whom|whose|where|when|why|how|this|that|these|those|it|its|as|than|then|so|not)\z/i

    def initialize(question, projects, client: nil)
      @question = question
      @projects = projects
      @settings = RedmineAiSearch.settings
      @client = client || ChatClient.new(@settings, Usage.new(@settings["daily_calls"], @settings["monthly_calls"]))
      @notice = nil
    end

    def call
      with_slot do |free|
        @notice = RedmineAiSearch.t(:text_ai_search_busy) unless free
        search = search_records
        search = retry_search(search) if search.records.empty? && @notice.nil?
        vectors = Vectors.new(@question, @projects)
        search.add_records(vectors.records)
        payload = if search.records.empty?
                    result(search, message: RedmineAiSearch.t(:text_ai_search_not_found))
                  elsif @notice
                    result(search, message: list_only(@notice))
                  else
                    begin
                      answer(search)
                    rescue Unavailable => e
                      result(search, message: list_only(e.message))
                    end
                  end
        payload[:vector_message] = RedmineAiSearch.t(:text_ai_search_vector_skipped) if vectors.skip_reason
        payload
      end
    end

    private

    # AI が選ぶ単語は毎回変わるので、質問文の単語も必ず使う。
    def search_records
      @tried_words = ai_words
      run_search(@tried_words)
    end

    # 何も見つからないときだけ、外れた言葉を渡して検索語を選び直す。
    def retry_search(search)
      words = ai_words(previous: (simple_words + Array(@tried_words)).uniq)
      return search if (words - Array(@tried_words)).empty?

      Rails.logger.info("[redmine_ai_search] retry")
      run_search(words)
    end

    def run_search(extra)
      list = (simple_words + extra).uniq
      Rails.logger.info("[redmine_ai_search] words=#{list.join(' ')}")
      Search.new(list, @projects, emphasized: simple_words)
    end

    # AI が遅い、または失敗したときは空。質問文の単語だけで検索を続ける。
    # 時間切れや失敗のときは、同じモデルで1回だけ仕切り直す。
    def ai_words(previous: nil)
      return [] if @notice

      model = @settings["word_model"].to_s
      options = model.include?("gpt-oss") ? { reasoning_effort: "low" } : {}
      prompt = word_prompt
      retried = false
      begin
        reply = @client.ask(prompt, word_message(previous),
                            model: model, timeout: word_timeout, options: options)
        list = parse(reply, /\[.*\]/m)
        raise Malformed, RedmineAiSearch.t(:error_ai_search_malformed) unless list.is_a?(Array)

        list.grep(String).flat_map(&:split).filter_map { |word| content_word(word) }.uniq.first(MAX_WORDS)
      rescue Exhausted => e
        @notice = e.message
        []
      rescue Unusable
        []
      rescue Unavailable => e
        return [] if retried

        retried = true
        sleep e.wait if e.is_a?(RateLimited)
        prompt = word_prompt + FORMAT_NOTE if e.is_a?(Malformed)
        retry
      end
    end

    # 質問文にそのまま出てくる単語。漢字、かな、英数字の続きを抜き出す。
    # 空白のない短い質問は、その文字列自体も検索語にする。
    def simple_words
      words = @question.scan(/[\p{Han}々ヶ]{2,}|[\p{Hiragana}ー]{2,}|[\p{Katakana}ー]{2,}|[A-Za-z0-9]{2,}/)
      words = words.filter_map { |word| content_word(word) }
      raw = @question.strip
      words.unshift(raw) if raw.size.between?(2, 20) && raw !~ /\s/ && !colloquial?(raw)
      words.uniq.first(MAX_WORDS)
    end

    # ひらがなの語尾の助詞を外し、会話の言い回しは捨てる。
    def content_word(word)
      text = word.to_s.strip
      text = text.sub(/[のはをがにへとも]\z/, "") if text.match?(/\A[\p{Hiragana}ー]+\z/)
      return if text.size < 2 || colloquial?(text) || text.match?(GRAMMAR) || text.match?(ENGLISH_STOP)

      text
    end

    def colloquial?(text)
      text.to_s.match?(COLLOQUIAL)
    end

    # 検索語を選ぶ材料。Wiki は見出しと冒頭まで渡し、チケットは件名だけにする。
    def word_message(previous)
      text = +"質問: #{@question}\n\n#{source_catalog}"
      if previous
        text << "\n\nThese words found nothing: #{previous.join(', ')}."
        text << "\nChoose different words that appear in the materials. Do not repeat the failed words."
      end
      text
    end

    def source_catalog
      @source_catalog ||= begin
        parts = []
        notes = wiki_notes
        parts << "Wiki:\n#{notes.join("\n\n")}" if notes.any?
        subjects = issue_subjects
        parts << "Issue subjects:\n#{subjects.join("\n")}" if subjects.any?
        text = parts.join("\n\n")
        text.length > MAX_CATALOG ? text[0, MAX_CATALOG] : text
      end
    end

    def wiki_notes
      wiki_ids = @projects.select { |project| project.module_enabled?(:wiki) && User.current.allowed_to?(:view_wiki_pages, project) }.map(&:id)
      return [] if wiki_ids.empty?

      WikiPage.joins(:wiki).preload(:content).where(wikis: { project_id: wiki_ids }).order(id: :desc).limit(MAX_TITLES).filter_map do |page|
        next unless page.visible?

        body = page.content&.text.to_s
        headings = body.scan(/^(?:\#{1,6}[ \t]+|h[1-6]\.[ \t]*)(.+)$/i).flatten.map { |line| line.to_s.strip }.reject(&:empty?).first(MAX_HEADINGS)
        lead = body.gsub(/\s+/, " ").strip[0, WIKI_LEAD].to_s
        lines = ["Title: #{page.title}"]
        lines << "Headings: #{headings.join(' / ')}" if headings.any?
        lines << "Opening: #{lead}" if lead.present?
        lines.join("\n")
      end
    end

    def issue_subjects
      issue_ids = @projects.select { |project| project.module_enabled?(:issue_tracking) && User.current.allowed_to?(:view_issues, project) }.map(&:id)
      return [] if issue_ids.empty?

      Issue.visible.where(project_id: issue_ids).order(id: :desc).limit(MAX_TITLES).pluck(:subject)
    end

    def answer(search)
      texts = search.texts(@settings["text_budget"])
      materials = search.records.each_with_index.map { |record, i| "【資料#{i + 1}】#{record.event_title}\n#{texts[i]}" }
      reply = ask_answer("#{materials.join("\n\n")}\n\n質問: #{@question}")

      text = reply["answer"].to_s.strip
      if reply["found"] != true || text.empty?
        return result(search, message: RedmineAiSearch.t(:text_ai_search_unanswered)).merge(unanswered: true)
      end

      quotes = verified_quotes(reply["quotes"], search.records, texts)
      warning = RedmineAiSearch.t(:text_ai_search_quotes_unverified) if quotes.empty?
      result(search, answer: text, quotes: quotes, message: warning)
    end

    # 時間切れや失敗のときは、同じモデルで1回だけ仕切り直す。
    def ask_answer(user)
      prompt = answer_prompt
      retried = false
      begin
        reply = parse(@client.ask(prompt, user, model: @settings["answer_model"].to_s,
                                                timeout: @settings["answer_timeout"].to_i.clamp(5, 60)), /\{.*\}/m)
        raise Malformed, RedmineAiSearch.t(:error_ai_search_malformed) unless reply.is_a?(Hash)

        reply
      rescue Unusable
        raise
      rescue Unavailable => e
        raise if retried

        retried = true
        sleep e.wait if e.is_a?(RateLimited)
        prompt = answer_prompt + FORMAT_NOTE if e.is_a?(Malformed)
        retry
      end
    end

    def word_timeout
      seconds = @settings["word_timeout"].to_i
      seconds = 15 if seconds <= 0
      seconds.clamp(5, 60)
    end

    def word_prompt
      RedmineAiSearch.prompt(@settings, "word_prompt", RedmineAiSearch::DEFAULT_WORD_PROMPT)
    end

    def answer_prompt
      RedmineAiSearch.prompt(@settings, "answer_prompt", RedmineAiSearch::DEFAULT_ANSWER_PROMPT)
    end

    # AI が書き写した文が本当に原文にあるかを確かめ、ないものは捨てる。
    def verified_quotes(quotes, records, texts)
      Array(quotes).filter_map do |quote|
        next unless quote.is_a?(Hash)

        index = quote["page"].to_i - 1
        text = quote["text"].to_s.strip
        key = RedmineAiSearch.normalize(text)
        next if index.negative? || records[index].nil? || key.size < 5
        next unless RedmineAiSearch.normalize(texts[index]).include?(key)

        { page: records[index], text: text }
      end.first(3)
    end

    def parse(reply, pattern)
      JSON.parse(reply[pattern].to_s)
    rescue JSON::ParserError
      nil
    end

    def result(search, answer: nil, quotes: [], message: nil)
      { answer: answer, quotes: quotes, pages: search.records, message: message }
    end

    def list_only(prefix)
      [prefix, RedmineAiSearch.t(:text_ai_search_list_only)].compact.join(" ")
    end

    def with_slot
      MAX_CONCURRENT.times do |i|
        File.open(Rails.root.join("tmp", "redmine_ai_search_#{i}.lock"), File::RDWR | File::CREAT, 0o600) do |file|
          return yield(true) if file.flock(File::LOCK_EX | File::LOCK_NB)
        end
      end
      yield(false)
    end
  end
end
