# GitHub Actions Workflows

このディレクトリにはShopping Reminderプロジェクトのための CI/CDワークフローが含まれています。

ブランチは `develop`（開発用、デフォルトブランチ）と `main`（リリース用）に分かれています。開発用の PR は develop にスカッシュマージし、develop から main へのリリース PR はマージコミットでマージします。

## ワークフロー概要

### CI (Continuous Integration) - `ci.yml`

**トリガー**:

- `develop` / `main` へのプルリクエスト
- CD（`cd.yml`）からの呼び出し

**ジョブ**:

1. **pre-commit**: 手元と同じ pre-commit のフック（[.pre-commit-config.yaml](../../.pre-commit-config.yaml)）で、ruff・mypy・Terraform の整形と検証・TFLint・terraform-docs・Terraform のファイル構成を検査する
   - PR では、変わったファイルに関わるフックだけを動かす。`.pre-commit-config.yaml`・`Makefile`・`flake.nix`・`flake.lock`・`uv.lock` が変わった PR と、CD から呼ばれたときは、すべてのファイルを検査する
2. **test**: pytestによるテスト実行（カバレッジレポートをGitHub artifactsに保存）
3. **terraform-plan**: PR の向き先の環境（develop: dev、main: 本番）に対する plan（PR のときだけ）

### CD (Continuous Deployment) - `cd.yml`

**トリガー**:

- `develop` / `main` へのpush（自動デプロイ）
- 手動実行（workflow_dispatch）

**ジョブ**:

1. **ci**: `ci.yml` を呼び出す
2. **deploy**: AWSへの自動デプロイ（develop: dev 環境、main: 本番環境）
   - Terraformによるインフラ構築・更新
   - Lambda関数の動作確認（dev は通常どおり、本番は `{"dry_run": true}` で通知を送らない）
