<script lang="ts">
  // Delegates > Images & video: one card per kind with its ordered models (the first that works
  // is used; one that fails moves last), a health dot each, and a Try it row that makes one and
  // shows it. Model Studio's media models come from its models list; ComfyUI's are templates.
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import type { MediaKind, MediaResult } from "../lib/types";
  import Notice from "../components/Notice.svelte";
  import Dropdown, { action, note } from "../components/Dropdown.svelte";

  /** Where Try it saves its files. */
  const TRY_FOLDER = "~/Pictures/Spillover/";

  const media = $derived(app.state?.delegate?.media);
  const kinds: MediaKind[] = ["image", "video"];
  const title = (k: MediaKind) => (k === "image" ? "Images" : "Video");
  const list = (k: MediaKind) => (k === "image" ? media?.image : media?.video) ?? [];
  const current = (k: MediaKind) => (k === "image" ? media?.currentImage : media?.currentVideo);

  let busy = $state(false);
  let looking = $state(false);
  let checking = $state(false);
  let prompts = $state<Record<MediaKind, string>>({ image: "", video: "" });
  let making = $state<MediaKind | undefined>(undefined);
  let results = $state<Partial<Record<MediaKind, MediaResult>>>({});
  let previews = $state<Partial<Record<MediaKind, string>>>({});
  let errors = $state<Partial<Record<MediaKind, string>>>({});

  const health = (ref: string) => media?.health.find((h) => h.model === ref);
  const tone = (ref: string) => { const h = health(ref); return !h ? "grey" : h.ok ? "ok" : "bad"; };
  const clock = (sec: number) => new Date(sec * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  const tip = (ref: string) => { const h = health(ref); return !h ? "Not checked yet" : `${h.ok ? "Working" : "Failed"}, ${clock(h.checkedAt)}`; };

  /** What a model does with an input image, when known. */
  function inputNote(k: MediaKind, ref: string) {
    const i = media?.imageInput?.[ref];
    if (i === "needs") return k === "image" ? "edits only" : "from an image only";
    if (i === "takes") return k === "image" ? "edits too" : "from an image too";
    return undefined;
  }
  /** Which of the list takes an input image: a run with one uses the first of these that works. */
  function editLine(k: MediaKind, refs: string[]) {
    const taking = refs.filter((r) => media?.imageInput?.[r] === "needs" || media?.imageInput?.[r] === "takes");
    const what = k === "image" ? "Edits (--image)" : "From a start image (--image)";
    return taking.length ? `${what}: ${taking.join(", then ")}. A run with an image uses the first of these that works.` : `${what}: none of these is known to take an image yet.`;
  }

  async function set(k: MediaKind, refs: string[], done: string) {
    busy = true;
    try { await app.delegate(["media", k, "set", refs.join(",")], done); } finally { busy = false; }
  }
  const move = (l: string[], i: number, by: number) => { const c = [...l]; [c[i], c[i + by]] = [c[i + by], c[i]]; return c; };

  async function lookAgain() {
    looking = true;
    try { await app.delegate(["media", "available", "--json"]); } finally { looking = false; }
  }

  async function check() {
    checking = true;
    try {
      const out = await app.delegate(["media", "check", "--json"]);
      if (out === undefined) return;
      const r = JSON.parse(out) as { ok: boolean }[];
      const ok = r.filter((x) => x.ok).length;
      app.show(ok === r.length ? "success" : "error", `${ok} of ${r.length} models available.`);
    } catch {
      /* the banner already says what failed */
    } finally {
      checking = false;
    }
  }

  async function generate(k: MediaKind) {
    const text = prompts[k].trim();
    if (!text || making) return;
    making = k;
    errors[k] = undefined;
    results[k] = undefined;
    previews[k] = undefined;
    try {
      const r = await app.generate(k, text, TRY_FOLDER);
      results[k] = r;
      if (k === "image" && r.paths[0]) previews[k] = await app.imagePreview(r.paths[0]);
    } catch (e) {
      errors[k] = (e as Error).message;
    } finally {
      making = undefined;
    }
  }

  onMount(() => { if (!media?.offered.length) void lookAgain(); });
</script>

<div class="row" style="gap:8px;align-items:center">
  <span class="t-body c-muted" style="flex:1">Claude can make images and video through these models too. Each list is tried in order; a model that fails moves last.</span>
  <button class="btn-quiet" disabled={looking} onclick={lookAgain} title="Ask each provider which image and video models it offers">{looking ? "Looking…" : "Look for models"}</button>
  <button class="btn-quiet" disabled={checking || (!list("image").length && !list("video").length)} onclick={check}
    title="Check that each model is still offered, without making anything">{checking ? "Checking…" : "Check"}</button>
</div>

{#if !media?.offered.length && !list("image").length && !list("video").length}
  <Notice icon="info" tone="neutral" text="No image or video models yet. Model Studio offers some; a ComfyUI server runs your own workflows (add one under Providers)." />
{/if}

{#each kinds as k (k)}
  {@const refs = list(k)}
  {@const now = current(k)}
  {@const r = results[k]}
  <div class="panel col" style="gap:12px">
    <div class="row" style="align-items:baseline;gap:8px;min-width:0">
      <span class="t-section">{title(k)}</span>
      <span class="cmd c-faint truncate" style="flex:1">spillover delegate {k} "…"</span>
      {#if now}
        <span class="t-meta c-muted row" style="gap:5px;align-items:center">Now: <span class="hdot {tone(now)}"></span><span class="c-text">{now}</span></span>
      {:else}
        <span class="t-meta c-faint">Now: none</span>
      {/if}
    </div>
    <span class="t-meta c-faint">{editLine(k, refs)}</span>
    <div class="row" style="gap:6px;flex-wrap:wrap;align-items:center">
      {#each refs as ref, i (ref)}
        <span class="mchip" title={tip(ref)}>
          <span class="hdot {tone(ref)}"></span>
          <span class="mname">{ref}</span>
          {#if inputNote(k, ref)}<span class="t-meta c-faint">{inputNote(k, ref)}</span>{/if}
          <button class="mbtn" aria-label="Move {ref} earlier" disabled={i === 0 || busy} onclick={() => set(k, move(refs, i, -1), "Order changed.")}>‹</button>
          <button class="mbtn" aria-label="Move {ref} later" disabled={i === refs.length - 1 || busy} onclick={() => set(k, move(refs, i, 1), "Order changed.")}>›</button>
          <button class="mbtn" aria-label="Remove {ref}" disabled={busy} onclick={() => set(k, refs.filter((x) => x !== ref), `${ref} removed.`)}>×</button>
        </span>
      {:else}
        <span class="t-meta c-faint">None</span>
      {/each}
      <Dropdown title="Add model" look="chip" help="Add a {k} model"
        items={() => {
          const free = (media?.offered ?? []).filter((o) => o.kind === k && !refs.includes(o.ref)).map((o) => o.ref);
          if (!free.length) return [note(media?.offered.length ? "Every model offered is in the list." : "Nothing found yet. Look for models, or import a workflow.")];
          return free.map((ref) => action(inputNote(k, ref) ? `${ref} (${inputNote(k, ref)})` : ref, () => set(k, [...refs, ref], `${title(k)} now can use ${ref}.`)));
        }} />
    </div>
    <div class="col try">
      <div class="row" style="gap:8px;align-items:center">
        <span class="t-strong">Try it</span>
        <input class="field" style="flex:1" disabled={making === k}
          placeholder={k === "image" ? "A red paper boat on a calm lake" : "Waves rolling onto a beach at dusk"}
          bind:value={prompts[k]} onkeydown={(e) => { if (e.key === "Enter") void generate(k); }} />
        <button class="btn-quiet" disabled={!refs.length || !!making || !prompts[k].trim()} onclick={() => generate(k)}>{making === k ? "Making…" : "Generate"}</button>
      </div>
      {#if making === k}
        <span class="t-meta c-muted">{k === "image" ? "Making the image. This takes up to a minute or two." : "Making the video. This can take several minutes."}</span>
      {:else if errors[k]}
        <Notice icon="failure" tone="negative" text={errors[k] ?? ""} />
      {:else if r && r.paths[0]}
        <div class="row" style="gap:14px;align-items:flex-start">
          {#if previews[k]}<img class="thumb" src={previews[k]} alt="Made from the prompt" />{/if}
          <div class="col" style="gap:4px;min-width:0">
            <span class="t-strong">Made with {r.model} in {Math.round(r.seconds)}s</span>
            <span class="t-meta c-muted selectable truncate" title={r.paths[0]}>{r.paths[0]}</span>
            {#if r.skipped.length}<span class="t-meta c-faint">Skipped {r.skipped.map((s) => s.model).join(", ")}, which failed.</span>{/if}
            <div class="row" style="gap:6px;margin-top:4px">
              <button class="btn-quiet" onclick={() => app.openFile(r.paths[0])}>Open</button>
              <button class="btn-quiet" onclick={() => app.reveal(r.paths[0])}>Show in folder</button>
            </div>
          </div>
        </div>
      {:else}
        <span class="t-meta c-faint">Saved in {TRY_FOLDER}. Runs count in Usage like Claude's own.</span>
      {/if}
    </div>
  </div>
{/each}

<style>
  .cmd { font: 11px var(--font-mono); }
  .try { gap: 10px; padding-top: 12px; border-top: 1px solid var(--rule); }
  .thumb { max-width: 220px; max-height: 220px; border-radius: 8px; border: 1px solid var(--border); }
  .mchip {
    display: inline-flex; align-items: center; gap: 5px; height: 24px; padding: 0 4px 0 8px; max-width: 100%;
    font-size: var(--t-body); color: var(--text); background: var(--sheet);
    border: 1px solid var(--border); border-radius: 7px;
  }
  .mname { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .hdot { width: 6px; height: 6px; border-radius: 50%; flex: none; background: var(--faint); }
  .hdot.ok { background: var(--positive); }
  .hdot.bad { background: var(--negative); }
  .mbtn { background: none; border: 0; padding: 0 3px; color: var(--muted); font-size: 13px; line-height: 1; cursor: default; }
  .mbtn:disabled { opacity: 0.3; }
</style>
