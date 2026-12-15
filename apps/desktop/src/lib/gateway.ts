/** How long something has run: "42s", "5m", "3h 10m", "2d 4h" (as `spillover delegate gateway status`). */
export function span(seconds: number): string {
  const s = Math.floor(Math.max(seconds, 0));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400) return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`;
  return `${Math.floor(s / 86400)}d ${Math.floor((s % 86400) / 3600)}h`;
}
