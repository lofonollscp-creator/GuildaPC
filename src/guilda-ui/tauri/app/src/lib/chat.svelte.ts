// SPDX-License-Identifier: GPL-3.0-or-later
// The state of the chat window, independent of the markup so it is tested with Vitest. It mirrors the
// WinUI shell's ChatViewModel (src/guilda-ui/winui/src/Guilda.Ui.Client/ChatViewModel.cs).

import type { Bridge } from "./bridge";
import { type CoreNotification, type InitializeResult, type OpenOptions, errorMessage } from "./protocol";

export const MAX_ATTACHMENTS = 10;
export const PENDING = "pending";

export class UserMessage {
  readonly kind = "user";
  constructor(
    readonly text: string,
    readonly attachments: string[] = [],
  ) {}
  get attachmentsText(): string {
    return this.attachments.length === 0 ? "" : `Attached: ${this.attachments.join(", ")}`;
  }
}

export class AssistantMessage {
  readonly kind = "assistant";
  text = $state("");
}

export class ToolCall {
  readonly kind = "tool";
  result = $state("");
  isError = $state(false);
  finished = $state(false);
  constructor(
    readonly callId: string,
    readonly name: string,
    readonly input: string,
    readonly decision: string,
  ) {}
}

/** A change waiting for the user. For system changes `reason` holds GuildaPrivSvc's plan, which the
 * service asks about once more in its own Windows dialog. */
export class ApprovalPrompt {
  readonly kind = "approval";
  outcome = $state(PENDING);
  answering = $state(false);
  constructor(
    readonly approvalId: string,
    readonly tool: string,
    readonly tier: string,
    readonly reason: string,
    readonly input: string,
    readonly timeoutSeconds: number,
  ) {}
  get isSystemChange(): boolean {
    return this.tier === "T2";
  }
  /** The buttons are live only while the daemon waits and no answer is on its way. */
  get isPending(): boolean {
    return this.outcome === PENDING && !this.answering;
  }
}

export class Notice {
  readonly kind = "notice";
  constructor(
    readonly text: string,
    readonly isError: boolean,
  ) {}
}

export type ChatItem = UserMessage | AssistantMessage | ToolCall | ApprovalPrompt | Notice;

/** The file name of a Windows or POSIX path, whatever OS this runs on. */
export function fileName(path: string): string {
  const trimmed = path.replace(/[\\/]+$/, "");
  return trimmed.slice(Math.max(trimmed.lastIndexOf("\\"), trimmed.lastIndexOf("/")) + 1);
}

export function isAbsolute(path: string): boolean {
  return path.startsWith("/") || path.startsWith("\\\\") || /^[A-Za-z]:[\\/]/.test(path);
}

export function pretty(value: unknown): string {
  return value === undefined ? "" : JSON.stringify(value, null, 2);
}

export class Chat {
  items: ChatItem[] = $state([]);
  pendingAttachments: string[] = $state([]);
  /** Text the window adds to the input box (folders dropped or asked about, which are not attached). */
  draftAddition = $state("");
  info: InitializeResult | null = $state(null);
  sessionId: string | null = $state(null);
  conversationId: string | null = $state(null);
  provider = $state("");
  model = $state("");
  status = $state("");
  isBusy = $state(false);
  saved = $state(false);
  connected = $state(false);

  #approvals = new Map<string, ApprovalPrompt>();
  #tools = new Map<string, ToolCall>();
  #answer: AssistantMessage | null = null;
  #turnId: string | null = null;
  #unsubscribe: (() => void)[] = [];

  constructor(private readonly bridge: Bridge) {}

  get supportsAttachments(): boolean {
    return this.info?.features?.includes("attachments") ?? false;
  }

  get pendingApprovals(): number {
    let count = 0;
    for (const prompt of this.#approvals.values()) {
      if (prompt.outcome === PENDING) count++;
    }
    return count;
  }

