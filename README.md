# Redmine AI検索 / Redmine AI Search

日本語の説明と、英語の説明を続けて書いています。  
Japanese documentation comes first, followed by the English documentation.

---

## 日本語

プロジェクト内を検索し、見つかった本文だけを根拠に AI が答える Redmine プラグインです。

質問すると、まず検索語を選び、Redmine の検索と同じ対象から集めます。検索語を選ぶときは、見られる Wiki の題名、見出し、冒頭と、見られるチケットの件名を渡します。チケットの本文は渡しません。口語は本文に出る言葉へ言い換え、言い回し自体は検索語にしません。英語の質問でよく出る語も、検索語にしません。何も見つからないときは、外れた言葉を避けて検索語を一度だけ選び直します。対象はチケット、Wiki、文書、ニュース、フォーラム、コミットです。複数プロジェクトを探すときは、プロジェクト名と説明も含みます。質問の単語が本文で離れて書かれていても、同じ項目にあれば探します。見つかった項目は、見られる本文に検索語がどれだけ出るかで並べます。ベクトル補助が使えるときは、通常検索の後ろに、言葉が一致しなくても近い項目を最大2件足します。通常検索が0件のときは、ベクトル検索の結果を最大6件使います。ベクトルは、手元の multilingual-e5-small、手元の multilingual-e5-base、外の埋め込み API から選べます。候補は多めに取り、見られない項目は題名を出す前に除きます。索引には、非公開の注記と、全員には見えないカスタム項目を入れません。索引やモデルが無いとき、設定と索引が違うとき、メモリが足りないときは、通常検索だけで続けます。添付ファイルの中身は見ません。回答は、見つかった本文に書かれていることだけを使います。根拠になった文は原文のまま表示し、本文に無い引用は捨てます。AI が使えないときは、見つかった項目の一覧だけを出します。

