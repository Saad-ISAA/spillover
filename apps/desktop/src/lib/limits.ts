/** How long a question that is asked over and over may take, in seconds, before it is stopped so
 *  that the next round can ask again. Far longer than a healthy one takes on a busy computer. Every
 *  one of them only reads, or saves what it read in one step, so stopping it leaves nothing half
 *  done. Commands that change something, or that someone waits for, have no limit. */
export const ANSWER_WITHIN = {
  /** `state`, `chats check`, `usage --follow`, and one account's `usage --refresh`. */
  round: 5 * 60,
  /** `profile logins`: asks Claude for one account after the other. */
  logins: 10 * 60,
  /** `usage --days`: the first one ever reads every chat of two weeks. */
  usage: 45 * 60,
} as const;

/** How long the other due chats wait for one that is being resumed. It is not stopped: a resume cut
 *  off half-way could leave the chat ended. */
export const RESUME_TURN_MS = 5 * 60_000;

/** How long an open panel hears nothing from the main window before it asks for itself: the main
 *  window tells it what it knows every 30 seconds, also while an answer is slow. */
export const PANEL_ASKS_AFTER_MS = 75_000;
