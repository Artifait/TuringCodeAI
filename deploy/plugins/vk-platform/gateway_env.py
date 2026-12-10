"""VK env -> gateway config bridge (``PlatformEntry.env_overrides``)."""

from gateway.config import Platform
from gateway.platform_env import EnvCred, home_step

ENV_ENABLE_CREDENTIALS = ("VK_GROUP_TOKEN",)
ENV_OVERRIDES = (
    EnvCred(Platform("vk"), ("VK_GROUP_TOKEN",), token="VK_GROUP_TOKEN"),
    home_step(Platform("vk"), "VK_HOME_CHANNEL"),
)

# Authorization env names (``PlatformEntry`` fields). Core reads them from this file when the
# live entry lacks them: a user plugin overriding this platform, safe mode, the plugin disabled.
AUTHZ = {
    "allowed_users_env": "VK_ALLOWED_USERS",
    "allow_all_env": "VK_ALLOW_ALL_USERS",
    "allowlist_suppresses_pairing": True,
}
