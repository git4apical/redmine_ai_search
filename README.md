# Redmine AI Search / Redmine AI検索

English documentation comes first, followed by the Japanese documentation.  
英語の説明と、日本語の説明を続けて書いています。

---

## English

This Redmine plugin searches a project and asks an AI to answer using only the text it found.

### What it does

- Search issues, wiki pages, documents, news, forums, and commits
- Ask an AI to answer using only the text it found
- Show quoted evidence in the original wording
- Leave out issues and pages the user cannot view
- Use vector search as an assist to keyword search
- Show screen text in the signed-in user's Redmine language. Japanese and English are included

When a user asks a question, the plugin first chooses search terms. To choose those terms, it passes the titles, headings, and openings of wiki pages the user can view, and the subjects of issues the user can view. It does not pass issue bodies. If nothing is found, it chooses search terms once more.

Keyword results come first. If vector assist is available, nearby records are added after them. If keyword search finds nothing, it uses up to six vector results. If the index or model is missing, the index does not match the settings, or memory is too low, keyword search continues alone.

The API is OpenAI-compatible. The default endpoint is [Sakura AI Engine](https://ai.sakura.ad.jp/).

### Requirements

- Redmine 6.0 or later (tested on 6.1.5)
- Ruby 3.3
- No extra gems
- No extra database tables
- Local vector assist also needs Python 3, plus `numpy`, `onnxruntime`, and `tokenizers`

### Installation

1. Copy this folder to Redmine's `plugins/redmine_ai_search`
2. Restart Redmine
3. Open Administration → Plugins → Redmine AI Search and configure the plugin

To remove the plugin, move its folder out of `plugins` and restart Redmine.

### Vector folder

The model, Python environment, and index stay outside the plugin folder, so a plugin update does not remove them.

The default folder is `/opt/redmine-ai-search`. If `/opt` cannot be used, set **Vector folder** in the plugin settings to another folder that Redmine can read and write. A relative path is resolved from the Redmine folder.

For local small or base, use this layout. Rebuilding the index creates `chunks.jsonl`, `vectors.f32`, and `index.json`.

```
folder/
  model/onnx/model_O4.onnx  or model.onnx
  model/onnx/tokenizer.json
  venv/
  chunks.jsonl
  vectors.f32
  index.json
```

If vector assist is off, or an external embeddings API is used, the local model and Python are not needed. An external API still stores the index in the same folder.

#### Local model setup

This example uses the default small model and `/opt/redmine-ai-search`. If you use another folder, change the path. The folder must be readable and writable by the user that runs Redmine.

1. Create the folder and a Python virtual environment

```
sudo mkdir -p /opt/redmine-ai-search/model/onnx
sudo python3 -m venv /opt/redmine-ai-search/venv
sudo /opt/redmine-ai-search/venv/bin/python -m pip install numpy onnxruntime tokenizers
```

2. Download the model and tokenizer from Hugging Face

- small: [intfloat/multilingual-e5-small](https://huggingface.co/intfloat/multilingual-e5-small)
- base: [intfloat/multilingual-e5-base](https://huggingface.co/intfloat/multilingual-e5-base)

```
sudo curl -L -o /opt/redmine-ai-search/model/onnx/model_O4.onnx \
  https://huggingface.co/intfloat/multilingual-e5-small/resolve/main/onnx/model_O4.onnx
sudo curl -L -o /opt/redmine-ai-search/model/onnx/tokenizer.json \
  https://huggingface.co/intfloat/multilingual-e5-small/resolve/main/onnx/tokenizer.json
```

If `model_O4.onnx` is missing, `model.onnx` in the same folder also works. For base, set the source to base and replace `multilingual-e5-small` in the URLs with `multilingual-e5-base`.

3. Give the folder to the user and group that run Redmine. This is an example.

```
sudo chown -R redmine:redmine /opt/redmine-ai-search
```

4. Turn on vector assist in the settings, save the source and folder, then rebuild the index

On Windows, the virtual environment Python is `venv\Scripts\python.exe`. Put the model and tokenizer in the same `model\onnx` folder.

Rebuild the index with **Rebuild the index** on the settings page, or as the user that runs Redmine with:

```
bundle exec rake redmine_ai_search:build_vectors RAILS_ENV=production
```

Changing the folder does not move the previous files. After changing it, place the model again and rebuild the index.

### Settings

In the plugin settings, set:

- API key
- Model for choosing search terms, and model for answering
- Prompt for choosing search terms, and prompt for answering
- Seconds to wait for search terms, and seconds to wait for an answer
- Maximum characters of source text sent to the AI
- API URL
- Calls added per day, the monthly limit, and the calls used this month
- Where the question is processed, and how the data is handled
- Projects to search
- Whether to use vector assist, how to build vectors, and the folder

The default prompts are English. The reset button, or saving a prompt empty, restores the default text. The test beside the API URL checks whether a short reply comes back, and uses one call. A daily or monthly limit of 0 turns that limit off. Projects to search can be all projects, or chosen one by one. The list can be folded. Choosing all also includes projects added later.

Vector assist can use local small, local base, or an external embeddings API. If the external API URL is empty, the chat URL and API key are used. Embedding calls are not counted against the chat allowance. After changing the model, save and rebuild the index.

The API key is stored in Redmine settings and is not included in the source. The settings form does not put the saved key back into the field. Saving with the field left blank keeps the current key. To delete the key, use **Delete the saved API key**.

The field is named `api_password` because Redmine masks parameter names that contain `password` in the logs.

Usage is recorded in Redmine's `files/redmine_ai_search_usage.json`. That file is not part of this repository.

### Visibility

AI search appears only for signed-in users who can view issues, wiki pages, or the other search targets in a project selected in the settings. Issues and pages the user cannot view are left out of the results. Private notes are passed only to users who can see them. Vector assist uses the same visibility checks, and does not use private notes as search clues.

Opened from inside a project, the search stays in that project. Choosing **All projects** beside the question searches every enabled project whose search targets the user can view.

---

## 日本語

プロジェクト内を検索し、見つかった本文だけを根拠に AI が答える Redmine プラグインです。

### できること

- チケット、Wiki、文書、ニュース、フォーラム、コミットを検索する
- 見つかった本文だけを根拠に、AI が答える
- 根拠の文は原文のまま出す
- 見られないチケットやページは結果に出さない
- ベクトル検索を、通常検索の補助として使える
- 画面の文言は、ログイン中の人の Redmine の言語に合わせる。日本語と英語を用意している

質問すると、まず検索語を選びます。検索語を選ぶときは、見られる Wiki の題名、見出し、冒頭と、見られるチケットの件名を渡します。チケットの本文は渡しません。何も見つからないときは、検索語を一度だけ選び直します。

通常検索の結果を先に使い、ベクトル補助が使えるときは近い項目を後ろに足します。通常検索が 0 件のときは、ベクトル検索の結果を最大 6 件使います。索引やモデルが無いとき、設定と索引が違うとき、メモリが足りないときは、通常検索だけで続けます。

API は OpenAI 互換です。初期値は [さくらの AI Engine](https://ai.sakura.ad.jp/) です。

### 動作環境

- Redmine 6.0 以降（6.1.5 で確認）
- Ruby 3.3
- 追加の gem は不要
- データベースの表は追加しない
- 手元のベクトル補助を使うときだけ、Python 3 と `numpy`、`onnxruntime`、`tokenizers` が必要

### 入れ方

1. このフォルダを Redmine の `plugins/redmine_ai_search` に置く
2. Redmine を再起動する
3. 管理 → プラグイン → Redmine AI Search で設定する

外すときは、プラグインのフォルダを `plugins` から移して再起動します。

### ベクトル補助の置き場所

モデル、Python 環境、索引は、プラグインの外に置きます。プラグインを更新しても残るようにするためです。

初期の置き場所は `/opt/redmine-ai-search` です。`/opt` が使えない環境では、設定画面の **ベクトルの置き場所** で、Redmine から読めて書ける別のフォルダを指定します。相対パスは Redmine のフォルダから見ます。

手元の small または base を使うときの配置です。`chunks.jsonl`、`vectors.f32`、`index.json` は、索引を作り直すとできます。

```
置き場所/
  model/onnx/model_O4.onnx  または model.onnx
  model/onnx/tokenizer.json
  venv/
  chunks.jsonl
  vectors.f32
  index.json
```

ベクトル補助を使わないとき、または外の埋め込み API を使うときは、手元のモデルと Python は不要です。外の API でも、索引は同じ置き場所に作ります。

#### 手元モデルの置き方

初期値の small を使う例です。置き場所は `/opt/redmine-ai-search` です。別のフォルダを使うときは、そのパスに読み替えてください。フォルダは、Redmine を動かしているユーザが読めて書けるようにします。

1. フォルダを作り、Python の仮想環境を置く

```
sudo mkdir -p /opt/redmine-ai-search/model/onnx
sudo python3 -m venv /opt/redmine-ai-search/venv
sudo /opt/redmine-ai-search/venv/bin/python -m pip install numpy onnxruntime tokenizers
```

2. Hugging Face から、モデルと tokenizer を取る

- small: [intfloat/multilingual-e5-small](https://huggingface.co/intfloat/multilingual-e5-small)
- base: [intfloat/multilingual-e5-base](https://huggingface.co/intfloat/multilingual-e5-base)

```
sudo curl -L -o /opt/redmine-ai-search/model/onnx/model_O4.onnx \
  https://huggingface.co/intfloat/multilingual-e5-small/resolve/main/onnx/model_O4.onnx
sudo curl -L -o /opt/redmine-ai-search/model/onnx/tokenizer.json \
  https://huggingface.co/intfloat/multilingual-e5-small/resolve/main/onnx/tokenizer.json
```

`model_O4.onnx` が無いときは、同じ場所の `model.onnx` でも動きます。base を使うときは、設定の作り方を base にし、上の URL の `multilingual-e5-small` を `multilingual-e5-base` に替えます。

3. 所有者を、Redmine を動かしているユーザとグループに合わせる。次は例です。

```
sudo chown -R redmine:redmine /opt/redmine-ai-search
```

4. 設定画面でベクトル補助をオンにし、作り方と置き場所を保存してから、索引を作り直す

Windows では、仮想環境の Python は `venv\Scripts\python.exe` です。モデルと tokenizer は、同じ `model\onnx` に置きます。

索引は、設定画面の **索引を作り直す**、または Redmine を動かしているユーザで次のコマンドを実行して作り直します。

```
bundle exec rake redmine_ai_search:build_vectors RAILS_ENV=production
```

置き場所を変えても、前のフォルダの中身は自動では移りません。変えたあとは、モデルを置き直して索引を作り直します。

### 設定

管理画面のプラグイン設定で、次を指定します。

- APIキー
- 検索語を選ぶモデル、回答するモデル
- 検索語を選ぶプロンプト、回答するプロンプト
- 検索語を待つ秒数、回答を待つ秒数
- AI に渡す本文の上限
- API の URL
- 1日に増える回数、月の上限、今月使った回数
- 質問が処理される場所と、データの扱い
- 検索するプロジェクト
- ベクトル補助を使うか、作り方、置き場所

プロンプトの初期の文は英語です。**初期設定に戻す**、または空にして保存すると、初期の文に戻ります。API の URL の横のテストは、短い返事が返るかを確かめ、1回分の回数を使います。1日か月の上限は、0 にするとその制限をしません。検索するプロジェクトは、すべて、または個別に選べます。一覧は畳めます。すべてにすると、あとから増えたプロジェクトも検索します。

ベクトルの作り方は、手元の small、手元の base、外の埋め込み API です。外の API で URL が空なら、チャットと同じ URL と APIキーを使います。埋め込みの呼び出しは、チャットの利用回数に数えません。モデルを変えたら保存し、索引を作り直します。

APIキーは Redmine の設定として保存します。ソースには含めません。設定画面の入力欄には保存済みのキーを戻しません。欄を空のまま保存すると、今のキーを残します。キーを消すときは **保存済みのAPIキーを削除する** を使います。

項目名を `api_password` にしているのは、Redmine が操作ログで `password` を含む名前を伏せるためです。

利用回数は Redmine の `files/redmine_ai_search_usage.json` に記録します。このファイルはリポジトリに含めません。

### 見え方

**AI検索** は、設定で選んだプロジェクトで、チケットや Wiki などを見られるログインユーザにだけ出ます。見られないチケットやページは検索結果に入りません。プライベートな注記は、見られる人にだけ渡します。ベクトル検索も同じ見え方で除き、非公開の注記は検索の手がかりにしません。

プロジェクトの中から開くと、そのプロジェクトを探します。質問欄の横で **全プロジェクト** を選ぶと、設定でオンになっていて、かつその人が検索対象を見られるプロジェクトを横断して探します。

---

## License / ライセンス

Copyright (C) 2026 Shinsuke Kawano

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License version 2 as published by the Free Software Foundation.

このプログラムはフリーソフトウェアです。Free Software Foundation が発行する GNU General Public License バージョン 2 の条件で再配布および改変できます。

See [LICENSE](LICENSE) for the full text.  
全文は [LICENSE](LICENSE) を見てください。
