/**
 * Real filename resolution for gateway downloads (Android 0.8.4 parity).
 *
 * DSH serves files through `/api/file?path=...`, so the URL basename is the endpoint name and
 * a naive save dialog offers `file.bin`. Resolve in order: Content-Disposition suggestion,
 * the decoded `path` query on that route only, then the URL basename; a generic fallback is
 * never allowed to erase an existing extension.
 */
const MAX_NAME_CHARS: number = 120;
const GENERIC_NAMES: string[] = ['download', 'file', 'file.bin', 'api', 'file?path'];

/** Strips path components, control characters and leading dots from one filename candidate. */
export function sanitizeFileName(raw: string | undefined): string | undefined {
  if (raw === undefined || raw.length === 0) {
    return undefined;
  }
  let text: string = raw.trim();
  const slash: number = Math.max(text.lastIndexOf('/'), text.lastIndexOf('\\'));
  if (slash >= 0) {
    text = text.substring(slash + 1);
  }
  let clean: string = '';
  for (let i = 0; i < text.length && clean.length < MAX_NAME_CHARS; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 0x20 || code === 0x7f || code === 0x2f || code === 0x5c || code === 0x3a ||
        code === 0x2a || code === 0x3f || code === 0x22 || code === 0x3c || code === 0x3e || code === 0x7c) {
      continue;
    }
    clean += text.charAt(i);
  }
  clean = clean.replace(/^\.+/, '').replace(/\s+$/, '').trim();
  if (clean.length === 0 || clean === '.' || clean === '..') {
    return undefined;
  }
  return clean;
}

function decodeComponent(raw: string): string | undefined {
  try {
    return decodeURIComponent(raw);
  } catch (error) {
    return undefined;
  }
}

/** Extracts the `path` query value only on the documented `/api/file` route. */
export function filePathQueryName(rawUrl: string): string | undefined {
  const withoutFragment: string = rawUrl.split('#')[0];
  const question: number = withoutFragment.indexOf('?');
  if (question < 0) {
    return undefined;
  }
  const pathname: string = withoutFragment.substring(0, question);
  if (pathname !== '/api/file' && !pathname.endsWith('/api/file')) {
    return undefined;
  }
  for (const pair of withoutFragment.substring(question + 1).split('&')) {
    const eq: number = pair.indexOf('=');
    if (eq < 0 || decodeComponent(pair.substring(0, eq)) !== 'path') {
      continue;
    }
    const value: string | undefined = decodeComponent(pair.substring(eq + 1).replace(/\+/g, ' '));
    if (value !== undefined) {
      const name: string | undefined = sanitizeFileName(value);
      if (name !== undefined && name.toLowerCase() !== 'file.bin') {
        return name;
      }
    }
  }
  return undefined;
}

/** Final filename for a download, never empty and never a bare endpoint name. */
export function resolveDownloadName(suggested: string | undefined, rawUrl: string): string {
  const fromHeader: string | undefined = sanitizeFileName(suggested);
  if (fromHeader !== undefined && GENERIC_NAMES.indexOf(fromHeader.toLowerCase()) < 0 &&
      fromHeader.toLowerCase() !== 'file.bin') {
    return fromHeader;
  }
  const fromPath: string | undefined = filePathQueryName(rawUrl);
  if (fromPath !== undefined) {
    return fromPath;
  }
  const withoutQuery: string = rawUrl.split('#')[0].split('?')[0];
  const fromUrl: string | undefined = sanitizeFileName(withoutQuery.substring(withoutQuery.lastIndexOf('/') + 1));
  if (fromUrl !== undefined && GENERIC_NAMES.indexOf(fromUrl.toLowerCase()) < 0) {
    return fromUrl;
  }
  return 'download';
}
