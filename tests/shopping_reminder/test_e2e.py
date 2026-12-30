"""環境変数の読み込みから通知の送信までを通して確かめるテスト

外部への通信（urlopen）だけを差し替える。実際の Notion API と通知API との疎通は、
CD がデプロイの後に Lambda を dry run で呼び出して確かめる（.github/workflows/cd.yml）。
"""

import io
import json
import urllib.error
import urllib.request
from email.message import Message
from typing import Any
from unittest.mock import MagicMock

import pytest
from lambda_handler import handler

NOTION_URL = "https://api.notion.com/v1/databases/test-database/query"
NOTIFY_URL = "https://notify.example.com/prod/notify"


class FakeApis:
    """Notion API と通知API の代わりに応答し、受け取ったリクエストを記録する"""

    def __init__(self) -> None:
        self.responses: dict[str, tuple[int, dict[str, Any]]] = {
            NOTION_URL: (200, {"results": [], "has_more": False}),
            NOTIFY_URL: (200, {"message": "ok"}),
        }
        self.requests: list[tuple[str, dict[str, Any]]] = []

    def set_unchecked_items(self, *names: str) -> None:
        results = [
            {
                "id": f"id-{name}",
                "properties": {
                    "名前": {"title": [{"text": {"content": name}}]},
                    "完了": {"checkbox": False},
                },
            }
            for name in names
        ]
        self.responses[NOTION_URL] = (200, {"results": results, "has_more": False})

    def urlopen(self, request: urllib.request.Request) -> MagicMock:
        assert isinstance(request.data, bytes)
        self.requests.append((request.full_url, json.loads(request.data)))
        status, body = self.responses[request.full_url]
        payload = json.dumps(body).encode("utf-8")
        # 本物の urlopen と同じく、4xx・5xx では HTTPError を投げる
        if status >= 400:
            raise urllib.error.HTTPError(
                request.full_url, status, "error", Message(), io.BytesIO(payload)
            )
        response = MagicMock()
        response.__enter__.return_value = response
        response.getcode.return_value = status
        response.read.return_value = payload
        return response

    @property
    def notifications(self) -> list[dict[str, Any]]:
        return [body for url, body in self.requests if url == NOTIFY_URL]


@pytest.fixture
def apis(monkeypatch: pytest.MonkeyPatch) -> FakeApis:
    monkeypatch.setenv("NOTION_API_KEY", "test-notion-key")
    monkeypatch.setenv("NOTION_DATABASE_ID", "test-database")
    monkeypatch.setenv("NOTIFY_API_KEY", "test-notify-key")
    monkeypatch.setenv("NOTIFY_API_URL", "https://notify.example.com/prod")
    fake = FakeApis()
    monkeypatch.setattr(urllib.request, "urlopen", fake.urlopen)
    return fake


def test_notifies_unchecked_items(apis: FakeApis) -> None:
    apis.set_unchecked_items("牛乳", "パン")

    response = handler({}, None)

    assert response["statusCode"] == 200
    assert json.loads(response["body"]) == {
        "success": True,
        "message": "2件の未チェック項目について通知を送信しました。",
    }
    assert apis.notifications == [
        {
            "message": (
                "🛒 2件の未チェック項目があります:\n\n"
                "• 牛乳\n"
                "• パン\n"
                "\n買い忘れがないよう確認をお願いします！"
            )
        }
    ]


def test_dry_run_is_passed_to_notify_api(apis: FakeApis) -> None:
    apis.set_unchecked_items("牛乳")

    response = handler({"dry_run": True}, None)

    assert response["statusCode"] == 200
    assert [body["dry_run"] for body in apis.notifications] == [True]


def test_does_not_notify_without_unchecked_items(apis: FakeApis) -> None:
    response = handler({}, None)

    assert response["statusCode"] == 200
    assert apis.notifications == []


def test_returns_500_without_notifying_when_notion_fails(apis: FakeApis) -> None:
    apis.responses[NOTION_URL] = (401, {"message": "Unauthorized"})

    response = handler({}, None)

    assert response["statusCode"] == 500
    body = json.loads(response["body"])
    assert body["success"] is False
    assert "Unauthorized" in body["error"]
    assert apis.notifications == []


def test_returns_500_when_notify_api_fails(apis: FakeApis) -> None:
    apis.set_unchecked_items("牛乳")
    apis.responses[NOTIFY_URL] = (403, {"message": "Forbidden"})

    response = handler({}, None)

    assert response["statusCode"] == 500
    body = json.loads(response["body"])
    assert body["success"] is False
    assert "Forbidden" in body["error"]


def test_returns_400_without_calling_apis_when_config_is_missing(
    apis: FakeApis, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.delenv("NOTION_API_KEY")

    response = handler({}, None)

    assert response["statusCode"] == 400
    body = json.loads(response["body"])
    assert body["success"] is False
    assert "設定エラー" in body["message"]
    assert "NOTION_API_KEY" in body["error"]
    assert apis.requests == []
