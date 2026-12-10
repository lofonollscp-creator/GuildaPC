// SPDX-License-Identifier: GPL-3.0-or-later
import { beforeEach, describe, expect, it } from "vitest";
import type { Bridge, FileOffer } from "./bridge";
import {
  ApprovalPrompt,
  AssistantMessage,
  Chat,
  MAX_ATTACHMENTS,
  Notice,
  ToolCall,
  UserMessage,
  fileName,
  isAbsolute,
  pretty,
} from "./chat.svelte";
import { type CoreNotification, type InitializeResult, type SessionOpenResult, errorMessage } from "./protocol";

const INFO: InitializeResult = {
  protocol: 1,
  core_version: "0.8.0",
  history: { enabled: true, encrypted: true },
  providers: [{ name: "anthropic", model: null, default: true }],
  privileged: false,
  ui: { frontend: "tauri", hotkey: "Ctrl+Alt+Space" },
  features: ["attachments"],
};

const OPENED: SessionOpenResult = {
  session_id: "s1",
  conversation_id: null,
  provider: "anthropic",
  model: "m1",
  saved: true,
  notices: [],
  messages: [],
};

/** A Bridge whose answers the test sets, recording every call. */
class FakeBridge implements Bridge {
  calls: [string, ...unknown[]][] = [];
  info: InitializeResult = INFO;
  opened: SessionOpenResult = OPENED;
  asked: FileOffer = { paths: [], folders: [] };
  picked: string[] = [];
  fail: Partial<Record<string, Error>> = {};
  handlers: {
    notification?: (n: CoreNotification) => void;
    closed?: (reason: string | null) => void;
    files?: (f: FileOffer) => void;
  } = {};
  unsubscribed = 0;

