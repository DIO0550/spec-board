import type { NonEmptyArray } from "@/types/NonEmptyArray";
import type { Task } from "@/types/task";
import type { ValueOf } from "@/types/utility";
import { arrayShallowEq } from "@/utils/array";
import { Option } from "@/utils/option";

// 親の変更は親側の子一覧にも及ぶため、保存が確定するまで反映しない。
const OptimisticFields = {
  Title: "title",
  Status: "status",
  Priority: "priority",
  Labels: "labels",
  Body: "body",
} as const satisfies Record<string, keyof Task>;

type OptimisticField = ValueOf<typeof OptimisticFields>;
type TaskChanges = Readonly<Partial<Pick<Task, OptimisticField>>>;

/** 1 回のタスク編集で仮反映した項目と、その前後のタスク。 */
export type OptimisticTaskUpdate = {
  readonly snapshot: Task;
  readonly optimistic: Task;
  readonly fields: NonEmptyArray<OptimisticField>;
};

const hasFields = (
  fields: readonly OptimisticField[],
): fields is OptimisticTaskUpdate["fields"] => fields.length > 0;

const withFields = ({
  base,
  source,
  fields,
}: {
  readonly base: Task;
  readonly source: TaskChanges;
  readonly fields: OptimisticTaskUpdate["fields"];
}): Task => ({
  ...base,
  ...Object.fromEntries(fields.map((field) => [field, source[field]] as const)),
});

export const OptimisticTaskUpdate = {
  /**
   * 明示された項目を、元の値と同じ場合も含めて仮反映する。
   * @param snapshot 編集前のタスク
   * @param changes 編集で指定した値
   * @returns 仮反映の記録。対象項目が未指定またはすべて undefined なら None
   */
  create: (
    snapshot: Task,
    changes: TaskChanges,
  ): Option<OptimisticTaskUpdate> => {
    const hasOwn = Object.prototype.hasOwnProperty;
    const isSpecified = (field: OptimisticField): boolean =>
      hasOwn.call(changes, field) && changes[field] !== undefined;
    const fields = Object.values(OptimisticFields).filter(isSpecified);
    if (!hasFields(fields)) {
      return Option.none();
    }

    return Option.some({
      snapshot,
      optimistic: withFields({ base: snapshot, source: changes, fields }),
      fields,
    });
  },

  /**
   * 保存中の外部編集を残し、仮反映した値のままの項目だけを元に戻す。
   * @param update 失敗した編集の仮反映の記録
   * @param current 保存失敗時点の最新タスク
   * @returns 復元後のタスク。戻す項目がなければ None
   */
  rollback: (update: OptimisticTaskUpdate, current: Task): Option<Task> => {
    const { snapshot, optimistic } = update;
    const fields = update.fields.filter((field) =>
      field === OptimisticFields.Labels
        ? arrayShallowEq(current.labels, optimistic.labels)
        : current[field] === optimistic[field],
    );
    if (!hasFields(fields)) {
      return Option.none();
    }

    return Option.some(withFields({ base: current, source: snapshot, fields }));
  },
} as const;
