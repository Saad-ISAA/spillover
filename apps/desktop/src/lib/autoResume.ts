/** Where Spillover can type the resume message into a limit-stopped chat by itself: a Herdr
 *  terminal, or an Orca chat (the `chats resume` command handles both). Either one is enough. */
export interface ResumeHosts {
  resumeChats: boolean;
  herdrOn: boolean;
  orcaOn: boolean;
}

/** Due chats are sent to `chats resume` without a click when resuming is on and Herdr or Orca
 *  is on. */
export function resumesDueChats(h: ResumeHosts): boolean {
  return h.resumeChats && (h.herdrOn || h.orcaOn);
}

/** Chats stopped by a limit are resumed without a click: on macOS by typing into their editor
 *  panel, on Linux in their Herdr terminal or through Orca. */
export function resumesAutomatically(h: ResumeHosts & { linux: boolean }): boolean {
  return h.resumeChats && (!h.linux || h.herdrOn || h.orcaOn);
}