3. **tag**: 本番（main）のデプロイが成功したら、次のバージョンのタグを打つ（[zaki3mymy/actions](https://github.com/zaki3mymy/actions) の `next-tag.yml`）
4. **release**: タグから GitHub リリースを作る（zaki3mymy/actions の `create-release.yml`）
5. **back-merge**: 本番（main）のデプロイの後に、main を develop に取り込む（`back-merge.yml` を呼び出す）

### ミューテーションテスト - `mutation-test.yml`

毎週月曜 8:37（日本時間）と手での実行（`workflow_dispatch`）で、mutmut を動かし、テストが検出できなかった変更を issue にまとめます。対応が必要なものがなくなったら、issue をクローズします。詳しくは [docs/DEVELOPMENT.md](../../docs/DEVELOPMENT.md) の「ミューテーションテスト」を見てください。

### リリース PR の作成 - `release-pr.yml`

Actions の「Create release PR」を手で実行すると、次のバージョンを決めて `release: vX.Y.Z (develop → main)` の PR を作ります（開いていれば、タイトルと本文を最新にします）。本文はリリースノートです。タグは打ちません（main のデプロイの後に CD が打ちます）。マージは人が「Create a merge commit」で行います。

### OTel の Lambda レイヤーを上げる - `update-otel-lambda-layers.yml`

OTel のコミュニティの Lambda レイヤー（Python 計装・Collector）の新しいバージョンが出ていたら、レイヤーの ARN と `pyproject.toml`・`uv.lock` の OTel の依存を上げる PR を develop に作ります（中身は再利用ワークフロー）。opentelemetry-lambda のリリースを feed-release-invoke-workflow の `repository_dispatch`（`otel-lambda-release`）で知るほか、週1回の `schedule` と手での実行（`workflow_dispatch`）でも動きます。詳しくは `docs/DEPLOYMENT.md` の「自前の計装のレイヤー」を見てください。

### main → develop の取り込み - `back-merge.yml`

main（タグの付いたコミット）を develop に取り込むため、main と同じコミットを指す一時的なブランチ（`back-merge/<sha>`）から develop への PR を作り、マージコミットでマージします。CD から呼ばれるほか、Actions の「Back-merge main into develop」から手で実行できます。自動のマージに失敗したときは PR が開いたまま残るので、「Create a merge commit」でマージしてください。

### リリース - `release.yml`

`v*.*.*` のタグを手で push したときに、GitHub リリースを作ります（zaki3mymy/actions の `create-release.yml`）。CD がタグを打ったときは `GITHUB_TOKEN` で push するので、このワークフローは動きません（CD の `release` ジョブが作ります）。

### PR のタイトルからラベルを付ける - `label-pr-by-title.yml`

PR のタイトル（Conventional Commits）から、種類に応じたラベルを付けます（zaki3mymy/actions の `label-pr-by-title.yml`）。タイトルの形が違うときは失敗します。

| タイトル | ラベル |
| --- | --- |
| `feat!:` など `!` 付き | `breaking`（メジャーを上げる） |
| `feat:` | `feat`（マイナーを上げる） |
| `fix:` | `fix` |
| `release:` | `skip-release-notes`（リリースノートに載せない） |

## リリース（タグと GitHub リリース）

- 本番にデプロイしたものに、SemVer のタグ（`vX.Y.Z`）を打ち、GitHub リリースを作ります。
- 次のバージョンは、前のタグからの PR のラベルで決めます（`breaking`: メジャー、`feat`: マイナー、それ以外: パッチ）。
- リリースノートは GitHub の自動生成で、PR のラベルごとの見出しに振り分けます（`.github/release.yml`）。
- develop から main へのリリース PR は `release: ...` のタイトルにします（`release-pr.yml` が作ります）。
- リリースの後、CD が main を develop に取り込みます（`back-merge.yml`）。
- 流れの詳細は [docs/release.md](../../docs/release.md) を参照してください。

## 必要なSecrets設定

CD と CI の terraform-plan は、ジョブの `environment` で次の Secrets を参照します。

- `AWS_ROLE_ARN`: OIDC認証用のAWS IAMロールARN
- `TERRAFORM_STATE_BUCKET`: Terraformステートファイル保存用S3バケット名
- `NOTION_API_KEY`: Notion APIキー
- `NOTION_DATABASE_ID`: 監視対象NotionデータベースID
- `NOTIFY_API_KEY`: なんでもお知らせくん API のキー
- `NOTIFY_API_URL`: なんでもお知らせくん API のベースURL
- `GRAFANA_TEMPO_URL`: Tempo の API の URL（`develop` だけ。dev の CD で、コールドスタートの初期化の span がトレースに入っているかを確かめるのに使う）
- `GRAFANA_TEMPO_AUTH`: Tempo の API の Authorization ヘッダーの値（`develop` だけ。トークンのスコープは `traces:read` だけ）

リリース PR の作成（`release-pr.yml`）と main → develop の取り込み（`back-merge.yml`）は、Environment を使わず、リポジトリの Secrets を参照します。

- `BACK_MERGE_APP_CLIENT_ID`: PR を作ってマージする GitHub App の Client ID
- `BACK_MERGE_APP_PRIVATE_KEY`: その GitHub App の秘密鍵

OTel の Lambda レイヤーを上げる PR の作成（`update-otel-lambda-layers.yml`）も、リポジトリの Secrets を参照します。

- `DEPENDENCY_UPDATER_APP_CLIENT_ID`: 依存の更新の PR を作る GitHub App の Client ID
- `DEPENDENCY_UPDATER_APP_PRIVATE_KEY`: その GitHub App の秘密鍵

## ローカル開発での活用

CIで実行されるチェックをローカルで事前確認：

```bash
# リント・フォーマットチェック
make lint
make fmt

# 型チェック
make type-check

# テスト実行
make test

# Terraform検証
make tf-fmt
make tf-validate
make tf-lint

# pre-commit のフックをまとめて、すべてのファイルに実行
make pre-commit
```

## 品質ゲート

**CI通過条件**:

- 全てのlintチェックが通る
- 型チェックエラーがない
- 全てのテストが成功
- Terraformファイルが有効

**CD実行条件**:

- CIが成功
- テストが全て成功
- AWSクレデンシャルが有効

## トラブルシューティング

### CIが失敗する場合

1. Actions タブでログを確認
2. 該当するチェックをローカルで再現
3. 修正・コミット・プッシュで再実行

### CDが失敗する場合

1. AWS認証情報を確認
2. Terraformステートバケットのアクセス権限を確認
3. Notion APIキーの有効性を確認

### デバッグ用コマンド

```bash
# GitHub CLI でワークフロー状況確認
gh workflow list
gh run list --workflow=ci.yml
gh run view <run-id>

# AWS CLIでデプロイ状況確認
aws lambda get-function --function-name shopping-reminder
aws logs tail /aws/lambda/shopping-reminder --follow
```

## セキュリティ考慮事項

- 全てのAPIキー・認証情報はSecretsで管理
- Environment保護により本番デプロイを制限
- 最小権限の原則でIAMロールを設定
- Terraformステートファイルは暗号化されたS3バケットで管理

## バッジ設定

README.mdに以下のバッジを追加可能：

```markdown
[![CI](https://github.com/zaki3mymy/shopping-reminder/workflows/CI/badge.svg)](https://github.com/zaki3mymy/shopping-reminder/actions)
```

## カバレッジレポートの確認

テスト実行後、カバレッジレポートはGitHub ActionsのArtifactsに保存されます：

1. GitHub Actions > CI実行結果 > Artifacts
2. `coverage-report` をダウンロード
3. `index.html` をブラウザで開いて詳細な カバレッジ情報を確認
