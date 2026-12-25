/**
 * Last successfully loaded document URL policy (Android 0.8.9 / LastDocumentUrlPolicy parity).
 *
 * Only the root DSH shell path (`/` or empty) on the paired origin is eligible: login, pairing
 * and extension pages must never be replayed, and any query that could carry a credential is
 * rejected wholesale rather than partially rewritten.
 */
import { GatewayOrigin, isSameOrigin } from './Origin';

const CREDENTIAL_QUERY: RegExp = new RegExp('(?:^|&)(?:token|code|secret|password|passwd|key|pair)=', 'i');

export function isRestorableDocumentUrl(origin: GatewayOrigin, raw: string | undefined): boolean {
  if (raw === undefined || raw.length === 0 || raw.length > 2048) {
    return false;
  }
  if (!isSameOrigin(origin, raw)) {
    return false;
  }
  const withoutFragment: string = raw.split('#')[0];
  if (withoutFragment.indexOf('#') >= 0 || withoutFragment.indexOf('?') >= 0) {
    return false;
  }
  const path: string = withoutFragment.substring(origin.serialized().length);
  return path.length === 0 || path === '/';
}

export function saveableDocumentUrl(origin: GatewayOrigin, raw: string | undefined): string | undefined {
  if (raw === undefined || raw.indexOf('?') >= 0 || CREDENTIAL_QUERY.test(raw)) {
    return undefined;
  }
  return isRestorableDocumentUrl(origin, raw) ? raw : undefined;
}