API は OpenAI 互換です。初期値は [さくらの AI Engine](https://ai.sakura.ad.jp/) です。呼び方は Chat Completions を先に試し、受け口がなければ Responses を使います。

### 動作環境

- Redmine 6.0 以降（6.1.5 で確認）
- Ruby 3.3
- 追加の gem は不要
- データベースの表は追加しない
- 画面の文言は、ログイン中の人の Redmine の言語に合わせる。日本語と英語を用意している
- 手元のベクトル検索を使うときは、設定したフォルダに multilingual-e5-small または multilingual-e5-base のモデル、Python 環境、索引を置く。初期のフォルダは `/opt/redmine-ai-search`。索引は設定画面の「索引を作り直す」、または `bundle exec rake redmine_ai_search:build_vectors RAILS_ENV=production` で作り直す
- 外の埋め込み API を使うときは、同じフォルダに索引を置く。本文の分割に Python は不要

利用回数は Redmine の `files/redmine_ai_search_usage.json` に記録します。このファイルはリポジトリに含めません。API は回数を返さないので、プラグイン設定の「今月使った回数」で手作業でも直せます。1日か月のどちらかに制限があるときは、調べるボタンの右に「残 残り/いまの上限 回」を出します。残りが30回以下になると、その数字を赤くします。横の ⓘ にマウスを乗せると、1日の上限と月の上限が分かります。どちらも無制限なら出しません。

### 入れ方

1. このフォルダを Redmine の `plugins/redmine_ai_search` に置く
2. Redmine を再起動する
3. 管理 → プラグイン → Redmine AI検索 で設定する

外すときは、プラグインのフォルダを `plugins` から移して再起動します。

### 設定

管理画面のプラグイン設定で、次を指定します。

- APIキー
- 検索語を選ぶモデル、回答するモデル
- 検索語を選ぶプロンプト、回答するプロンプト。初期の文は英語。「初期設定に戻す」か、空にして保存すると初期の文に戻る。検索語は、初期の文では Wiki の見出しや冒頭、題名、件名に多い言語で書く。回答は、初期の文では資料が別の言語でも質問と同じ言語で返す
- 検索語を待つ秒数、回答を待つ秒数
- AI に渡す本文の上限
- API の URL。テストボタンで、画面の URL とキーで短い返事が返るか確かめられる。キー欄が空なら保存済みのキーを使う。テストは1回分の回数を使う
- 1日に増える回数、月の上限（0 でその制限なし）、今月使った回数
- 質問が処理される場所と、データの扱い（AI検索の画面に出す説明）
- 検索するプロジェクト。すべて、または個別に選ぶ。一覧は畳める。すべてにすると、あとから増えたプロジェクトも検索する
- ベクトル補助を使うか、作り方（手元の small / base、または外の埋め込み API）、置き場所。外の API では URL とモデル名。URL が空ならチャットと同じ URL と APIキーを使う。埋め込みの呼び出しは、チャットの利用回数に数えない。モデルを変えたら保存し、「索引を作り直す」で索引を作り直す。作り直しは裏で行い、作成中・完了・失敗を画面に出す。外の API のときはリクエスト数を使う

APIキーは Redmine の設定として保存します。ソースには含めません。設定画面の入力欄には保存済みのキーを戻しません。欄を空のまま保存すると、今のキーを残します。キーを消すときは「保存済みのAPIキーを削除する」を使います。

項目名を `api_password` にしているのは、Redmine が操作ログで `password` を含む名前を伏せるためです。

「AI検索」は、設定で選んだプロジェクトで、チケットや Wiki などを見られるログインユーザにだけ出ます。見られないチケットやページは検索結果に入りません。プライベートな注記は、見られる人にだけ渡します。ベクトル検索も同じ見え方で除き、非公開の注記は検索の手がかりにしません。

プロジェクトの中から開くと、そのプロジェクトを探します。質問欄の横で「全プロジェクト」を選ぶと、設定でオンになっていて、かつその人が検索対象を見られるプロジェクトを横断して探します。ホームなどプロジェクトの外から開いたときは、最初から横断検索です。

---

## English

This Redmine plugin searches a project and asks an AI to answer using only the text it found.

When a user asks a question, the plugin first chooses search terms, then collects the same kinds of records as Redmine search. To choose those terms, it passes the titles, headings, and openings of wiki pages the user can view, and the subjects of issues the user can view. It does not pass issue bodies. Colloquial phrasing is rewritten into words that can appear in the source text, and the colloquial phrasing itself is not used as a search term. Common English question words are not used as search terms either. If nothing is found, the plugin chooses search terms once more and avoids the words that failed. The search covers issues, wiki pages, documents, news, forums, and commits. When the search covers more than one project, project names and descriptions are included too. Words from the question can still match when the source text writes them apart. Found records are ordered by how well the visible text matches the search terms. If vector assist is available, the plugin then adds up to two nearby records that the keyword search did not already return. If keyword search finds nothing, it uses up to six vector results. Vector assist can use local multilingual-e5-small, local multilingual-e5-base, or an external embeddings API. It gathers extra candidates first, and drops records the user cannot view before any title is returned. The index does not include private notes or custom fields that are not visible to everyone. If the index or model is missing, the index does not match the settings, or memory is too low, keyword search continues alone. Attachment contents are not searched. The answer uses only what is written in the found text. Quoted evidence is shown as the original wording, and quotes that are not in the source text are discarded. If the AI cannot be used, the plugin shows only the list of found items.

The API is OpenAI-compatible. The default endpoint is [Sakura AI Engine](https://ai.sakura.ad.jp/). The plugin tries Chat Completions first, and uses the Responses API if that endpoint is not available.

### Requirements

- Redmine 6.0 or later (tested on 6.1.5)
- Ruby 3.3
- No extra gems
- No extra database tables
- Screen text follows the signed-in user's Redmine language. Japanese and English are included
- For local vector assist, place the multilingual-e5-small or multilingual-e5-base model, a Python environment, and the index in the configured folder. The default folder is `/opt/redmine-ai-search`. Rebuild the index with Rebuild the index on the settings page, or with `bundle exec rake redmine_ai_search:build_vectors RAILS_ENV=production`
- For an external embeddings API, store the index in the same folder. Python is not required to split the text

Usage is recorded in Redmine's `files/redmine_ai_search_usage.json`. That file is not part of this repository. The API does not return the request count, so the plugin settings include Calls used this month for a manual correction. If a daily or monthly limit is set, the remaining count appears to the right of the search button. In Japanese it is shown as `残 remaining/current limit 回`. In English it is shown as `remaining/current limit left`. When 30 or fewer calls remain, that number turns red. Hovering the ⓘ beside it shows the daily limit and the monthly limit. If both limits are unlimited, the count is hidden.

### Installation

1. Copy this folder to Redmine's `plugins/redmine_ai_search`
2. Restart Redmine
3. Open Administration → Plugins → Redmine AI Search and configure the plugin

To remove the plugin, move its folder out of `plugins` and restart Redmine.

### Settings

In the plugin settings, set:

- API key
- Model for choosing search terms, and model for answering
- Prompt for choosing search terms, and prompt for answering. The default text is English. The reset button, or saving the field empty, restores the default text. The default search prompt asks for terms in the language used in the wiki headings, openings, titles, and issue subjects. The default answer prompt asks for the same language as the question, even when the materials are in another language
- Seconds to wait for search terms, and seconds to wait for an answer
- Maximum characters of source text sent to the AI
- API URL. The Test button checks whether a short reply comes back with the URL and key on the form. If the key field is empty, the saved key is used. A test uses one call from the allowance
- Calls added per day, the monthly limit (`0` means that limit is off), and the calls used this month
- Where the question is processed, and how the data is handled (shown on the AI search page)
- Projects to search. Choose all projects, or pick them one by one. The list can be folded. Choosing all also includes projects added later
- Whether to use vector assist, how to build vectors (local small / base, or an external embeddings API), and the folder. For an external API, the URL and model name. If the URL is empty, the chat URL and API key are used. Embedding calls are not counted against the chat allowance. After changing the model, save and use Rebuild the index. The rebuild runs in the background and the page shows running, finished, or failed. An external API rebuild uses requests

The API key is stored in Redmine settings and is not included in the source. The settings form does not put the saved key back into the field. Saving with the field left blank keeps the current key. To delete the key, use Delete the saved API key.

The field is named `api_password` because Redmine masks parameter names that contain `password` in the logs.

AI search appears only for signed-in users who can view issues, wiki pages, or the other search targets in a project selected in the settings. Issues and pages the user cannot view are left out of the results. Private notes are passed only to users who can see them. Vector assist uses the same visibility checks, and does not use private notes as search clues.

Opened from inside a project, the search stays in that project. Choosing All projects beside the question searches every enabled project whose search targets the user can view. Opened from outside a project, such as Home, the search starts across those projects.

---

## ライセンス / License

Copyright (C) 2026 Shinsuke Kawano

このプログラムはフリーソフトウェアです。Free Software Foundation が発行する GNU General Public License バージョン 2 の条件で再配布および改変できます。

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License version 2 as published by the Free Software Foundation.

全文は [LICENSE](LICENSE) を見てください。  
See [LICENSE](LICENSE) for the full text.
