/**
 * Interface language preference (Android 0.8.5 parity).
 *
 * "system" follows the device language; any of the eight shipped locales overrides the app
 * language via ApplicationContext.setLanguage, which covers the UI pages, notifications and
 * system-visible strings alike. The choice is stored in preferences so background services
 * render their notification copy in the same language.
 */
import { common } from '@kit.AbilityKit';
import { i18n } from '@kit.LocalizationKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { Log } from './Log';
import { SUPPORTED_LOCALES, tr as directTr, trFormat as directTrFormat } from './I18n';
import { SETTINGS_PREF_NAME } from '../model/TaskFormStore';

export const LOCALE_KEY: string = 'interface_language';
let loggedLanguages: boolean = false;

export function sanitizeLocale(raw: string | undefined): string {
  return raw !== undefined && SUPPORTED_LOCALES.indexOf(raw) >= 0 ? raw : 'system';
}

export function storedLocale(context: common.Context | undefined): string {
  if (context === undefined) { return 'system'; }
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: SETTINGS_PREF_NAME });
    return sanitizeLocale(prefs.getSync(LOCALE_KEY, 'system') as string);
  } catch (error) {
    return 'system';
  }
}

export function applyLocale(context: common.Context, value: string): void {
  const chosen: string = sanitizeLocale(value);
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: SETTINGS_PREF_NAME });
    prefs.putSync(LOCALE_KEY, chosen);
    prefs.flush();
  } catch (error) {
    Log.warn('could not persist the interface language');
  }
  try {
    // Empty string clears the in-app override and follows the system language again.
    context.getApplicationContext().setLanguage(chosen === 'system' ? '' : chosen);
  } catch (error) {
    const err: BusinessError = error as BusinessError;
    Log.warn(`setLanguage unavailable: ${err.code}`);
  }
}

/** Resolves the effective dictionary locale from the stored choice or system languages. */
export function effectiveLocale(context: common.Context | undefined): string {
  const chosen: string = storedLocale(context);
  if (chosen !== 'system') {
    return chosen;
  }
  let languages: string[] = [];
  try {
    languages = i18n.System.getSystemLanguages();
    if (!loggedLanguages) {
      loggedLanguages = true;
      Log.info(`system languages: ${languages.join(',')}`);
    }
  } catch (error) {
    Log.warn('system languages unavailable');
  }
  for (const raw of languages) {
    const base: string = raw.split('-')[0].toLowerCase();
    if (SUPPORTED_LOCALES.indexOf(base) >= 0 && base !== 'system') {
      return base;
    }
  }
  return 'en';
}

/** Convenience for UI and services that hold the ability context. */
export function trContext(context: common.Context | undefined, key: string): string {
  return directTr(context === undefined ? 'en' : effectiveLocale(context), key);
}

export function trFormatContext(context: common.Context | undefined, key: string,
  first: string, second?: string, third?: string): string {
  return directTrFormat(context === undefined ? 'en' : effectiveLocale(context), key, first, second, third);
}
