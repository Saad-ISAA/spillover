<script lang="ts">
  // Which MCP servers a folder's chats get: a checkbox per server, applied as soon as it is ticked.
  import { app } from "../lib/app.svelte";
  import { ownToo } from "../lib/folderServers";
  import Dropdown, { action, divider, note, type DropdownItem } from "./Dropdown.svelte";

  let { folder }: { folder: string } = $props();

  const servers = $derived(app.state?.mcpLogins?.servers ?? []);
  const entry = $derived(app.state?.mcpLogins?.folders?.find((f) => f.folder === folder));
  const on = $derived(new Set(entry?.on ?? []));
  const count = $derived(servers.filter((s) => on.has(s.name)).length);
  const label = $derived(
    count === servers.length ? "MCP: All" : count === 0 ? "MCP: none" : `MCP: ${count} of ${servers.length}`,
  );

  function toggle(name: string) {
    const next = servers.map((s) => s.name).filter((n) => (n === name ? !on.has(n) : on.has(n)));
    void app.mcp(next.length ? ["folder", folder, "--only", next.join(",")] : ["folder", folder, "--none"]);
  }
</script>

{#if servers.length}
  <Dropdown title={label} look="chip" help="Choose which MCP servers chats in this folder get" items={() => {
    const items: DropdownItem[] = servers.map((s) => action(s.name, () => toggle(s.name), on.has(s.name)));
    if (entry?.custom) items.push(divider, action("Use defaults", () => void app.mcp(["folder", folder, "--reset"])));
    const own = ownToo(entry?.alsoOwn);
    if (own) items.push(divider, note(own));
    return items;
  }} />
{/if}
