"""Out-of-process VK delivery (``standalone_sender_fn`` contract)."""

from __future__ import annotations

import random

from gateway.platforms._shared import get_scoped_secret as _get_scoped_secret, send_error

try:
    import aiohttp
    AIOHTTP_AVAILABLE = True
except ImportError:  # optional ([messaging] extra)
    AIOHTTP_AVAILABLE = False
    aiohttp = None  # type: ignore[assignment]

VK_API_BASE = "https://api.vk.com/method/"
VK_API_VERSION = "5.199"


async def standalone_send(pconfig, chat_id, message, *, thread_id=None, media_files=None,
                          force_document=False):
    """Send one VK message without the full adapter (cron / send_message tool)."""
    if not AIOHTTP_AVAILABLE:
        return send_error("aiohttp not installed. Run: pip install aiohttp")
    token = (_get_scoped_secret("VK_GROUP_TOKEN", "") or "").strip()
    if not token:
        return send_error("VK not configured (VK_GROUP_TOKEN required)")
    try:
        payload = {
            "peer_id": int(chat_id),
            "message": message,
            "random_id": random.getrandbits(31),
            "v": VK_API_VERSION,
            "access_token": token,
        }
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=30)) as session:
            async with session.post(VK_API_BASE + "messages.send", data=payload) as resp:
                body = await resp.json(content_type=None)
        if isinstance(body, dict) and "error" in body:
            err = body["error"]
            return send_error(f"VK API error ({err.get('error_code')}): {err.get('error_msg', 'unknown')}")
        return {"success": True, "platform": "vk", "chat_id": chat_id,
                "message_id": str(body.get("response"))}
    except Exception as e:
        return send_error(f"VK send failed: {e}")
