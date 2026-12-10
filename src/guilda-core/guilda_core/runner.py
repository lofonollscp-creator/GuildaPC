# SPDX-License-Identifier: Apache-2.0
"""Running one tool call under the policy: shared by the chat session and guilda-mcp (ADR-0016).

Order: the tool must exist, its input must validate, the policy decides. An ASK decision is previewed
(T2: GuildaPrivSvc's plan) and put to the approver. Handlers and previews may block, so they run off
the event loop. Output that may hold other people's text is wrapped in <untrusted>.
"""

from __future__ import annotations

import asyncio
import inspect

from guilda_core.policy import Approver, Decision, Policy
from guilda_core.tools.base import Tool, ToolError, ToolRegistry, validate_input
from guilda_core.types import ToolResult, ToolStarted, ToolUse


async def approve(approver: Approver | None, tool: Tool, call: ToolUse, reason: str) -> bool:
    """Without an approver, ASK means no. Only a literal True approves."""
    if approver is None:
        return False
    answer = approver(tool, call.input, reason)
    if inspect.isawaitable(answer):
        answer = await answer
    return answer is True


def mark_untrusted(source: str, output: str) -> str:
    """Wrap output the model must treat as data; the content cannot close the tag early."""
    output = output.replace("</untrusted", "&lt;/untrusted")
    return f'<untrusted source="{source}">\n{output}\n</untrusted>'


async def run_tool(tools: ToolRegistry, policy: Policy, approver: Approver | None,
                   call: ToolUse) -> tuple[ToolStarted, ToolResult]:
    tool = tools.get(call.name)
    if tool is None:
        return ToolStarted(call, "unknown"), ToolResult(call.id, f"unknown tool '{call.name}'", is_error=True)
    errors = validate_input(tool.input_schema, call.input)
    if errors:
        return ToolStarted(call, "invalid"), ToolResult(call.id, "invalid input: " + "; ".join(errors), True)
    verdict = policy.evaluate(tool)
    reason = verdict.reason
    if verdict.decision == Decision.ASK and tool.preview is not None and approver is not None:
        try:
            reason = f"{reason}\n{await asyncio.to_thread(tool.preview, call.input)}"
        except ToolError as exc:
            return ToolStarted(call, "refused"), ToolResult(call.id, str(exc), is_error=True)
    if verdict.decision == Decision.DENY or (
        verdict.decision == Decision.ASK and not await approve(approver, tool, call, reason)
    ):
        return ToolStarted(call, "denied"), ToolResult(call.id, f"not allowed: {verdict.reason}", is_error=True)
    try:
        output = await asyncio.to_thread(tool.handler, call.input)
    except ToolError as exc:
        return ToolStarted(call, "allowed"), ToolResult(call.id, str(exc), is_error=True)
    except OSError as exc:
        return ToolStarted(call, "allowed"), ToolResult(call.id, f"{type(exc).__name__}: {exc}", is_error=True)
    if tool.untrusted_output:
        output = mark_untrusted(tool.name, output)
    return ToolStarted(call, "allowed"), ToolResult(call.id, output)
