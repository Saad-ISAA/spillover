<script lang="ts">
  import light from "../assets/mark-light.svg";
  import dark from "../assets/mark-dark.svg";
  import { theme } from "../lib/theme.svelte";

  let { size = 18 }: { size?: number } = $props();
</script>

<img src={theme.dark ? dark : light} width={size} height={size} alt="" aria-hidden="true" />

<style>
  img { flex: none; display: block; }
</style>
