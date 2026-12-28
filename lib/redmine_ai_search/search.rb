# frozen_string_literal: true

module RedmineAiSearch
  # Redmine の検索と同じ対象を単語ごとに探し、関係の深い順に並べる。
  # 見られないチケットやページは Redmine 本体が除く。添付ファイルの中身は見ない。
  class Search
    MAX_RECORDS = 6
    VECTOR_EXTRA = 2 # 通常検索の後ろに足す、ベクトル検索だけの件数
    RESERVED = 3 # 質問文の単語だけで選ぶ枠。AI の単語が的外れでも押し出されない
    MAX_CANDIDATES = 24 # 本文を読んで並べ直す件数
    MAX_HITS = 200
    MAX_PAIRS = 15
    CHUNK_SIZE = 2000
    PART = /\A(?:[\p{Han}々ヶ]{2,}|[\p{Hiragana}ー]{2,}|[\p{Katakana}ー]{2,}|[A-Za-z0-9]{2,})\z/

    Chunk = Struct.new(:record_index, :position, :text)

    attr_reader :records

    # emphasized: 質問文にそのまま出てくる単語。AI が足した単語より重く数える。
    def initialize(words, projects, emphasized: [])
      @projects = projects
      @emphasized = emphasized
      @weights = {}
      @vector_records = []
      @records = projects.empty? ? [] : rank(words)
    end

    # 通常検索の結果は残し、ベクトル検索だけが見つけた項目を後ろに足す。
    def add_records(extra)
      room = @records.empty? ? MAX_RECORDS : VECTOR_EXTRA
      extra.each do |record|
        break if room <= 0
        next if record.nil? || @records.include?(record)

        @records << record
        @vector_records << record
        room -= 1
      end
      @records
    end

    # 項目ごとの本文。合計が budget 文字を超えるときは、検索語を多く含む部分だけを選ぶ。
    def texts(budget)
      budget = [budget.to_i, CHUNK_SIZE].max
      chunks = @records.each_with_index.flat_map do |record, index|
        split(body(record)).each_with_index.map { |text, position| Chunk.new(index, position, text) }
      end
      if chunks.sum { |chunk| chunk.text.size } > budget
        size = 0
        chunks = chunks.sort_by { |chunk| [-score(chunk.text), chunk.record_index, chunk.position] }
                       .take_while { |chunk| (size += chunk.text.size) <= budget }
      end
      grouped = chunks.group_by(&:record_index)
      @records.each_with_index.map do |record, index|
        text = (grouped[index] || []).sort_by(&:position).map(&:text).join("\n")
        text = body(record).to_s[0, CHUNK_SIZE] if text.empty? && @vector_records.include?(record)
        text
      end
    end

    private

    # 多くの項目に出る単語は軽く、少ない項目にだけ出る単語は重く数える。
    # 質問の単語は、離れて書かれていても同じ項目にあれば組み合わせて探す。
    def rank(words)
      types = RedmineAiSearch.search_types(@projects)
      return [] if types.empty?

      pairs = pair_words(@emphasized)
      words = (words + pairs).uniq
      total = corpus_size
      scores = Hash.new(0.0)
      own_scores = Hash.new(0.0)
      words.each do |word|
        fetcher = Redmine::Search::Fetcher.new(
          word, User.current, types, @projects,
          all_words: true, titles_only: false, attachments: "0", open_issues: false, cache: false
        )
        next if fetcher.tokens.empty?

        hits = fetcher.results(0, MAX_HITS)
        next if hits.empty?

        key = RedmineAiSearch.normalize(word)
        own = @emphasized.include?(word) || pairs.include?(word)
        @weights[word] = Math.log(1 + (total.to_f / hits.size)) * (own ? 3 : 1)
        hits.each do |record|
          in_title = RedmineAiSearch.normalize(title_of(record)).include?(key)
          value = @weights[word] * (in_title ? 3 : 1)
          scores[record] += value
          own_scores[record] += value if own
        end
      end
      pool = (sort(own_scores).first(RESERVED) + sort(scores).first(MAX_CANDIDATES)).uniq
      best = sort(pool.to_h { |record| [record, scores[record] + body_score(record)] })
      chosen = (sort(own_scores).first(RESERVED) + best).uniq.first(MAX_RECORDS)
      best.select { |record| chosen.include?(record) }
    end

    # 題名だけでなく、見られる本文に検索語がそろっている項目を上げる。
    def body_score(record)
      text = RedmineAiSearch.normalize(body(record))
      @weights.sum { |word, weight| matches?(text, word) ? weight : 0 }
    end

    def corpus_size
      ids = @projects.map(&:id)
      size = Issue.where(project_id: ids).count +
             WikiPage.joins(:wiki).where(wikis: { project_id: ids }).count
      size < 1 ? 1 : size
    end

    def sort(scores)
      scores.sort_by { |record, value| [-value, record.class.name, record.id] }.map(&:first)
    end

    def title_of(record)
      record.respond_to?(:event_title) ? record.event_title.to_s : record.to_s
    end

    # AI に渡す本文。チケットは見られる注記だけを足す。
    def body(record)
      case record
      when WikiPage
        record.content&.text.to_s
      when Issue
        issue_text(record)
      when Document
        [record.title, record.description].compact.join("\n")
      when News
        [record.title, record.summary, record.description].compact.join("\n")
      when Message
        [record.subject, record.content].compact.join("\n")
      when Changeset
        record.comments.to_s
      when Project
        [record.name, record.identifier, record.description].compact.join("\n")
      else
        title_of(record)
      end
    end

    def issue_text(issue)
      parts = [issue.subject, issue.description]
      issue.visible_custom_field_values.each do |value|
        text = Array(value.value).reject(&:blank?).join(" ")
        parts << "#{value.custom_field.name}: #{text}" if text.present?
      end
      notes = issue.journals.visible.where.not(notes: [nil, ""]).order(:id).pluck(:notes)
      parts.concat(notes)
      parts.compact.join("\n")
    end

    # 見出しと「第○条」の前で区切り、長い部分はさらに分ける。
    def split(text)
      text.split(/(?=^\#{1,6} |^第[0-9０-９一二三四五六七八九十百]+条)/)
          .flat_map { |part| part.scan(/.{1,#{CHUNK_SIZE}}/m) }
    end

    # 質問文の単語を2つずつ組む。題名が短くても、本文に両方ある項目を拾う。
    def pair_words(words)
      parts = words.map(&:to_s).uniq.select { |word| word.match?(PART) }
      parts.combination(2).first(MAX_PAIRS).map { |left, right| "#{left} #{right}" }
    end

    def score(text)
      normalized = RedmineAiSearch.normalize(text)
      @weights.sum { |word, weight| matches?(normalized, word) ? weight : 0 }
    end

    def matches?(normalized, word)
      parts = word.to_s.split
      return normalized.include?(RedmineAiSearch.normalize(word)) if parts.size < 2

      parts.all? { |part| normalized.include?(RedmineAiSearch.normalize(part)) }
    end
  end
end
