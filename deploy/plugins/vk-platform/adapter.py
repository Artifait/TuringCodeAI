"""VKontakte (VK) platform adapter.

DM messaging via the VK community Long Poll API + ``messages.*`` REST methods.
VK has no markdown: replies are plain text (markdown stripped on the way out).

Env vars: ``VK_GROUP_TOKEN`` (required, secret), ``VK_GROUP_ID`` (optional — resolved
from the token when unset), ``VK_ALLOWED_USERS`` (comma-separated numeric ids),
``VK_ALLOW_ALL_USERS``, ``VK_HOME_CHANNEL`` (cron/notification peer id).
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import random
import time
import urllib.parse
from typing import Any, Optional

from gateway.config import Platform, PlatformConfig
from gateway.platforms.base import BasePlatformAdapter, SendResult, gateway_trust_env
from gateway.platforms.event import MessageEvent, MessageType
from gateway.platforms.helpers import MessageDeduplicator, hash_for_log, send_chunks, strip_markdown
from gateway.platforms._shared import (
    env_is_connected as _env_is_connected,
    get_scoped_secret as _get_scoped_secret,
)

try:
    import aiohttp
    AIOHTTP_AVAILABLE = True
except ImportError:  # optional ([messaging] extra)
    AIOHTTP_AVAILABLE = False
    aiohttp = None  # type: ignore[assignment]

logger = logging.getLogger(__name__)

VK_API_BASE = "https://api.vk.com/method/"
VK_API_VERSION = "5.199"
MAX_VK_MESSAGE_LENGTH = 4096
_LONG_POLL_WAIT_SECONDS = 25
# act=a_check updates are JSON objects: {"type": "message_new", "event_id", "object": {"message": ...}}.
_MESSAGE_NEW = "message_new"
# VK caps a group token at ~3 messages/sec; a split reply is several sends, so
# leave headroom between them.
_MIN_SEND_INTERVAL_SECONDS = 0.35


def check_vk_requirements() -> bool:
    """Passive deps probe — aiohttp importable (never installs)."""
    return AIOHTTP_AVAILABLE


_is_connected = _env_is_connected("VK_GROUP_TOKEN")


class VKAdapter(BasePlatformAdapter):
    """VK community bot <-> Hermes: one session per peer (DM MVP)."""

    MAX_MESSAGE_LENGTH = MAX_VK_MESSAGE_LENGTH
    splits_long_messages = True

    def __init__(self, config: PlatformConfig):
        super().__init__(config, Platform("vk"))
        self._token: str = (_get_scoped_secret("VK_GROUP_TOKEN", "") or "").strip()
        self._group_id: str = (_get_scoped_secret("VK_GROUP_ID", "") or "").strip()
        self._http_session: Optional[aiohttp.ClientSession] = None
        self._seen_message_ids = MessageDeduplicator(ttl_seconds=300)
        self._poll_task: Optional[asyncio.Task] = None
        self._lp_server = ""
        self._lp_key = ""
        self._lp_ts = ""
        self._last_send_at = 0.0
        self._send_lock = asyncio.Lock()

    # -- Lifecycle -----------------------------------------------------------

    async def connect(self, *, is_reconnect: bool = False) -> bool:
        if not self._token:
            self._set_fatal_error(
                "vk_missing_token", "[vk] VK_GROUP_TOKEN not set — cannot connect", retryable=False)
            return False
        self._http_session = aiohttp.ClientSession(
            timeout=aiohttp.ClientTimeout(total=35), trust_env=gateway_trust_env())
        if not self._group_id:
            self._group_id = await self._resolve_group_id()
        if not self._group_id:
            self._set_fatal_error(
                "vk_group_id_unresolved",
                "[vk] Could not resolve the community id from VK_GROUP_TOKEN (set VK_GROUP_ID to override)",
                retryable=False)
            await self._http_session.close()
            self._http_session = None
            return False
        try:
            await self._refresh_long_poll_server()
        except Exception as e:
            logger.error("[vk] long poll init failed: %s", e)
            self._set_fatal_error("vk_long_poll_init_failed", f"[vk] {e}", retryable=True)
            await self._http_session.close()
            self._http_session = None
            return False
        self._running = True
        self._poll_task = asyncio.create_task(self._poll_loop())
        self._background_tasks.add(self._poll_task)
        self._poll_task.add_done_callback(self._background_tasks.discard)
        self._wire_plugin_handlers(None)
        logger.info("[vk] connected as group %s", self._group_id)
        return True

    async def disconnect(self) -> None:
        self._running = False
        if self._poll_task is not None:
            self._poll_task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await self._poll_task
            self._poll_task = None
        if self._http_session is not None:
            await self._http_session.close()
            self._http_session = None
        logger.info("[vk] disconnected")

    # -- VK API helpers ------------------------------------------------------

    async def _api(self, method: str, params: dict[str, Any]) -> Any:
        """POST to the VK API; returns ``response`` or raises on an API error."""
        payload = {**params, "v": VK_API_VERSION, "access_token": self._token}
        session = self._http_session
        if session is not None:
            return await self._api_with(session, method, payload)
        session = aiohttp.ClientSession(
            timeout=aiohttp.ClientTimeout(total=30), trust_env=gateway_trust_env())
        try:
            return await self._api_with(session, method, payload)
        finally:
            await session.close()

    async def _api_with(self, session: aiohttp.ClientSession, method: str, payload: dict) -> Any:
        async with session.post(VK_API_BASE + method, data=payload) as resp:
            body = await resp.json(content_type=None)
        if isinstance(body, dict) and "error" in body:
            err = body["error"]
            raise RuntimeError(f"VK {err.get('error_code')}: {err.get('error_msg', 'unknown')}")
        return body.get("response") if isinstance(body, dict) else body

    async def _resolve_group_id(self) -> str:
        try:
            resp = await self._api("groups.getById", {})
            groups = resp.get("groups") if isinstance(resp, dict) else resp
            if isinstance(groups, list) and groups:
                return str(groups[0].get("id", ""))
        except Exception as e:
            logger.warning("[vk] groups.getById failed: %s", e)
        return ""

    async def _refresh_long_poll_server(self) -> None:
        resp = await self._api("groups.getLongPollServer", {"group_id": self._group_id})
        self._lp_server = resp["server"]
        self._lp_key = resp["key"]
        self._lp_ts = resp.get("ts", "")

    # -- Inbound (Long Poll) -------------------------------------------------

    async def _poll_loop(self) -> None:
        backoff = 1.0
        while self._running:
            session = self._http_session
            if session is None:
                break
            params = urllib.parse.urlencode({
                "act": "a_check", "key": self._lp_key, "ts": self._lp_ts,
                "wait": _LONG_POLL_WAIT_SECONDS,
            })
            url = f"{self._lp_server}?{params}"
            try:
                async with session.get(url) as resp:
                    body = await resp.json(content_type=None)
            except asyncio.CancelledError:
                raise
            except Exception as e:
                logger.warning("[vk] long poll error: %s", e)
                await asyncio.sleep(min(backoff, 30.0))
                backoff *= 2
                continue
            backoff = 1.0
            if not isinstance(body, dict):
                continue
            failed = body.get("failed")
            if failed:
                # 1 = stale ts (new ts in the response); 2/3/4 = key/server/version rotated.
                if failed == 1:
                    self._lp_ts = body.get("ts", self._lp_ts)
                else:
                    with contextlib.suppress(Exception):
                        await self._refresh_long_poll_server()
                continue
            self._lp_ts = body.get("ts", self._lp_ts)
            for update in body.get("updates", []) or []:
                with contextlib.suppress(Exception):
                    await self._handle_update(update)

    async def _handle_update(self, update: Any) -> None:
        if not isinstance(update, dict):
            return
        if update.get("type") != _MESSAGE_NEW:
            return
        obj = update.get("object") or {}
        message = obj.get("message") if isinstance(obj, dict) else obj
        if not isinstance(message, dict):
            return
        if message.get("out"):  # our own echo — prevent reply loops
            return
        peer_id = message.get("peer_id")
        if peer_id is None:
            return
        from_id = message.get("from_id", peer_id)
        # event_id is the update's own unique id; conversation_message_id is the fallback.
        conv_msg_id = message.get("conversation_message_id")
        dedup_key = update.get("event_id") or conv_msg_id or message.get("id")
        if dedup_key is not None and self._seen_message_ids.is_duplicate(str(dedup_key)):
            return
        text = (message.get("text") or "").strip()
        if not text:
            return
        logger.info("[vk] inbound from peer %s (%d chars)", hash_for_log(peer_id), len(text))
        # DM when the sender IS the peer; a group chat's peer is 2000000000+chat_id, so from_id
        # (the sender) differs. Never guess by peer_id magnitude: new VK IDs can exceed 2e9.
        chat_type = "dm" if str(from_id) == str(peer_id) else "group"
        # reply_to is the GLOBAL message id, not conversation_message_id (VK threads on `id`).
        message_id = str(message.get("id")) if message.get("id") is not None else None
        source = self.build_source(
            chat_id=str(peer_id), chat_name=str(peer_id), chat_type=chat_type,
            user_id=str(from_id), user_name=str(from_id), message_id=message_id)
        event = MessageEvent(
            text=text, message_type=MessageType.TEXT, source=source,
            raw_message=message, message_id=message_id)
        await self.handle_message(event)

    # -- Outbound ------------------------------------------------------------

    async def send(
        self, chat_id: str, content: str, reply_to: Optional[str] = None,
        metadata: Optional[dict[str, Any]] = None,
    ) -> SendResult:
        async def _send_one(chunk: str) -> SendResult:
            return await self._send_text(chat_id, chunk, reply_to=reply_to)
        try:
            return await send_chunks(
                self.truncate_message(self.format_message(content), self.MAX_MESSAGE_LENGTH),
                _send_one)
        except Exception as e:
            logger.error("[vk] send error to %s: %s", hash_for_log(chat_id), e)
            return SendResult(success=False, error=str(e))

    async def _send_text(self, peer_id: str, text: str, *, reply_to: Optional[str] = None) -> SendResult:
        async with self._send_lock:
            remaining = _MIN_SEND_INTERVAL_SECONDS - (time.monotonic() - self._last_send_at)
            if remaining > 0:
                await asyncio.sleep(remaining)
        params: dict[str, Any] = {
            "peer_id": int(peer_id), "message": text, "random_id": random.getrandbits(31)}
        if reply_to:
            with contextlib.suppress(ValueError):
                params["reply_to"] = int(reply_to)
        try:
            message_id = await self._api("messages.send", params)
            self._last_send_at = time.monotonic()
            return SendResult(success=True, message_id=str(message_id))
        except Exception as e:
            logger.error("[vk] send failed to %s: %s", hash_for_log(peer_id), e)
            return SendResult(success=False, error=str(e))

    async def send_typing(self, chat_id: str, metadata=None) -> None:
        with contextlib.suppress(Exception):
            await self._api("messages.setActivity", {"peer_id": int(chat_id), "type": "typing"})

    async def get_chat_info(self, chat_id: str) -> dict[str, Any]:
        name = str(chat_id)
        with contextlib.suppress(Exception):
            users = await self._api("users.get", {"user_ids": chat_id})
            if isinstance(users, list) and users:
                u = users[0]
                name = f"{u.get('first_name', '')} {u.get('last_name', '')}".strip() or name
        return {"name": name, "type": "dm", "chat_id": chat_id}

    def format_message(self, content: str) -> str:
        """VK renders markdown literally — strip it to plain text."""
        return strip_markdown(content)


# System-prompt platform hint (PlatformEntry.platform_hint); cached-prompt bytes, keep stable.
_PLATFORM_HINT = (
    "You are on VKontakte (VK). VK does not support markdown — use plain text only "
    "(no bold/italic/code blocks/tables). Messages are limited to ~4096 characters; "
    "longer replies are split automatically. Keep responses clear and conversational."
)


def register(ctx) -> None:
    """Plugin entry point — called by the Hermes plugin system."""
    from . import gateway_env  # env -> GatewayConfig bridge (gateway.config_env)
    from .standalone import standalone_send
    ctx.register_platform(
        name="vk", label="VK (VKontakte)", adapter_factory=VKAdapter,
        check_fn=check_vk_requirements, is_connected=_is_connected,
        required_env=["VK_GROUP_TOKEN"],
        install_hint="pip install aiohttp", cron_deliver_env_var="VK_HOME_CHANNEL",
        standalone_sender_fn=standalone_send, max_message_length=MAX_VK_MESSAGE_LENGTH,
        emoji="🌐", allow_update_command=True, platform_hint=_PLATFORM_HINT,
        display_tier="minimal",
        env_overrides=gateway_env.ENV_OVERRIDES,
        env_enable_credentials=gateway_env.ENV_ENABLE_CREDENTIALS, **gateway_env.AUTHZ,
    )
