<script lang="ts" module>
  import type { Folder } from "../lib/types";
  import { fmt } from "../lib/fmt";
  import { app } from "../lib/app.svelte";

  /** The chip's words: the account, "Auto · …", or where an inherited account comes from. */
  export function chipText(f: Folder | undefined): string {
    const r = f?.resolution;
    if (!r || r.kind === "unrouted") return app.defaultName;
    if (r.kind === "refused") return "Blocked";
    const p = app.account(r.profileId);
    const name = r.auto ? `Auto · ${p?.name ?? r.profileId}` : (p?.name ?? r.profileId ?? "");
    if (f?.exact) return name;
    return r.fromUnassignedChoice ? `${name} · unassigned` : `${name} · from ${fmt.folderName(r.via ?? "")}`;
  }

  export function helpText(f: Folder | undefined): string {
    const r = f?.resolution;
    if (!r || r.kind === "unrouted") return "No assignment: Claude uses your normal login here.";
    if (r.kind === "refused") return `Claude refuses to start here: ${r.message ?? ""}`;
    const name = app.account(r.profileId)?.name ?? r.profileId;
    let text = r.auto
      ? `Auto: stays on ${name} until it is full, then moves on to the account with the most room.`
      : `Claude uses ${name} here.`;
    if (!f?.exact && r.via) text += ` Inherited from ${fmt.shortFolder(r.via)}.`;
    return text;
  }
</script>

<script lang="ts">
  // The account a folder uses, as a compact chip that opens the account picker.
  import Dropdown, { action, divider, type DropdownItem } from "./Dropdown.svelte";

  let { folder }: { folder: string } = $props();
  const f = $derived(app.folder(folder));
</script>

<Dropdown title={chipText(f)} look="chip" help={helpText(f)} items={() => {
  const exact = f?.exact;
  const items: DropdownItem[] = app.accounts.filter((a) => !a.isDefault).map((a) =>
    action(a.name, () => app.switchWindow(folder, a.id), exact === a.id));
  items.push(divider);
  items.push(action("Auto (most room)", () => app.switchWindow(folder, "auto"), exact === "auto"));
  items.push(action(`${app.defaultName} (your normal login)`, () => app.switchWindow(folder, "default"), exact === "default"));
  if (exact) {
    items.push(divider);
    items.push(action("Remove assignment", () => app.unassign(folder)));
  }
  return items;
}} />
