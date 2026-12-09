<script lang="ts">
  import type { Tone } from "../lib/types";
  import { toneVar, washVar } from "../lib/fmt";

  let { text, tone = "neutral", title }: { text: string; tone?: Tone; title?: string } = $props();
</script>

<span class="pill" {title} style="color:{toneVar(tone)};background:{washVar(tone)}">{text}</span>

<style>
  .pill {
    font-size: 11px; font-weight: 500; white-space: nowrap; flex: none;
    padding: 2px 7px; border-radius: 999px; line-height: 1.35;
  }
</style>