  #call<T>(name: string, value: T, ...args: unknown[]): Promise<T> {
    this.calls.push([name, ...args]);
    const failure = this.fail[name];
    return failure ? Promise.reject(failure) : Promise.resolve(value);
  }
  #sub(): () => void {
    return () => this.unsubscribed++;
  }

  connect = () => this.#call("connect", this.info);
  open = (options: object) => this.#call("open", this.opened, options);
  close = (id: string) => this.#call("close", undefined, id);
  send = (id: string, text: string, files: string[]) => this.#call("send", { turn_id: "t1" }, id, text, files);
  cancel = (turn: string) => this.#call("cancel", undefined, turn);
  respond = (id: string, ok: boolean) => this.#call("respond", undefined, id, ok);
  history = () => this.#call("history", []);
  deleteHistory = (id: string | null) => this.#call("deleteHistory", 1, id);
  undo = (scope: string) => this.#call("undo", { id: "u1", summary: "restored a.txt" }, scope);
  pickFiles = () => this.#call("pickFiles", this.picked);
  takeAsked = () => this.#call("takeAsked", this.asked);
  onNotification = async (h: (n: CoreNotification) => void) => ((this.handlers.notification = h), this.#sub());
  onClosed = async (h: (r: string | null) => void) => ((this.handlers.closed = h), this.#sub());
  onFiles = async (h: (f: FileOffer) => void) => ((this.handlers.files = h), this.#sub());

  emit(n: CoreNotification): void {
    this.handlers.notification!(n);
  }
}

const base = { turn_id: "t1", session_id: "s1" };
const usage = { input: 10, output: 5, cache_read: 2, cache_write: 1 };

function completed(extra: Partial<Record<string, unknown>> = {}): CoreNotification {
  return {
    method: "turn.completed",
    params: {
      ...base,
      stop_reason: "end_turn",
      detail: "",
      provider: "anthropic",
      model: "m2",
      usage,
      cost: "$0.01",
      conversation_id: "c1",
      ...extra,
    },
  } as CoreNotification;
}

let bridge: FakeBridge;
let chat: Chat;

beforeEach(async () => {
  bridge = new FakeBridge();
  chat = new Chat(bridge);
});

describe("starting", () => {
  it("connects, opens a session and queues the files Explorer asked about", async () => {
    bridge.asked = { paths: ["C:\\Users\\a\\note.txt"], folders: ["C:\\Users\\a\\Docs"] };
    expect(await chat.start()).toBe(true);
    expect(chat.connected).toBe(true);
    expect(chat.sessionId).toBe("s1");
    expect(chat.status).toBe("anthropic · m1");
    expect(chat.pendingAttachments).toEqual(["C:\\Users\\a\\note.txt"]);
    expect(chat.draftAddition).toBe("Folder: C:\\Users\\a\\Docs");
    expect(bridge.calls.map((c) => c[0])).toEqual(["connect", "open", "takeAsked"]);
  });

  it("shows why it cannot connect", async () => {
    bridge.fail.connect = new Error("guilda-core is not running");
    expect(await chat.start()).toBe(false);
    expect(chat.connected).toBe(false);
    expect(chat.status).toBe("disconnected");
    expect((chat.items[0] as Notice).text).toBe("guilda-core is not running");
  });

  it("unsubscribes on stop", async () => {
    await chat.start();
    chat.stop();
    expect(bridge.unsubscribed).toBe(3);
  });

  it("files and folders arrive from drops", async () => {
    await chat.start();
    bridge.handlers.files!({ paths: ["/home/a/x.png"], folders: ["/home/a/docs"] });
    expect(chat.pendingAttachments).toEqual(["/home/a/x.png"]);
    expect(chat.draftAddition).toBe("Folder: /home/a/docs");
  });
});

describe("opening", () => {
  it("shows a stored conversation", async () => {
    bridge.opened = {
      ...OPENED,
      conversation_id: "c1",
      notices: ["Resumed"],
      messages: [
        { role: "user", text: "Hi", tools: [], attachments: [{ name: "a.txt", media_type: "text/plain" }] },
        { role: "assistant", text: "Hello", tools: [{ name: "read_file", is_error: true }] },
        { role: "user", text: "Bye", tools: [] },
      ],
    };
    await chat.start({ conversation_id: "c1" });
    const [user, tool, answer, user2, notice] = chat.items;
    expect((user as UserMessage).attachmentsText).toBe("Attached: a.txt");
    expect(tool).toBeInstanceOf(ToolCall);
    expect((tool as ToolCall).isError).toBe(true);
    expect((tool as ToolCall).finished).toBe(true);
    expect((answer as AssistantMessage).text).toBe("Hello");
    expect((user2 as UserMessage).attachmentsText).toBe("");
    expect((notice as Notice).isError).toBe(false);
    expect(chat.conversationId).toBe("c1");
    expect(bridge.calls[1]).toEqual(["open", { conversation_id: "c1" }]);
  });

  it("closes the current session first and reports errors", async () => {
    await chat.start();
    bridge.fail.open = new Error("unknown provider");
    expect(await chat.open({ provider: "nope" })).toBe(false);
    expect(bridge.calls.some((c) => c[0] === "close" && c[1] === "s1")).toBe(true);
    expect((chat.items.at(-1) as Notice).text).toBe("unknown provider");
  });
});

describe("attachments", () => {
  beforeEach(async () => {
    await chat.start();
  });

  it("keeps absolute paths once, case-insensitively", () => {
    expect(chat.addAttachments(["C:\\a.txt", "c:\\A.TXT", "relative.txt", "/b.png"])).toBe(2);
    expect(chat.pendingAttachments).toEqual(["C:\\a.txt", "/b.png"]);
    chat.removeAttachments();
    expect(chat.pendingAttachments).toEqual([]);
  });

  it("stops at the limit", () => {
    const many = Array.from({ length: MAX_ATTACHMENTS + 2 }, (_, i) => `/f${i}`);
    expect(chat.addAttachments(many)).toBe(MAX_ATTACHMENTS);
    expect((chat.items.at(-1) as Notice).text).toContain("At most 10");
  });

  it("refuses when the core cannot receive files", async () => {
    bridge = new FakeBridge();
    bridge.info = { ...INFO, features: undefined };
    chat = new Chat(bridge);
    await chat.start();
    expect(chat.supportsAttachments).toBe(false);
    expect(chat.addAttachments(["/a"])).toBe(0);
    expect((chat.items.at(-1) as Notice).isError).toBe(true);
    expect(chat.addAttachments([])).toBe(0);
  });

  it("picks files through the bridge", async () => {
    bridge.picked = ["/a.txt"];
    expect(await chat.pickFiles()).toBe(1);
    bridge.fail.pickFiles = new Error("dialog failed");
    expect(await chat.pickFiles()).toBe(0);
    expect((chat.items.at(-1) as Notice).text).toBe("dialog failed");
  });
});

describe("sending", () => {
  beforeEach(async () => {
    await chat.start();
  });

  it("sends the text with the pending files, then clears them", async () => {
    chat.addAttachments(["C:\\docs\\note.txt"]);
    expect(await chat.send("What is this?")).toBe(true);
    expect(bridge.calls.at(-1)).toEqual(["send", "s1", "What is this?", ["C:\\docs\\note.txt"]]);
    expect((chat.items.at(-1) as UserMessage).attachmentsText).toBe("Attached: note.txt");
    expect(chat.pendingAttachments).toEqual([]);
    expect(chat.isBusy).toBe(true);
    expect(chat.status).toBe("thinking…");
  });

  it("does nothing when empty, busy or without a session", async () => {
    expect(await chat.send("   ")).toBe(false);
    await chat.send("one");
    expect(await chat.send("two")).toBe(false);
    expect(bridge.calls.filter((c) => c[0] === "send")).toHaveLength(1);
  });

  it("keeps the files and removes the message when the daemon refuses", async () => {
    chat.addAttachments(["/data.bin"]);
    bridge.fail.send = Object.assign(new Error("data.bin is not text or an image"), { code: -32008 });
    expect(await chat.send("look")).toBe(false);
    expect(chat.items.some((i) => i instanceof UserMessage)).toBe(false);
    expect((chat.items.at(-1) as Notice).text).toBe("data.bin is not text or an image");
    expect(chat.pendingAttachments).toEqual(["/data.bin"]);
    expect(chat.isBusy).toBe(false);
  });

  it("cancels the running turn and reports a failed cancel", async () => {
    await chat.cancel(); // no turn yet: nothing to do
    expect(bridge.calls.some((c) => c[0] === "cancel")).toBe(false);
    await chat.send("long");
    await chat.cancel();
    expect(bridge.calls.at(-1)).toEqual(["cancel", "t1"]);
    bridge.fail.cancel = new Error("unknown turn");
    await chat.cancel();
    expect((chat.items.at(-1) as Notice).text).toBe("unknown turn");
  });
});

describe("notifications", () => {
  beforeEach(async () => {
    await chat.start();
    await chat.send("go");
  });

  it("streams text into one bubble and starts a new one after a tool", () => {
    bridge.emit({ method: "turn.text", params: { ...base, text: "Hi " } });
    bridge.emit({ method: "turn.text", params: { ...base, text: "there" } });
    bridge.emit({
      method: "turn.tool_started",
      params: { ...base, call_id: "k1", name: "read_file", input: { path: "a" }, decision: "allowed" },
    });
    bridge.emit({ method: "turn.tool_finished", params: { ...base, call_id: "k1", is_error: false, content: "ok" } });
    bridge.emit({ method: "turn.tool_finished", params: { ...base, call_id: "zz", is_error: true, content: "?" } });
    bridge.emit({ method: "turn.text", params: { ...base, text: "Done" } });
    const kinds = chat.items.map((i) => i.kind);
    expect(kinds).toEqual(["user", "assistant", "tool", "assistant"]);
    expect((chat.items[1] as AssistantMessage).text).toBe("Hi there");
    const tool = chat.items[2] as ToolCall;
    expect([tool.input, tool.result, tool.finished]).toEqual([pretty({ path: "a" }), "ok", true]);
  });

  it("ignores other sessions", () => {
    bridge.emit({ method: "turn.text", params: { ...base, session_id: "other", text: "x" } });
    expect(chat.items).toHaveLength(1);
  });

  it("follows a provider switch", () => {
    bridge.emit({
      method: "turn.provider_switched",
      params: { ...base, from: "anthropic", to: "gemini", model: "g1", reason: "overloaded" },
    });
    expect(chat.provider).toBe("gemini");
    expect((chat.items.at(-1) as Notice).text).toBe("anthropic failed (overloaded); continuing with gemini · g1");
  });

  it("asks for approval and records how it ended", async () => {
    bridge.emit({
      method: "approval.requested",
      params: { ...base, approval_id: "a1", tool: "set_setting", tier: "T2", input: {}, reason: "plan", timeout_s: 120 },
    });
    const prompt = chat.items.at(-1) as ApprovalPrompt;
    expect(prompt.isSystemChange).toBe(true);
    expect(chat.pendingApprovals).toBe(1);
    expect(chat.status).toBe("waiting for your approval");
    await chat.respond(prompt, true);
    expect(bridge.calls.at(-1)).toEqual(["respond", "a1", true]);
    bridge.emit({ method: "approval.closed", params: { approval_id: "a1", outcome: "approved" } });
    bridge.emit({ method: "approval.closed", params: { approval_id: "unknown", outcome: "expired" } });
    expect(prompt.outcome).toBe("approved");
    expect(prompt.isPending).toBe(false);
    expect(chat.pendingApprovals).toBe(0);
    await chat.respond(prompt, false); // already answered: nothing sent
    expect(bridge.calls.filter((c) => c[0] === "respond")).toHaveLength(1);
  });

  it("shows a failed answer to an approval", async () => {
    bridge.emit({
      method: "approval.requested",
      params: { ...base, approval_id: "a2", tool: "write_file", tier: "T1", input: {}, reason: "r", timeout_s: 60 },
    });
    const prompt = chat.items.at(-1) as ApprovalPrompt;
    expect(prompt.isSystemChange).toBe(false);
    bridge.fail.respond = new Error("expired");
    await chat.respond(prompt, false);
    expect((chat.items.at(-1) as Notice).text).toBe("expired");
    expect(prompt.answering).toBe(false);
  });

  it("completes a turn with usage and cost", () => {
    bridge.emit(completed());
    expect(chat.isBusy).toBe(false);
    expect(chat.conversationId).toBe("c1");
    expect(chat.model).toBe("m2");
    expect(chat.status).toBe("anthropic · m2 · 13 in, 5 out · $0.01");
  });

  it("explains refusals and cut answers", () => {
    bridge.emit(completed({ stop_reason: "refusal", detail: "", conversation_id: null }));
    expect((chat.items.at(-1) as Notice).text).toBe("The model declined: no details");
    expect(chat.conversationId).toBeNull();
    bridge.emit(completed({ stop_reason: "refusal", detail: "policy" }));
    expect((chat.items.at(-1) as Notice).text).toBe("The model declined: policy");
    bridge.emit(completed({ stop_reason: "max_tokens" }));
    expect((chat.items.at(-1) as Notice).isError).toBe(false);
  });

  it("reports failures and a stop", () => {
    bridge.emit({ method: "turn.failed", params: { ...base, code: "provider", message: "rate limited" } });
    expect((chat.items.at(-1) as Notice).isError).toBe(true);
    bridge.emit({ method: "turn.failed", params: { ...base, code: "cancelled", message: "" } });
    expect((chat.items.at(-1) as Notice).text).toBe("Stopped.");
    expect(chat.status).toBe("");
  });

  it("cancels pending approvals when the connection is lost", () => {
    bridge.emit({
      method: "approval.requested",
      params: { ...base, approval_id: "a3", tool: "t", tier: "T1", input: undefined, reason: "r", timeout_s: 1 },
    });
    bridge.handlers.closed!(null);
    expect((chat.items.at(-2) as ApprovalPrompt).outcome).toBe("cancelled");
    expect((chat.items.at(-2) as ApprovalPrompt).input).toBe("");
    expect(chat.connected).toBe(false);
    expect(chat.status).toBe("disconnected");
  });
});

describe("undo", () => {
  it("reports what was undone, or why not", async () => {
    await chat.start();
    expect(await chat.undo("user")).toBe(true);
    expect((chat.items.at(-1) as Notice).text).toBe("Undone u1: restored a.txt");
    bridge.fail.undo = new Error("nothing to undo");
    expect(await chat.undo("system")).toBe(false);
  });
});

describe("helpers", () => {
  it("names files of both systems", () => {
    expect(fileName("C:\\Users\\a\\note.txt")).toBe("note.txt");
    expect(fileName("/home/a/docs/")).toBe("docs");
    expect(fileName("plain")).toBe("plain");
  });

  it("knows absolute paths of both systems", () => {
    for (const p of ["C:\\a", "c:/a", "\\\\server\\share", "/a"]) expect(isAbsolute(p)).toBe(true);
    for (const p of ["a", "C:a", "..\\a"]) expect(isAbsolute(p)).toBe(false);
  });

  it("turns any error into a message", () => {
    expect(errorMessage({ code: -32008, message: "refused" })).toBe("refused");
    expect(errorMessage("plain")).toBe("plain");
  });
});
