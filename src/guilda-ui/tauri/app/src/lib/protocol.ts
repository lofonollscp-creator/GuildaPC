// SPDX-License-Identifier: GPL-3.0-or-later
// The parts of guilda-core protocol v1.1 the chat window reads (src/guilda-core/protocol/guilda-core.schema.json).

export interface InitializeResult {
  protocol: number;
  core_version: string;
  history: { enabled: boolean; encrypted: boolean };
  providers: { name: string; model: string | null; default: boolean }[];
  privileged: boolean;
  ui: { frontend: string; hotkey: string };
  features?: string[];
}

export interface DisplayMessage {
  role: "user" | "assistant";
  text: string;
  tools: { name: string; is_error: boolean }[];
  attachments?: { name: string; media_type: string }[];
}

export interface SessionOpenResult {
  session_id: string;
  conversation_id: string | null;
  provider: string;
  model: string;
  saved: boolean;
  notices: string[];
  messages: DisplayMessage[];
}

export interface OpenOptions {
  provider?: string;
  conversation_id?: string;
  save?: boolean;
}

export interface ConversationInfo {
  id: string;
  title: string;
  updated: string;
  provider: string;
  model: string;
  messages: number;
  readable: boolean;
}

export interface Usage {
  input: number;
  output: number;
  cache_read: number;
  cache_write: number;
}

export type CoreNotification =
  | { method: "turn.text"; params: { turn_id: string; session_id: string; text: string } }
  | {
      method: "turn.provider_switched";
      params: { turn_id: string; session_id: string; from: string; to: string; model: string; reason: string };
    }
  | {
      method: "turn.tool_started";
      params: { turn_id: string; session_id: string; call_id: string; name: string; input: unknown; decision: string };
    }
  | {
      method: "turn.tool_finished";
      params: { turn_id: string; session_id: string; call_id: string; is_error: boolean; content: string };
    }
  | {
      method: "approval.requested";
      params: {
        approval_id: string;
        turn_id: string;
        session_id: string;
        tool: string;
        tier: string;
        input: unknown;
        reason: string;
        timeout_s: number;
      };
    }
  | { method: "approval.closed"; params: { approval_id: string; outcome: string } }
  | {
      method: "turn.completed";
      params: {
        turn_id: string;
        session_id: string;
        stop_reason: string;
        detail: string;
        provider: string;
        model: string;
        usage: Usage;
        cost: string;
        conversation_id: string | null;
      };
    }
  | { method: "turn.failed"; params: { turn_id: string; session_id: string; code: string; message: string } };

/** How a command fails: a JSON-RPC error from the daemon (code set) or a local one (code null). */
export interface CommandError {
  code: number | null;
  message: string;
  data?: unknown;
}

export function errorMessage(error: unknown): string {
  if (typeof error === "object" && error !== null && "message" in error) {
    return String((error as { message: unknown }).message);
  }
  return String(error);
}
