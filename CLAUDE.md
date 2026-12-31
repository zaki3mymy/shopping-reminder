# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## プロジェクト概要

毎日17時にNotionの「日用品　買い物リスト」データベースをチェックし、未チェック項目があればコメントで通知するAWS Lambdaアプリケーション。

## 開発コマンド

### パッケージ管理

- `uv sync --dev` - 開発依存関係を含めて全依存関係をインストール
- `uv add <package>` - 新しい依存関係を追加
- `uv add --dev <package>` - 開発依存関係を追加

### コード品質

コマンドは `Makefile` のターゲットにまとめている（`make` で一覧が出る）。pre-commit のフックも、これらのターゲットを呼ぶ。

- `make lint` - コードのリント実行（行長100文字、ダブルクォート）
- `uv run ruff check --fix` - リント問題の自動修正
- `make fmt` - コードフォーマット
- `make type-check` - 型チェック実行（未型付け定義もチェック）

### テスト実行

- `make test` - 全テストを実行
- `make mutation-test` - ミューテーションテストを実行（詳細は `docs/DEVELOPMENT.md`）
- `uv run pytest tests/shopping_reminder/test_specific.py` - 特定テストファイルを実行
- `uv run pytest -k "test_name"` - パターンマッチするテストを実行
- `uv run pytest tests/shopping_reminder/test_e2e.py` - E2Eテストを実行（外部へのアクセスは不要）
- カバレッジレポートは自動でterm、XML、HTML形式で生成される

### pre-commitフック

- pre-commit は flake.nix の devShell で入る。開発環境に入ると（`direnv allow` または `nix develop`）、shellHook がフックを入れる
- `make pre-commit` - 全ファイルに対してフックを手動実行
- フックにはリント、型チェック、末尾空白除去、AWS認証情報チェックが含まれる
- 単体テストはpre-merge-commitステージで実行される

## プロジェクト構造

- `src/shopping-reminder/` - メインアプリケーションコード
  - `lambda_handler.py` - Lambda関数のエントリーポイント
  - `notion_client.py` - Notion API操作クライアント
  - `models.py` - データモデル定義
  - `config.py` - 設定管理
- `tests/shopping-reminder/` - テストファイル
  - `test_e2e.py` - エンドツーエンドテスト
  - `fixtures/` - テスト用データ
- `terraform/` - AWSインフラ設定（Googleベストプラクティス準拠）
- Python パスは `src/` ディレクトリを含むよう設定済み
- Python 3.14+ を使用（.python-versionで指定）

## コードスタイル

- 行長: 100文字
- クォートスタイル: ダブルクォート
- インデント: スペース4文字
- importソート: ruffでfirst-partyパッケージを考慮して設定

## テスト設定

- pytestでカバレッジ有効化（デフォルト）
- src/ ディレクトリのブランチカバレッジレポート生成
- tests/ ディレクトリからテスト自動検出
- E2Eテストは、Notion APIと通知APIへの通信だけを差し替え、handler を通して動かす。実際のAPIとの疎通は、CDがデプロイ後にLambdaをdry runで呼び出して確かめる
- テストからは、Lambda と同じく `from config import Config` のように import する（`src.shopping_reminder.config` から import すると、アプリが使うものとは別のクラスになる）

## 技術仕様

- **言語**: Python 3.14+、コードが使うのは標準ライブラリと `opentelemetry-api` のみ（`opentelemetry` は Lambda の OTel レイヤーが提供し、zip には含めない）。`pyproject.toml` の OTel の依存は、本番のレイヤーと同じもの（`opentelemetry-distro` など）を同じバージョンでローカルにも入れる（`docs/DEPLOYMENT.md` 参照）
- **AWSサービス**: Lambda、EventBridge（日本時間17時実行）
- **外部API**: Notion API（データベースクエリ、コメント作成）
- **オブザーバビリティ**: OpenTelemetry（Lambda の OTel レイヤー）でトレース・メトリクス・ログを Grafana Cloud に送る（`docs/DEPLOYMENT.md` 参照）
- **開発手法**: TDD（テスト駆動開発）
- **カバレッジ**: 100%を目標

## 開発ワークフロー

1. 機能ブランチ作成: `git switch -c feature-x` または `git switch -c fix-x`
2. 開発環境構築: `direnv allow`（または `nix develop`）のあと `uv sync --dev`
3. TDDサイクル: Red → Green → Refactor
4. 段階的コミット（細かい単位で実装・コミット）
5. 品質チェック: ruff、mypy、pytestが全て通ることを確認

## Markdownリント

Markdownファイル作成・編集時は以下を実行：
`npx -y markdownlint-cli2 --fix <filepath>`

## Terraform

- Googleベストプラクティスに準拠した構造
- `make tf-fmt`、`make tf-validate`、`make tf-lint` と、`terraform plan` で検証
- `.tf` を変えたら、`make tf-docs` で README.md を作り直す（pre-commit のフックでも動く）

