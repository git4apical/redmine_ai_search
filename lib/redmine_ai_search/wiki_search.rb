# frozen_string_literal: true

module RedmineAiSearch
  # Redmine の検索窓と同じ検索を単語ごとに行い、関係の深い順に並べる。
  # 見られないページは Redmine 本体が除く。
  class WikiSearch
    MAX_PAGES = 6
    RESERVED = 3 # 質問文の単語だけで選ぶ枠。AI の単語が的外れでも押し出されない
    MAX_HITS = 200
    CHUNK_SIZE = 2000

    Chunk = Struct.new(:page_index, :position, :text)

    attr_reader :pages

    # emphasized: 質問文にそのまま出てくる単語。AI が足した単語より重く数える。
    def initialize(words, projects, emphasized: [])
      @projects = projects
      @emphasized = emphasized
      @weights = {}
      @pages = projects.empty? ? [] : rank(words)
    end

    # ページごとの本文。合計が budget 文字を超えるときは、検索語を多く含む部分だけを選ぶ。
    def texts(budget)
      budget = [budget.to_i, CHUNK_SIZE].max
      chunks = @pages.each_with_index.flat_map do |page, index|
        split(page.content&.text.to_s).each_with_index.map { |text, position| Chunk.new(index, position, text) }
      end
      if chunks.sum { |chunk| chunk.text.size } > budget
        size = 0
        chunks = chunks.sort_by { |chunk| [-score(chunk.text), chunk.page_index, chunk.position] }
                       .take_while { |chunk| (size += chunk.text.size) <= budget }
      end
      grouped = chunks.group_by(&:page_index)
      @pages.each_index.map { |index| (grouped[index] || []).sort_by(&:position).map(&:text).join("\n") }
    end

    private

    # 多くのページに出る単語は軽く、少ないページにだけ出る単語は重く数える。
    def rank(words)
      total = WikiPage.joins(:wiki).where(wikis: { project_id: @projects.map(&:id) }).count
      scores = Hash.new(0.0)
      own_scores = Hash.new(0.0)
      words.each do |word|
        fetcher = Redmine::Search::Fetcher.new(
          word, User.current, ["wiki_pages"], @projects,
          all_words: true, titles_only: false, attachments: "0", open_issues: false, cache: false
        )
        next if fetcher.tokens.empty?

        hits = fetcher.results(0, MAX_HITS)
        next if hits.empty?

        key = RedmineAiSearch.normalize(word)
        @weights[key] = Math.log(1 + (total.to_f / hits.size)) * (@emphasized.include?(word) ? 3 : 1)
        hits.each do |page|
          in_title = RedmineAiSearch.normalize(page.title).include?(key)
          value = @weights[key] * (in_title ? 3 : 1)
          scores[page] += value
          own_scores[page] += value if @emphasized.include?(word)
        end
      end
      best = sort(scores)
      chosen = (sort(own_scores).first(RESERVED) + best).uniq.first(MAX_PAGES)
      best.select { |page| chosen.include?(page) }
    end

    def sort(scores)
      scores.sort_by { |page, value| [-value, page.id] }.map(&:first)
    end

    # 見出しと「第○条」の前で区切り、長い部分はさらに分ける。
    def split(text)
      text.split(/(?=^\#{1,6} |^第[0-9０-９一二三四五六七八九十百]+条)/)
          .flat_map { |part| part.scan(/.{1,#{CHUNK_SIZE}}/m) }
    end

    def score(text)
      normalized = RedmineAiSearch.normalize(text)
      @weights.sum { |word, weight| normalized.include?(word) ? weight : 0 }
    end
  end
end
