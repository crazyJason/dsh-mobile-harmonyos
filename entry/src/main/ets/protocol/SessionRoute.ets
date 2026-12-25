/**
 * Same-origin task notification route (Android 0.8.9 / TaskSessionNavigation parity).
 * A task belongs to one paired computer; its opaque Session ID is base64url-encoded into a
 * relative `/?dsh-session=...` path, never placed in a raw URL fragment or arbitrary origin.
 */
import { util } from '@kit.ArkTS';

export const NOTIFICATION_NAVIGATE_CHARS: number = 288;
const ROUTE_PATTERN: RegExp = new RegExp('^/[?]dsh-session=[A-Za-z0-9_-]{1,256}$');

export function sessionNotificationRoute(sessionId: string): string | undefined {
  if (sessionId.length === 0 || sessionId.length > 192) {
    return undefined;
  }
  const encoded: string = new util.Base64Helper().encodeToStringSync(
    new util.TextEncoder('utf-8').encodeInto(sessionId)).replace(/=/g, '').replace(/\+/g, '-').replace(/\//g, '_');
  const route: string = `/?dsh-session=${encoded}`;
  return ROUTE_PATTERN.test(route) && route.length <= NOTIFICATION_NAVIGATE_CHARS ? route : undefined;
}

/** Rejects any navigate target that is not the built-in opaque Session route. */
export function sanitizeNotificationNavigate(raw: string | undefined): string | undefined {
  if (raw === undefined) {
    return undefined;
  }
  const trimmed: string = raw.trim();
  return trimmed.length <= NOTIFICATION_NAVIGATE_CHARS && ROUTE_PATTERN.test(trimmed) ? trimmed : undefined;
}
