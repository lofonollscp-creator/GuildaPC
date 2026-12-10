// SPDX-License-Identifier: GPL-3.0-or-later
// What the view model needs from the Rust side. The app passes the Tauri implementation (tauri.ts);
// tests pass a fake.

import type { ConversationInfo, CoreNotification, InitializeResult, OpenOptions, SessionOpenResult } from "./protocol";

/** Files the user chose (attachable) and folders (offered as text). */
export interface FileOffer {
  paths: string[];
  folders: string[];
}

export interface Bridge {
  connect(): Promise<InitializeResult>;
  open(options: OpenOptions): Promise<SessionOpenResult>;
  close(sessionId: string): Promise<void>;
  send(sessionId: string, text: string, attachments: string[]): Promise<{ turn_id: string }>;
  cancel(turnId: string): Promise<void>;
  respond(approvalId: string, approved: boolean): Promise<void>;
  history(): Promise<ConversationInfo[]>;
  deleteHistory(conversationId: string | null): Promise<number>;
  undo(scope: "user" | "system"): Promise<{ id: string; summary: string }>;
  pickFiles(): Promise<string[]>;
  takeAsked(): Promise<FileOffer>;
  /** Subscriptions; each returns its unsubscribe function. */
  onNotification(handler: (n: CoreNotification) => void): Promise<() => void>;
  onClosed(handler: (reason: string | null) => void): Promise<() => void>;
  onFiles(handler: (files: FileOffer) => void): Promise<() => void>;
}
