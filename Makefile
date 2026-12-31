# 開発で使うコマンドを、この Makefile のターゲットにまとめる。make だけを実行すると、一覧が出る。
# pre-commit のフックも、ここのターゲットを呼ぶ（手元と CI で同じコマンドを使うため）。
# 他のリポジトリのフックは、逆に、ここから pre-commit run で動かす。
#
# uv・pre-commit などのツールは flake.nix で管理する（nix develop か direnv で PATH に入る）。

.DEFAULT_GOAL := help

.PHONY: help
help: ## ターゲットの一覧を出す
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

.PHONY: test
test: ## 単体テストをする（カバレッジも出す）
	uv run pytest

.PHONY: mutation-test
mutation-test: ## ミューテーションテストをする（コードをわざと壊し、テストが失敗するかを確かめる。結果は uv run mutmut results）
	uv run mutmut run

.PHONY: lint
lint: ## lint をする（ruff）
	uv run ruff check

.PHONY: fmt
fmt: ## コードを整形する（ファイルを書き換える）
	uv run ruff format

.PHONY: type-check
type-check: ## 型を検査する（mypy）
	uv run mypy src

.PHONY: tf-fmt
tf-fmt: ## Terraform を整形する（ファイルを書き換える）
	terraform fmt -recursive terraform

TF_DIRS := terraform/environments/production terraform/environments/dev

# デプロイ用に init した .terraform があると、-backend=false でもその backend（S3）に接続するので、データの置き場所を分ける
tf-validate: export TF_DATA_DIR := .terraform/validate

.PHONY: tf-validate
tf-validate: ## Terraform を検証する（backend の S3 には接続しない）
	@for dir in $(TF_DIRS); do \
		terraform -chdir=$$dir init -backend=false -input=false >/dev/null && \
		terraform -chdir=$$dir validate || exit 1; \
	done

.PHONY: tf-lint
tf-lint: ## Terraform の lint をする（TFLint）
	tflint --chdir=terraform --recursive

.PHONY: tf-docs
tf-docs: ## Terraform のドキュメントを作り直す（各ディレクトリの README.md を書き換える）
	@for dir in terraform/modules/shopping-reminder $(TF_DIRS); do \
		terraform-docs --config=$$dir/.terraform-docs.yml $$dir || exit 1; \
	done

.PHONY: tf-layout
tf-layout: ## Terraform のブロックを、決まったファイルに書いているかを検査する
	pre-commit run terraform-file-layout --all-files

# 1つ目のフックが直して失敗しても、残りのフックを動かす
WHITESPACE_HOOKS := trailing-whitespace end-of-file-fixer mixed-line-ending

.PHONY: whitespace
whitespace: ## 行末の空白・ファイルの末尾の改行・改行コードをそろえる（直したファイルがあれば失敗する）
	@status=0; for hook in $(WHITESPACE_HOOKS); do \
		pre-commit run $$hook --all-files || status=1; \
	done; exit $$status

.PHONY: secrets
secrets: ## ステージした変更に、秘密情報がないかを検査する
	pre-commit run gitleaks-system --all-files

.PHONY: pre-commit
pre-commit: ## コミットのときの検査を、すべてのファイルにする（単体テストは make test）
	pre-commit run --all-files
