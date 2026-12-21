import type { WatcherDiagnosticCode } from "@/domains/watcher-diagnostic";
import type { WatcherProjectKey } from "@/domains/watcher-session";
import type { TaskPayload } from "@/types/task";

/** watcher event の payload（event 名ではなく判別子で分岐する内部表現）。 */
export type WatcherPayload =
  | { readonly kind: "task-created"; readonly task: TaskPayload }
  | { readonly kind: "task-updated"; readonly task: TaskPayload }
  | { readonly kind: "task-deleted"; readonly filePath: string }
  | { readonly kind: "resync-required"; readonly reason: "rescan" }
  | {
      readonly kind: "diagnostic";
      readonly code: WatcherDiagnosticCode;
      readonly message: string;
      readonly paths: readonly string[];
    };

/** BE から届く envelope。IPC 外部契約なので外枠だけ runtime 検証を通す。 */
export type WatcherEnvelope = {
  readonly projectKey: WatcherProjectKey;
  readonly generation: number;
  readonly revision: number;
  /** cache を変更した envelope か。false なら revision の単調性を要求しない。 */
  readonly cacheMutating: boolean;
  readonly eventSeq: number;
  /** ログ相関用。判定には使わない。 */
  readonly changeId: string;
  readonly payload: WatcherPayload;
};
