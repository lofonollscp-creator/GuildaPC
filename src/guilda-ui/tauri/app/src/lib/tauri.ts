// SPDX-License-Identifier: GPL-3.0-or-later
// The Bridge over Tauri commands and events (src-tauri/src/lib.rs). Thin on purpose: no logic to test here.

import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import type { Bridge, FileOffer } from "./bridge";
import type { ConversationInfo, CoreNotification, InitializeResult, SessionOpenResult } from "./protocol";

export const tauriBridge: Bridge = {
  connect: () => invoke<InitializeResult>("connect"),
  open: (options) => invoke<SessionOpenResult>("session_open", { options }),
  close: async (sessionId) => {
    await invoke("session_close", { sessionId });
  },
  send: (sessionId, text, attachments) => invoke<{ turn_id: string }>("session_send", { sessionId, text, attachments }),
  cancel: async (turnId) => {
    await invoke("turn_cancel", { turnId });
  },
  respond: async (approvalId, approved) => {
    await invoke("approval_respond", { approvalId, approved });
  },
  history: async () => (await invoke<{ conversations: ConversationInfo[] }>("history_list")).conversations,
  deleteHistory: async (conversationId) =>
    (await invoke<{ deleted: number }>("history_delete", { conversationId })).deleted,
  undo: (scope) => invoke<{ id: string; summary: string }>("undo_apply", { scope }),
  pickFiles: () => invoke<string[]>("pick_files"),
  takeAsked: () => invoke<FileOffer>("take_asked"),
  onNotification: (handler) => listen<CoreNotification>("guilda://notification", (e) => handler(e.payload)),
  onClosed: (handler) => listen<{ reason: string | null }>("guilda://closed", (e) => handler(e.payload.reason)),
  onFiles: (handler) => listen<FileOffer>("guilda://files", (e) => handler(e.payload)),
};
