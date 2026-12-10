# SPDX-License-Identifier: Apache-2.0
"""Autonomy policy (spec 8.4).

T0 runs, T1 runs when it can be undone, T2 is asked (with GuildaPrivSvc's plan) and only exists when the
service is reachable, and T3 is never automated: those changes are for the user to make by hand.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from enum import Enum

from guilda_core.tools.base import RiskTier, Tool


class Decision(Enum):
    ALLOW = "allow"
    ASK = "ask"
    DENY = "deny"


@dataclass(frozen=True)
class Verdict:
    decision: Decision
    reason: str


# Asked when a decision is ASK; returns (or resolves to) True to run the tool. Without one, ASK means no.
# The CLI answers at once from the terminal; the daemon waits for the UI's approval.respond.
Approver = Callable[[Tool, dict[str, object], str], bool | Awaitable[bool]]


class Policy:
    def __init__(self, autonomy: str = "cautious", *, privileged_service: bool = False) -> None:
        self.autonomy = autonomy
        self.privileged_service = privileged_service

    def evaluate(self, tool: Tool) -> Verdict:
        if tool.tier == RiskTier.T0:
            return Verdict(Decision.ALLOW, "T0 read-only")
        if tool.tier == RiskTier.T1:
            if tool.always_ask:
                return Verdict(Decision.ASK, "T1 change to code GuildaOS loads: always approved by you")
            if not tool.reversible:
                return Verdict(Decision.ASK, "T1 change without undo")
            return Verdict(Decision.ALLOW, "T1 reversible user change (undo with 'guilda undo')")
        if not self.privileged_service:
            return Verdict(Decision.DENY, f"{tool.tier.name} system changes need GuildaPrivSvc (milestone W5)")
        if tool.tier == RiskTier.T2:
            return Verdict(Decision.ASK, "T2 system change: approve the plan")
        return Verdict(Decision.DENY, "T3 critical changes are never automated: make them by hand")
