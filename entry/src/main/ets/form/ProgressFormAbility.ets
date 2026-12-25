/**
 * Form provider for the passive DSH task card. Persists each placed form id so the main
 * ability can push bounded snapshot updates without the widget opening any connection.
 */
import FormExtensionAbility from '@ohos.app.form.FormExtensionAbility';
import formBindingData from '@ohos.app.form.formBindingData';
import formInfo from '@ohos.app.form.formInfo';
import { preferences } from '@kit.ArkData';
import { Want } from '@kit.AbilityKit';
import { Log } from '../common/Log';
import { SETTINGS_PREF_NAME, TaskFormData, TaskFormStore } from '../model/TaskFormStore';

export default class ProgressFormAbility extends FormExtensionAbility {
  private prefs(): preferences.Preferences | undefined {
    try {
      return preferences.getPreferencesSync(this.context, { name: SETTINGS_PREF_NAME });
    } catch (error) {
      Log.warn('form preferences unavailable');
      return undefined;
    }
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    const raw: string = want.parameters === undefined ? '' :
      String(want.parameters[formInfo.FormParam.IDENTITY_KEY] ?? '');
    const prefs: preferences.Preferences | undefined = this.prefs();
    if (prefs !== undefined && raw.length > 0) {
      TaskFormStore.addFormId(prefs, raw).catch(() => {
        Log.warn('could not persist form id');
      });
    }
    return formBindingData.createFormBindingData(this.dataFor(prefs));
  }

  onRemoveForm(formId: string): void {
    const prefs: preferences.Preferences | undefined = this.prefs();
    if (prefs !== undefined) {
      TaskFormStore.removeFormId(prefs, formId).catch(() => {
        Log.warn('could not remove form id');
      });
    }
  }

  private dataFor(prefs: preferences.Preferences | undefined): TaskFormData {
    const raw: string = prefs === undefined ? '' : TaskFormStore.readSnapshot(prefs);
    if (raw.length === 0) {
      return new TaskFormData('DSH 任务', '暂无运行中的任务', '打开 DSH Mobile 查看');
    }
    try {
      const parsed: Object = JSON.parse(raw);
      if (typeof parsed === 'object' && parsed !== null) {
        const data: Record<string, Object> = parsed as Record<string, Object>;
        return new TaskFormData(String(data['title'] ?? 'DSH 任务'),
          String(data['counts'] ?? ''), String(data['detail'] ?? ''));
      }
    } catch (error) {
      Log.warn('form snapshot is unreadable');
    }
    return new TaskFormData('DSH 任务', '暂无运行中的任务', '打开 DSH Mobile 查看');
  }
}
