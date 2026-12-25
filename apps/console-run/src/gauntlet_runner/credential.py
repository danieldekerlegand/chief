"""Which Console credential a run uses. It is handed to the SDK's process, and never to a shell, a file or a log."""
from __future__ import annotations

import os
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

from . import Stop

HOME = "~/.chief/claude-console"
KEYS = ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN")


@dataclass(frozen=True)
class Credential:
    source: str
    env: dict[str, str] = field(repr=False)
    secret: str = field(default="", repr=False)

    def hide(self, text: bytes) -> bytes:
        return text.replace(self.secret.encode(), b"[credential]") if self.secret else text


def home() -> Path:
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or HOME).expanduser().resolve()


def find(keychain: str | None) -> Credential:
    leaked = next((name for name in KEYS if os.environ.get(name)), None)
    if leaked:
        # The SDK would bill it in place of the Console sign-in, and every other child of this shell has it too.
        raise Stop(f"{leaked} is set in this shell. Unset it: every process started from here inherits it")
    # Another service's key is no business of an agent's either, and the SDK passes this environment on.
    # And a cloud provider's switch would bill that provider.
    blank = {name: "" for name in os.environ if name.endswith("_API_KEY") or name in ("CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY")}
    if keychain:
        try:
            done = subprocess.run(["security", "find-generic-password", "-s", keychain, "-w"], capture_output=True, text=True, timeout=60)
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise Stop(f"the Keychain could not be asked: {type(exc).__name__}") from None
        secret = done.stdout.strip()
        if done.returncode or not secret:
            raise Stop(f"the Keychain holds no item named {keychain!r}, or would not give it")
        # Scrubbed, so a test command an agent runs does not inherit the key.
        return Credential(f"the Keychain item {keychain!r}", {**blank, "ANTHROPIC_API_KEY": secret, "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB": "1"}, secret)
    place = home()
    if not any((place / name).is_file() for name in (".claude.json", ".credentials.json")):
        raise Stop(f"no Console sign-in at {place}. Make one with: CLAUDE_CONFIG_DIR={place} claude /login")
    return Credential(f"the Console sign-in in {place}", {**blank, "CLAUDE_CONFIG_DIR": str(place)})
