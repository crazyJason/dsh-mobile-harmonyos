/**
 * Shared preferences keys for the passive task form and its cached snapshot.
 */
import { preferences } from '@kit.ArkData';
import { Log } from '../common/Log';

export const SETTINGS_PREF_NAME: string = 'dsh_mobile_settings';
export const FORM_IDS_KEY: string = 'task_form_ids';
export const SNAPSHOT_KEY: string = 'task_progress_snapshot';

/** Explicit shape for the widget binding data (ArkTS rejects untyped object literals). */
export class TaskFormData {
  title: string = 'DSH 任务';
  counts: string = '暂无运行中的任务';
  detail: string = '打开 DSH Mobile 查看';

  constructor(title: string, counts: string, detail: string) {
    this.title = title;
    this.counts = counts;
    this.detail = detail;
  }
}

export class TaskFormStore {
  static async addFormId(context: preferences.Preferences, formId: string): Promise<void> {
    const ids: string[] = TaskFormStore.readFormIds(context);
    if (ids.indexOf(formId) < 0) {
      ids.push(formId);
      context.putSync(FORM_IDS_KEY, JSON.stringify(ids.slice(-16)));
      context.flush();
    }
  }

  static async removeFormId(context: preferences.Preferences, formId: string): Promise<void> {
    const ids: string[] = TaskFormStore.readFormIds(context).filter((id: string) => id !== formId);
    context.putSync(FORM_IDS_KEY, JSON.stringify(ids));
    context.flush();
  }

  static readFormIds(context: preferences.Preferences): string[] {
    const raw: string = context.getSync(FORM_IDS_KEY, '[]') as string;
    try {
      const parsed: Object = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        return (parsed as Object[]).filter((item: Object) => typeof item === 'string') as string[];
      }
    } catch (error) {
      Log.warn('form id list is unreadable; starting empty');
    }
    return [];
  }

  static readSnapshot(context: preferences.Preferences): string {
    return context.getSync(SNAPSHOT_KEY, '') as string;
  }
}
