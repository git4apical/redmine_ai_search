# frozen_string_literal: true

# プロジェクト内を検索し、見つかった本文だけを根拠に AI が答える。DB の表は追加しない。
# 外すときは、このフォルダを plugins から移して Redmine を再起動する。
require_relative "lib/redmine_ai_search"

Redmine::Plugin.register :redmine_ai_search do
  name "Redmine AI Search"
  author "Shinsuke Kawano"
  author_url "https://github.com/git4apical"
  description "Searches issues, wiki pages, and similar records, then answers from the found text only."
  version "0.3.19"
  requires_redmine version_or_higher: "6.0.0"

  # APIキーの項目名に password を含めるのは、Redmine が操作ログで自動的に伏せる名前だから。
  settings partial: "settings/redmine_ai_search", default: {
    "base_url" => "https://api.ai.sakura.ad.jp/v1",
    "api_style" => "chat",
    "word_model" => "gpt-oss-120b",
    "answer_model" => "preview/DeepSeek-V4.1-Flash-1017",
    "word_prompt" => RedmineAiSearch::DEFAULT_WORD_PROMPT,
    "answer_prompt" => RedmineAiSearch::DEFAULT_ANSWER_PROMPT,
    "word_timeout" => "15",
    "answer_timeout" => "30",
    "text_budget" => "20000",
    "api_password" => "",
    "project_scope" => "selected",
    "project_ids" => [],
    "daily_calls" => "100",
    "monthly_calls" => "3000",
    "notice_place" => "domestic",
    "notice_data" => "not_stored",
    "vector_enabled" => "1",
    "vector_source" => "small",
    "vector_dir" => "/opt/redmine-ai-search",
    "vector_api_url" => "",
    "vector_api_model" => ""
  }

  menu :top_menu, :ai_search, :ai_search_menu_url,
       caption: :label_ai_search, if: proc { RedmineAiSearch.projects.any? }
end

# 設定の保存口は、プラグイン登録のあとで用意される。
require_relative "app/helpers/ai_search_helper"
RedmineAiSearch.install_settings_guard!
# 上のメニューは全画面で描くので、ヘルパーを全体に入れる。
ApplicationController.helper AiSearchHelper
