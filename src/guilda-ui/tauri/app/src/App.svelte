<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<script lang="ts">
  import { type Chat, fileName } from "./lib/chat.svelte";

  let { chat }: { chat: Chat } = $props();
  let input = $state("");
  let list: HTMLElement | undefined = $state();

  // Folders dropped or asked about arrive as text for the input box.
  $effect(() => {
    if (chat.draftAddition !== "") {
      input = input === "" ? chat.draftAddition : `${input}\n${chat.draftAddition}`;
      chat.draftAddition = "";
    }
  });

  // Keep the newest message in view.
  $effect(() => {
    void chat.items.length;
    list?.lastElementChild?.scrollIntoView({ block: "end" });
  });

  async function send() {
    if (await chat.send(input)) input = "";
  }

  function onKey(event: KeyboardEvent) {
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault();
      void send();
    }
  }
</script>

<main>
  <header>
    <strong>Guilda</strong>
    <span class="status">{chat.status}</span>
    <button type="button" onclick={() => chat.open()} disabled={!chat.connected}>New chat</button>
  </header>

  <section class="items" bind:this={list} aria-live="polite">
    {#each chat.items as item, index (index)}
      {#if item.kind === "user"}
        <article class="user">
          <p>{item.text}</p>
          {#if item.attachmentsText}<small>{item.attachmentsText}</small>{/if}
        </article>
      {:else if item.kind === "assistant"}
        <article class="assistant"><p>{item.text}</p></article>
      {:else if item.kind === "tool"}
        <details class="tool" class:error={item.isError}>
          <summary>{item.finished ? (item.isError ? "✗" : "✓") : "…"} {item.name} <small>({item.decision})</small></summary>
          {#if item.input}<pre>{item.input}</pre>{/if}
          {#if item.result}<pre>{item.result}</pre>{/if}
        </details>
      {:else if item.kind === "approval"}
        <article class="approval" class:system={item.isSystemChange}>
          <p><strong>{item.isSystemChange ? "System change" : "Change"}: {item.tool}</strong></p>
          <p class="reason">{item.reason}</p>
          {#if item.input}<pre>{item.input}</pre>{/if}
          {#if item.outcome === "pending"}
            <div class="actions">
              <button type="button" disabled={!item.isPending} onclick={() => chat.respond(item, true)}>Approve</button>
              <button type="button" disabled={!item.isPending} onclick={() => chat.respond(item, false)}>Reject</button>
            </div>
            {#if item.isSystemChange}<small>Windows will ask once more before anything changes.</small>{/if}
          {:else}
            <small>{item.outcome}</small>
          {/if}
        </article>
      {:else}
        <p class="notice" class:error={item.isError}>{item.text}</p>
      {/if}
    {/each}
  </section>

  {#if chat.pendingAttachments.length > 0}
    <div class="pending">
      <span>To send: {chat.pendingAttachments.map(fileName).join(", ")}</span>
      <button type="button" class="link" onclick={() => chat.removeAttachments()}>Remove files</button>
    </div>
  {/if}

  <footer>
    {#if chat.supportsAttachments}
      <button type="button" title="Attach files" aria-label="Attach files" onclick={() => chat.pickFiles()}>📎</button>
    {/if}
    <textarea
      bind:value={input}
      onkeydown={onKey}
      rows="2"
      placeholder="Ask Guilda… (Enter sends, Shift+Enter for a new line)"
      disabled={!chat.connected}
    ></textarea>
    {#if chat.isBusy}
      <button type="button" onclick={() => chat.cancel()}>Stop</button>
    {:else}
      <button type="button" onclick={send} disabled={!chat.connected || input.trim() === ""}>Send</button>
    {/if}
  </footer>
</main>