## GitHub開発ワークフロー

### Issue対応フロー

1. `gh issue list --state open` - オープンなIssueを確認
2. `gh issue view <number>` - Issue詳細を確認・選択
3. `git switch develop && git pull origin develop` - 最新のdevelopブランチに切り替え
4. `git switch -c feature/<description>` - 作業用ブランチ作成（developブランチから必ず作成）
5. TodoWriteツールでタスク管理・進捗追跡
6. 実装・テスト・品質チェック（ruff、mypy、pytest全て通すこと）
7. 段階的コミット（機能単位での細かいコミット）
8. `git push -u origin <branch>` でプッシュ
9. `gh pr create --base develop --title "..." --body "..."` でプルリクエスト作成

### ブランチ構成とデプロイ

- `develop`: デフォルトブランチ。開発用のPRはdevelopに向けてスカッシュマージする
- `main`: リリース用のブランチ。developからのリリースPRをマージコミットでマージする
  - リリースPRのタイトルは `release: ...` にする（`skip-release-notes` のラベルが付き、リリースノートに載らない）
- CD（`.github/workflows/cd.yml`）
  - developへのpush: dev環境（`terraform/environments/dev`、GitHubのEnvironment `develop`）にデプロイし、Lambdaを呼び出して通知の送信まで確認する
  - mainへのpush: 本番環境（`terraform/environments/production`、GitHubのEnvironment `prod`）にデプロイし、Lambdaを `{"dry_run": true}` で呼び出す（通知は送信しない）
  - 本番のデプロイが成功したら、前のタグからのPRのラベルで次のSemVerのタグを打ち、GitHubリリースを作る
  - 本番のデプロイの後に、mainをdevelopに取り込む（`back-merge.yml`。main → develop のPRを作り、マージコミットでマージする）
- リリースするときは、Actionsの「Create release PR」（`release-pr.yml`）を手で実行し、できたリリースPRをマージコミットでマージする（詳細は `docs/release.md`）
- PRのタイトルはConventional Commitsの形にする。`label-pr-by-title.yml` がタイトルからラベル（`breaking` / `feat` / `fix` / `skip-release-notes`）を付ける。形が違うと失敗する

### プルリクエストタイトル規則

[Conventional Commits](https://www.conventionalcommits.org/ja/v1.0.0/)に従う：

```
<type>[optional scope]: <description>

例:
feat: terraformのモジュール構成を整理
fix: Notion API接続エラーを修正
docs: README更新とワークフロー追加
refactor: lambda handler構造を改善
test: E2Eテストケースを追加
chore: 依存関係を更新
```

**主要なtype**:

- `feat`: 新機能
- `fix`: バグ修正
- `docs`: ドキュメント変更
- `style`: コードスタイル変更（動作に影響しない）
- `refactor`: リファクタリング
- `test`: テスト追加・修正
- `chore`: ビルド・補助ツール変更

### プルリクエスト本文テンプレート

```markdown
## Summary
- 変更内容の概要・実装した機能

## Test plan
- [x] pre-commitフックが全て通る
- [x] 全テストが成功
- [x] 機能が正しく動作

Issue #<number>を解決します。

🤖 Generated with [Claude Code](https://claude.ai/code)
```

### レビュー対応フロー

1. `get-review-threads.sh <owner> <repo> <pull_number>` - レビューコメントスレッドを取得
2. 各コメント個別に修正実装（1コメント1コミット厳守）
3. `gh api repos/{owner}/{repo}/pulls/{pr}/comments/{comment_id}/replies -X POST -f body="修正完了しました。\n\n<修正内容>\nコミット: <hash>"` - 返信でコミットハッシュ含めて報告

#### レビューコメント取得方法

**専用スクリプト使用（推奨）**:

```bash
get-review-threads.sh zaki3mymy shopping-reminder 5
```

- 未解決のレビュースレッドのみを表示
- `databaseId`フィールドでコメント返信に必要なIDを取得
- 構造化されたJSON形式で出力

**従来のAPI呼び出し**:

```bash
gh api repos/{owner}/{repo}/pulls/{pr}/comments --paginate --jq '.[] | {id: .id, user: .user.login, path: .path, body: .body}'
```

- 全コメントを表示（解決済みを含む）
- 返信コメントも混在するため絞り込みが必要

### コミットメッセージ形式

```
<Type>: <Summary>

- 変更内容の詳細
- 実装・修正内容

<Issue言及がある場合>
This addresses Issue #<number> for <description>.

🤖 Generated with [Claude Code](https://claude.ai/code)

Co-Authored-By: Claude <noreply@anthropic.com>
```

### 品質保証要件

- pre-commitフック全通過必須
- テストカバレッジ維持（目標100%）
- リント・型チェックエラーなし
- レビューコメント対応完了まで確実に実施