  /** Subscribe, connect and open a session; files from Explorer's "Ask Guilda" are queued. */
  async start(options: OpenOptions = {}): Promise<boolean> {
    this.#unsubscribe.push(
      await this.bridge.onNotification((n) => this.handle(n)),
      await this.bridge.onClosed(() => this.onDisconnected()),
      await this.bridge.onFiles((f) => this.offer(f.paths, f.folders)),
    );
    try {
      this.info = await this.bridge.connect();
      this.connected = true;
    } catch (error) {
      this.items.push(new Notice(errorMessage(error), true));
      this.status = "disconnected";
      return false;
    }
    const opened = await this.open(options);
    try {
      const asked = await this.bridge.takeAsked();
      this.offer(asked.paths, asked.folders);
    } catch (error) {
      this.items.push(new Notice(errorMessage(error), true));
    }
    return opened;
  }

  stop(): void {
    for (const unsubscribe of this.#unsubscribe.splice(0)) unsubscribe();
  }

  /** Open a new session (or resume a conversation), closing the current one. Errors become a notice. */
  async open(options: OpenOptions = {}): Promise<boolean> {
    try {
      if (this.sessionId !== null) await this.bridge.close(this.sessionId);
      const opened = await this.bridge.open(options);
      this.#reset();
      this.sessionId = opened.session_id;
      this.conversationId = opened.conversation_id;
      this.provider = opened.provider;
      this.model = opened.model;
      this.saved = opened.saved;
      for (const message of opened.messages) {
        if (message.role === "user") {
          this.items.push(new UserMessage(message.text, (message.attachments ?? []).map((a) => a.name)));
        } else {
          for (const tool of message.tools) {
            const call = new ToolCall("", tool.name, "", "allowed");
            call.finished = true;
            call.isError = tool.is_error;
            this.items.push(call);
          }
          const answer = new AssistantMessage();
          answer.text = message.text;
          this.items.push(answer);
        }
      }
      for (const notice of opened.notices) this.items.push(new Notice(notice, false));
      this.status = `${this.provider} · ${this.model}`;
      return true;
    } catch (error) {
      this.items.push(new Notice(errorMessage(error), true));
      return false;
    }
  }

  /** Queue files for the next message: absolute paths only, no duplicates, at most MAX_ATTACHMENTS. */
  addAttachments(paths: string[]): number {
    if (paths.length === 0) return 0;
    if (!this.supportsAttachments) {
      this.items.push(new Notice("This version of guilda-core cannot receive files.", true));
      return 0;
    }
    let added = 0;
    for (const path of paths) {
      if (this.pendingAttachments.length >= MAX_ATTACHMENTS) {
        this.items.push(new Notice(`At most ${MAX_ATTACHMENTS} files per message.`, true));
        break;
      }
      const lower = path.toLowerCase();
      if (isAbsolute(path) && !this.pendingAttachments.some((p) => p.toLowerCase() === lower)) {
        this.pendingAttachments.push(path);
        added++;
      }
    }
    return added;
  }

  removeAttachments(): void {
    this.pendingAttachments = [];
  }

  async pickFiles(): Promise<number> {
    try {
      return this.addAttachments(await this.bridge.pickFiles());
    } catch (error) {
      this.items.push(new Notice(errorMessage(error), true));
      return 0;
    }
  }

  /** Files dropped or asked about are attached; folders become text the user can send. */
  offer(paths: string[], folders: string[]): void {
    this.addAttachments(paths);
    if (folders.length > 0) this.draftAddition = folders.map((f) => `Folder: ${f}`).join("\n");
  }

  async send(text: string): Promise<boolean> {
    if (text.trim() === "" || this.isBusy || this.sessionId === null || !this.connected) return false;
    const files = [...this.pendingAttachments];
    const message = new UserMessage(text, files.map(fileName));
    this.items.push(message);
    this.#answer = null;
    this.isBusy = true;
    this.status = "thinking…";
    try {
      this.#turnId = (await this.bridge.send(this.sessionId, text, files)).turn_id;
      this.pendingAttachments = [];
      return true;
    } catch (error) {
      // Nothing was sent: the text and the files stay where the user can fix them.
      this.items.splice(this.items.indexOf(message), 1);
      this.items.push(new Notice(errorMessage(error), true));
      this.isBusy = false;
      this.status = "";
      return false;
    }
  }

  async cancel(): Promise<void> {
    if (this.#turnId === null) return;
    try {
      await this.bridge.cancel(this.#turnId);
    } catch (error) {
      this.items.push(new Notice(errorMessage(error), true));
    }
  }

  async respond(prompt: ApprovalPrompt, approved: boolean): Promise<void> {
    if (!prompt.isPending) return;
    prompt.answering = true;
    try {
      await this.bridge.respond(prompt.approvalId, approved);
    } catch (error) {
      // Expired or cancelled meanwhile: approval.closed says how it ended.
      this.items.push(new Notice(errorMessage(error), true));
    } finally {
      prompt.answering = false;
    }
  }

  /** Undo the latest change of a scope. System undos are confirmed again in GuildaPrivSvc's dialog. */
  async undo(scope: "user" | "system"): Promise<boolean> {
    try {
      const done = await this.bridge.undo(scope);
      this.items.push(new Notice(`Undone ${done.id}: ${done.summary}`, false));
      return true;
    } catch (error) {
      this.items.push(new Notice(errorMessage(error), true));
      return false;
    }
  }

  /** Apply one notification. Ones for other sessions are ignored. */
  handle(n: CoreNotification): void {
    if (n.method === "approval.closed") {
      const prompt = this.#approvals.get(n.params.approval_id);
      if (prompt) prompt.outcome = n.params.outcome;
      return;
    }
    if (n.params.session_id !== this.sessionId) return;
    switch (n.method) {
      case "turn.text":
        if (this.#answer === null) this.#answer = this.#add(new AssistantMessage());
        this.#answer.text += n.params.text;
        return;
      case "turn.provider_switched":
        this.items.push(
          new Notice(
            `${n.params.from} failed (${n.params.reason}); continuing with ${n.params.to} · ${n.params.model}`,
            false,
          ),
        );
        this.provider = n.params.to;
        this.model = n.params.model;
        return;
      case "turn.tool_started":
        this.#answer = null; // text after a tool goes into a new bubble
        this.#tools.set(
          n.params.call_id,
          this.#add(new ToolCall(n.params.call_id, n.params.name, pretty(n.params.input), n.params.decision)),
        );
        return;
      case "turn.tool_finished": {
        const call = this.#tools.get(n.params.call_id);
        if (call) {
          call.result = n.params.content;
          call.isError = n.params.is_error;
          call.finished = true;
        }
        return;
      }
      case "approval.requested": {
        this.#answer = null;
        const p = n.params;
        const prompt = this.#add(new ApprovalPrompt(p.approval_id, p.tool, p.tier, p.reason, pretty(p.input), p.timeout_s));
        this.#approvals.set(p.approval_id, prompt);
        this.status = "waiting for your approval";
        return;
      }
      case "turn.completed": {
        const p = n.params;
        this.#endTurn();
        if (p.conversation_id !== null) this.conversationId = p.conversation_id;
        if (p.stop_reason === "refusal") {
          this.items.push(new Notice(`The model declined: ${p.detail || "no details"}`, true));
        } else if (p.stop_reason === "max_tokens") {
          this.items.push(new Notice("The answer was cut at the token limit.", false));
        }
        this.provider = p.provider;
        this.model = p.model;
        const read = p.usage.input + p.usage.cache_read + p.usage.cache_write;
        this.status = `${p.provider} · ${p.model} · ${read} in, ${p.usage.output} out · ${p.cost}`;
        return;
      }
      case "turn.failed":
        this.#endTurn();
        this.items.push(
          new Notice(n.params.code === "cancelled" ? "Stopped." : n.params.message, n.params.code !== "cancelled"),
        );
        this.status = "";
        return;
    }
  }

  onDisconnected(): void {
    this.connected = false;
    this.#endTurn();
    for (const prompt of this.#approvals.values()) {
      if (prompt.outcome === PENDING) prompt.outcome = "cancelled";
    }
    this.items.push(new Notice("The connection to guilda-core was lost.", true));
    this.status = "disconnected";
  }

  #add<T extends ChatItem>(item: T): T {
    this.items.push(item);
    // $state proxies objects pushed into the array; class instances with $state fields stay as they are.
    return item;
  }

  #endTurn(): void {
    this.isBusy = false;
    this.#turnId = null;
    this.#answer = null;
  }

  #reset(): void {
    this.items = [];
    this.#approvals.clear();
    this.#tools.clear();
    this.#answer = null;
    this.#turnId = null;
    this.isBusy = false;
  }
}
