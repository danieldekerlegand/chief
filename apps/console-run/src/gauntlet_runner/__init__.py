"""The gauntlet runner: map, plan and judge a feature set on the Claude Agent SDK. Design: docs/explanation/console-runs.md."""
from pathlib import Path

# This checkout of Chief holds the prompts, the observation contract and `chief gen`.
CHIEF = Path(__file__).resolve().parents[4]


class Stop(Exception):
    """The run cannot go on. `kind` is `paused` when nothing is wrong with the work, else `failed`."""

    def __init__(self, reason: str, kind: str = "failed", stage: str | None = None):
        super().__init__(reason)
        self.kind, self.stage = kind, stage
