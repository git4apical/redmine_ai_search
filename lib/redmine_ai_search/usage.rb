# frozen_string_literal: true

module RedmineAiSearch
  # AI を呼んだ回数。1日分ずつ枠が増え、余りは月内で繰り越す。月が替わると 0 に戻る。
  # daily と monthly は、0 ならその制限をしない（回数は記録する）。
  class Usage
    # 空欄を無制限と取り違えないための値。さくらの AI Engine の無料枠に合わせている。
    DEFAULT_DAILY = 100
    DEFAULT_MONTHLY = 3000

    def initialize(daily, monthly, path: Rails.root.join("files", "redmine_ai_search_usage.json"), now: Time.now.getlocal("+09:00"))
      @now = now
      @path = path
      @daily = (daily.presence || DEFAULT_DAILY).to_i
      @monthly_limit = (monthly.presence || DEFAULT_MONTHLY).to_i
      @so_far = unlimited_if_zero(@daily * now.day)
      @monthly = unlimited_if_zero(@monthly_limit)
    end

    def remaining
      update { |used| used }
    end

    # 今月これまでに数えた回数。月が替わっていれば 0。
    def used
      month = @now.strftime("%Y-%m")
      data = JSON.parse(File.read(@path))
      data["month"] == month ? data["used"].to_i : 0
    rescue Errno::ENOENT, JSON::ParserError
      0
    end

    # 提供元の画面に合わせて、今月の使用回数を手で直す。
    def set_used(count)
      count = [count.to_i, 0].max
      update { |_used| count }
      count
    end

    # どちらかに制限があるときだけ、画面に出す。
    def limited?
      @so_far.finite? || @monthly.finite?
    end

    # いま止めている上限。1日分の積み上げと月の上限のうち、小さいほう。
    def cap
      value = [@so_far, @monthly].min
      value.finite? ? value.to_i : nil
    end

    def limit_hint
      daily = @daily.zero? ? RedmineAiSearch.t(:text_ai_search_limit_daily_none) : RedmineAiSearch.t(:text_ai_search_limit_daily, count: @daily)
      monthly = @monthly_limit.zero? ? RedmineAiSearch.t(:text_ai_search_limit_monthly_none) : RedmineAiSearch.t(:text_ai_search_limit_monthly, count: @monthly_limit)
      "#{daily} #{monthly}"
    end

    def take!
      update do |used|
        raise Exhausted, RedmineAiSearch.t(:error_ai_search_monthly_exhausted) if used >= @monthly
        raise Exhausted, RedmineAiSearch.t(:error_ai_search_daily_exhausted) if used >= @so_far

        used + 1
      end
    end

    private

    def unlimited_if_zero(number)
      number.zero? ? Float::INFINITY : number
    end

    # 同時に呼ばれても数え漏れないよう、ファイルをロックして読み書きする。残り回数を返す。
    def update
      month = @now.strftime("%Y-%m")
      File.open(@path, File::RDWR | File::CREAT, 0o600) do |file|
        file.flock(File::LOCK_EX)
        data = begin
          JSON.parse(file.read)
        rescue JSON::ParserError
          {}
        end
        used = yield(data["month"] == month ? data["used"].to_i : 0)
        file.rewind
        file.write(JSON.generate("month" => month, "used" => used))
        file.flush
        file.truncate(file.pos)
        [@so_far, @monthly].min - used
      end
    end
  end
end
