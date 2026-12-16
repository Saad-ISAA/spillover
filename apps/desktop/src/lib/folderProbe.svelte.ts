import type { Resolution, RunsOn } from "./types";

export interface FolderReader {
  which(folder: string): Promise<Resolution | undefined>;
  runsOn(folder: string): Promise<RunsOn | undefined>;
}

/** "Which account will Claude use here?": the account and model of the typed folder. */
export class FolderProbe {
  resolution = $state<Resolution | undefined>(undefined);
  runsOn = $state<RunsOn | undefined>(undefined);
  private path = "";
  /** Numbers the questions, so a late answer is told apart. */
  private asked = 0;

  constructor(private reader: FolderReader) {}

  /** Call when the typed path or the app's state changes; returns what cancels a waiting read.
   *  A new path is read once typing stops. The same path is read again at once, and what is
   *  shown stays until the new answer is there. */
  follow(path: string): (() => void) | undefined {
    const typed = path !== this.path;
    this.path = path;
    this.asked++;
    if (typed) this.runsOn = undefined;
    if (!path) { this.resolution = undefined; return; }
    if (!typed) { this.read(); return; }
    const t = setTimeout(() => this.read(), 200);
    return () => clearTimeout(t);
  }

  private read() {
    const path = this.path, n = ++this.asked;
    void this.reader.which(path).then((r) => { if (n === this.asked) this.resolution = r; });
    void this.reader.runsOn(path).then((r) => { if (n === this.asked) this.runsOn = r; });
  }
}
