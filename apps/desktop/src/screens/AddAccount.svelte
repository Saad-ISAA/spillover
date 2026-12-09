<script lang="ts">
  import { app } from "../lib/app.svelte";
  import Modal from "../components/Modal.svelte";
  import Segmented from "../components/Segmented.svelte";
  import Checkbox from "../components/Checkbox.svelte";

  let { onclose }: { onclose: () => void } = $props();

  // The items an account can link from the normal setup, as the program lists them.
  let labels = $state<{ item: string; label: string }[]>([]);
  $effect(() => {
    void app.sharing("default").then((rows) => {
      labels = rows.map((r) => ({ item: r.item, label: r.label }));
      shared = new Set(rows.filter((r) => r.suggested).map((r) => r.item));
    });
  });

  let name = $state("");
  let mode = $state(0);
  let existingDir = $state("");
  let shared = $state(new Set<string>());
  let logInNow = $state(true);

  const valid = $derived(name.trim().length > 0 && (mode === 0 || existingDir.length > 0));

  async function choose() {
    const dir = await app.chooseFolder();
    if (dir) existingDir = dir;
  }

  function add() {
    if (!valid) return;
    if (mode === 0) void app.createProfile(name.trim(), [...shared], logInNow);
    else void app.adoptProfile(name.trim(), existingDir);
    onclose();
  }
</script>

<Modal width={480} {onclose}>
  <div class="col" style="gap:4px">
    <span class="t-title">Add a Claude account</span>
    <span class="t-body c-muted">Give it a name you will recognise, such as “Work” or “Personal”.</span>
  </div>
  <div class="col" style="gap:6px">
    <span class="t-strong">Name</span>
    <!-- svelte-ignore a11y_autofocus -->
    <input class="field" placeholder="Work" bind:value={name} autofocus onkeydown={(e) => { if (e.key === "Enter") add(); }} />
  </div>
  <Segmented options={[{ value: 0, title: "New login" }, { value: 1, title: "Existing config folder" }]} value={mode} onchange={(v) => (mode = v)} />
  {#if mode === 0}
    <div class="col" style="gap:8px">
      <span class="t-strong">Reuse from your normal setup</span>
      <div class="grid">
        {#each labels as s (s.item)}
          <Checkbox label={s.label} checked={shared.has(s.item)} onchange={(on) => { const n = new Set(shared); if (on) n.add(s.item); else n.delete(s.item); shared = n; }} />
        {/each}
      </div>
      <Checkbox label="Open the login now" checked={logInNow} onchange={(on) => (logInNow = on)} />
    </div>
  {:else}
    <div class="col" style="gap:8px">
      <span class="t-meta c-muted">A folder you already use with CLAUDE_CONFIG_DIR. Its login is kept.</span>
      <div class="row" style="gap:8px">
        <input class="field" style="flex:1" placeholder="/path/to/config" bind:value={existingDir} />
        <button class="btn-quiet" onclick={choose}>Choose…</button>
      </div>
    </div>
  {/if}
  <div class="row" style="gap:8px">
    <span class="spacer"></span>
    <button class="btn-quiet" onclick={onclose}>Cancel</button>
    <button class="btn-primary" disabled={!valid} onclick={add}>Add account</button>
  </div>
</Modal>

<style>
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(140px, 1fr)); gap: 6px 12px; }
</style>
