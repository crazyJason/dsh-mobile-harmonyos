/**
 * Local crash diagnostics (Android 0.8.6 anonymous crash reporting parity, without third-party
 * SDKs or network upload). Uncaught exceptions are scrubbed of URLs, local paths and credential
 * fragments, logged through `common/Log.ets` and stored as a bounded last-crash summary so a
 * user can report it without exposing pairing secrets.
 */
import { common, errorManager } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { Log } from './Log';
import { SETTINGS_PREF_NAME } from '../model/TaskFormStore';

export const LAST_CRASH_KEY: string = 'last_crash';
const MAX_STACK_CHARS: number = 2048;

/** Removes URLs, local paths and tokens from an error message before it is stored or logged. */
export function sanitizeCrashText(raw: string): string {
  let text: string = raw.slice(0, MAX_STACK_CHARS * 2);
  text = text.replace(/[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\s"'<>]+/g, '<url>');
  text = text.replace(/([A-Za-z]:\\|\/)[^\s"'<>]+[\\/]([A-Za-z0-9_.-]+)/g, '$2');
  text = text.replace(/(deviceToken|sessionToken|csrfToken|token|key|code)=[A-Za-z0-9_-]{10,}/gi,
    '$1=<redacted>');
  return text.slice(0, MAX_STACK_CHARS);
}

export function installCrashGuard(context: common.Context): void {
  const observer: errorManager.ErrorObserver = {
    onUnhandledException(errMsg: string): void {
      const clean: string = sanitizeCrashText(errMsg);
      Log.error(`uncaught exception: ${clean}`);
      try {
        const prefs: preferences.Preferences = preferences.getPreferencesSync(context,
          { name: SETTINGS_PREF_NAME });
        prefs.putSync(LAST_CRASH_KEY, clean);
        prefs.flush();
      } catch (error) {
        Log.warn('could not persist the last crash summary');
      }
    }
  };
  try {
    errorManager.on('error', observer);
  } catch (error) {
    Log.warn('crash guard could not be installed');
  }
}
