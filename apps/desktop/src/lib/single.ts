/** Work that asks the same question again and again, never twice at the same time. */
export interface Single {
  /** A run that starts after this call, so it sees a change just made: now, or once the running
   *  one ends. Everyone who asks meanwhile shares it. */
  fresh(): Promise<void>;
  /** For timers: the run already going (or waiting) will do. */
  join(): Promise<void>;
}

export function single(work: () => Promise<void>): Single {
  let running: Promise<void> | undefined;
  let next: Promise<void> | undefined;
  const run = () => (running = work().finally(() => { running = undefined; }));
  const fresh = (): Promise<void> => {
    if (!running) return run();
    next ??= running.catch(() => {}).then(() => { next = undefined; return fresh(); });
    return next;
  };
  return { fresh, join: () => next ?? running ?? run() };
}
