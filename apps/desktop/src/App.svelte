<script lang="ts">
  import { onMount } from "svelte";
  import { listen } from "@tauri-apps/api/event";
  import { app } from "./lib/app.svelte";
  import { followTheme } from "./lib/theme.svelte";
  import type { Section } from "./lib/types";
  import MainWindow from "./screens/MainWindow.svelte";
  import Popover from "./screens/Popover.svelte";

  const view = new URLSearchParams(location.search).get("view") === "popover" ? "popover" : "main";
  followTheme();

  onMount(() => {
    app.start(view);
    const unlisten = [
      listen<Section>("spillover://section", (e) => (app.section = e.payload)),
      listen("spillover://refresh", () => app.panelOpened()),
      listen("spillover://shown", () => app.mainOpened()),
    ];
    return () => {
      app.stop();
      for (const u of unlisten) void u.then((f) => f());
    };
  });
</script>

{#if view === "popover"}
  <Popover />
{:else}
  <MainWindow />
{/if}
