# Claude Code Statusline

Claude Code のステータスラインにコンテキスト使用量・バーンレート・推定残り時間などをリアルタイム表示するスクリプト。

Based on: [Claude Code で常時コンテキスト使用量を把握できるようにしてみた (DevelopersIO)](https://dev.classmethod.jp/articles/less-than-greater-than-claude-code/)

## 表示例

```
🤖 Opus 4.8｜High │ 📊 112.0k/200.0k █████░░░░░ 56% 🟡 Caution │ ⬇2.1k ⚡108.3k ⬆1.5k │ 💡残88.0k │ ⏳~35min │ 🔄0回
🔥 3.2k/min │ ⏱5h:🟢4% (06/08 17:50) │ 📅7d:🟡25% (06/10 23:00)
```

### 表示項目

| 項目 | 説明 |
|------|------|
| 🤖 モデル名｜Effort | 使用中のモデルと、推論の effort（`effort.level`。Low / Medium / High など。無ければモデル名だけ） |
| 📊 使用量/上限 | コンテキストの使用量と、自動圧縮の上限 + プログレスバー（下の「上限について」） |
| ゾーン | 🟢 Good (0-50%) / 🟡 Caution (50-70%) / 🟠 Warning (70-90%) / 🔴 Critical (90%+) |
| ⬇ In | 直近APIコールの新規入力トークン(キャッシュ外) |
| ⚡ Cache | 直近APIコールのキャッシュ読み取りトークン |
| ⬆ Out | 直近APIコールの出力トークン |
| 💡 残り | 上限までの残りトークン数 |
| ⏳ ETA | バーンレートからの推定枯渇時間 |
| 🔄 圧縮回数 | セッション内のコンテキスト圧縮回数 |
| 🔥 バーンレート | 1分あたりのトークン消費速度(セッション内の実消費の積算から算出) |
| ⏱ 5h | Anthropic のレートリミット **5時間ローリング枠**の使用率 + リセット時刻。サブスク(Pro/Max)セッションのみ |
| 📅 7d | Anthropic のレートリミット **7日(週次)枠**の使用率 + リセット時刻。サブスク(Pro/Max)セッションのみ |

レートリミットのゾーン: 🟢 0-49% / 🟡 50-74% / 🟠 75-89% / 🔴 90%+

> **Note**: Claude Code **v2.1.132以降**が必要です。v2.1.132で `context_window.total_input_tokens` の意味が「セッション累積」から「現在のコンテキスト占有量」に変わったため、本スクリプトは占有量の増分を積算する方式で消費量を追跡しています。
>
> `⏱5h` / `📅7d` は `rate_limits` フィールド(サブスクセッションでのみ提供。`/usage` と同じ Anthropic 発の本物のレートリミット)から表示します。API キー認証のセッションではこのフィールドが無いため `--` と表示されます。

### 上限について

上限は、モデルのコンテキストウィンドウではなく、**自動圧縮の上限**です。1M のモデルでも、Claude Code の既定では約 400k で圧縮されます（`/autocompact` で確認と変更ができます）。

- 割合は、Claude Code が渡す `used_percentage` をそのまま使います。claude.ai のコンテキスト表示や `/context` と同じ基準です。
- 上限の数は渡されないので、使用量と割合から逆算します。割合が整数に丸められているため、区切りのよい数を選んだ推定値です（使用量がごく少ない間は、ずれることがあります）。
- 実際の圧縮は、上限の少し手前で始まります（400k なら約 367k）。
- `used_percentage` が無いときは、モデルのコンテキストウィンドウを上限にします。
- `used_percentage` が自動圧縮の上限に対する割合になる前の Claude Code では、モデルのコンテキストウィンドウが上限として表示されます。

## 対応環境

| 環境 | 状態 |
|------|------|
| macOS | ✅ |
| Linux | ✅ |
| Windows (Git Bash) | ✅ |
| WSL | ✅ |

## 前提条件

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) がインストール済み
- `jq` コマンドが利用可能

### jq のインストール

```bash
# macOS
brew install jq

# Ubuntu / Debian
sudo apt install jq

# Windows
winget install jqlang.jq
# Git Bash から使うには ~/bin にコピーが必要な場合がある:
mkdir -p ~/bin
cp "/c/Users/<USERNAME>/AppData/Local/Microsoft/WinGet/Packages/jqlang.jq_Microsoft.Winget.Source_8wekyb3d8bbwe/jq.exe" ~/bin/jq.exe
```

## インストール

### 自動 (推奨)

```bash
git clone https://github.com/<your-username>/claude-statusline.git
cd claude-statusline
bash install.sh
```

### 手動

1. `statusline.sh` を `~/.claude/statusline.sh` にコピー

```bash
cp statusline.sh ~/.claude/statusline.sh
chmod +x ~/.claude/statusline.sh
```

2. `~/.claude/settings.json` に以下を追加

```json
{
  "statusLine": {
    "type": "command",
    "command": "bash ~/.claude/statusline.sh"
  }
}
```

3. Claude Code を再起動

## Windows (Git Bash) での注意点

- `settings.json` の command は `"bash ~/.claude/statusline.sh"` とする。Mac版の記事にある `"cat | bash ~/.claude/statusline.sh"` だと stdin が渡らない
- winget でインストールした jq が Git Bash の PATH に乗らない場合がある。その場合は `~/bin/` にコピーしておけばスクリプト内で自動的にPATHに追加される

## 生成されるファイル

`~/.claude/` 以下に状態管理ファイルが作成される:

| ファイル | 用途 |
|----------|------|
| `.sl/<session_id>` | セッションごとの状態 1 行：`<開始時刻> <累積消費トークン> <直前の占有量> <圧縮回数>` |

セッションごとにファイルを分けているので、複数セッションを並べても数字が混ざりません。

## 軽さについて（Windows の Git Bash）

Git Bash（cygwin）では fork が高コストで、描画の途中で fork が中断されると、固まった孤児 bash が残り続けることがあります。このスクリプトは 1 回の描画で fork するのを `jq` の 1 回だけに抑えています（stdin は組み込みの `read`、時刻は `printf '%(...)T'`、計算と整形は 1 つの jq プログラムの中）。

以前の版は 1 回の描画で 40〜50 回 fork しており、Windows では 1 回あたり約 8.6 秒かかって、孤児 bash が 1 日に 100 本ほどたまりました。この版は 0.5 秒前後です。

## テスト

```bash
bash test-statusline.sh
```

一時ディレクトリを `HOME` に見立てて、セッション開始→増加→コンパクション→新セッションの一連の流れを検証する(実際の `~/.claude` には影響しない)。

## アンインストール

```bash
rm ~/.claude/statusline.sh
rm -r ~/.claude/.sl
```

`~/.claude/settings.json` から `"statusLine"` のエントリを削除する。

## License

MIT
