<script lang="ts">
  import type { Tone } from "../lib/types";
  import { toneVar } from "../lib/fmt";

  let { tone }: { tone: Tone } = $props();
</script>

<span aria-hidden="true" style="background:{toneVar(tone)}"></span>

<style>
  span { width: 6px; height: 6px; border-radius: 50%; display: inline-block; flex: none; }
</style>
