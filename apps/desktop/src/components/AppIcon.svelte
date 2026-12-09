<script lang="ts" module>
  import { invoke } from "@tauri-apps/api/core";
  const cache = new Map<string, Promise<string | null>>();
  function load(key: string): Promise<string | null> {
    if (!cache.has(key)) cache.set(key, invoke<string | null>("app_icon", { editor: key }).catch(() => null));
    return cache.get(key)!;
  }
</script>

<script lang="ts">
  // The app a chat runs in, as its real installed icon (a line symbol when it is not installed).
  import Icon from "./Icon.svelte";

  let { editor, size = 16 }: { editor?: string; size?: number } = $props();
  let src = $state<string | null>(null);
  $effect(() => {
    const key = editor ?? "";
    void load(key).then((v) => (src = v));
  });
  const label = $derived(editor ? ({ code: "Visual Studio Code", cursor: "Cursor", vscodium: "VSCodium", insiders: "Visual Studio Code - Insiders", windsurf: "Windsurf", antigravity: "Antigravity IDE" } as Record<string, string>)[editor] ?? editor : "Terminal");
</script>

<span class="appicon" style="width:{size}px;height:{size}px" title={label} aria-label={label}>
  {#if src}
    <img {src} width={size} height={size} alt="" />
  {:else}
    <Icon name={editor ? "code" : "terminal"} size={size * 0.85} stroke={1.8} color="var(--muted)" />
  {/if}
</span>

<style>
  .appicon { display: inline-flex; align-items: center; justify-content: center; flex: none; }
  img { display: block; }
</style>
