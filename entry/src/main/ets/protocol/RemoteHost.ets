/**
 * Remote tunnel / public host classification (Android 0.8.14 `RemoteHostPolicy` parity).
 * Distinguishes LAN mDNS suffixes from supported remote tunnel providers (Tailscale, cpolar,
 * cloudflared quick tunnels) and globally routable IPv4 addresses.
 */
const CPOLAR_SUFFIXES: string[] = ['.cpolar.cn', '.cpolar.io', '.cpolar.top', '.cpolar.com'];
const CLOUDFLARED_SUFFIXES: string[] = ['.trycloudflare.com'];
const TUNNEL_SUFFIXES: string[] = ['.ts.net'].concat(CPOLAR_SUFFIXES, CLOUDFLARED_SUFFIXES);
const LAN_SUFFIXES: string[] = ['.local', '.lan', '.home', '.internal', '.localhost'];

const NON_ROUTABLE_IPV4: Array<[number, number]> = [
  [0x00000000, 8], [0x0A000000, 8], [0x64400000, 10], [0x7F000000, 8],
  [0xA9FE0000, 16], [0xAC100000, 12], [0xC0000000, 24], [0xC0000200, 24],
  [0xC01FC400, 24], [0xC034C100, 24], [0xC0586300, 24], [0xC0A80000, 16],
  [0xC0AF3000, 24], [0xC6120000, 15], [0xC6336400, 24], [0xCB007100, 24],
  [0xE0000000, 4], [0xF0000000, 4]
];

export function isSupportedTunnelHost(rawHost: string): boolean {
  const host: string = rawHost.toLowerCase();
  for (const suffix of TUNNEL_SUFFIXES) {
    if (host.endsWith(suffix)) { return true; }
  }
  return false;
}

export function isCpolarHost(rawHost: string): boolean {
  const host: string = rawHost.toLowerCase();
  for (const suffix of CPOLAR_SUFFIXES) {
    if (host.endsWith(suffix)) { return true; }
  }
  return false;
}

export function needsTailscaleVpnNotice(rawHost: string): boolean {
  return rawHost.toLowerCase().endsWith('.ts.net');
}

export function isGloballyRoutableIpv4(host: string): boolean {
  const parts: string[] = host.split('.');
  if (parts.length !== 4) { return false; }
  let value: number = 0;
  for (const part of parts) {
    if (!/^(?:0|[1-9][0-9]{0,2})$/.test(part)) { return false; }
    const octet: number = Number.parseInt(part, 10);
    if (!Number.isInteger(octet) || octet < 0 || octet > 255) { return false; }
    value = value * 256 + octet;
  }
  for (const entry of NON_ROUTABLE_IPV4) {
    const mask: number = entry[1] === 0 ? 0 : ((0xFFFFFFFF << (32 - entry[1])) >>> 0);
    if ((value & mask) === (entry[0] & mask)) { return false; }
  }
  return true;
}

/** Whether the host can represent a user-owned public remote endpoint. */
export function isRemoteCandidate(rawHost: string): boolean {
  const host: string = rawHost.toLowerCase().replace(/\.+$/, '');
  if (isSupportedTunnelHost(host)) { return true; }
  if (/^[0-9.]+$/.test(host)) { return isGloballyRoutableIpv4(host); }
  if (host.length === 0 || host.indexOf(':') >= 0 || host === 'localhost') { return false; }
  for (const suffix of LAN_SUFFIXES) {
    if (host.endsWith(suffix)) { return false; }
  }
  const labels: string[] = host.split('.');
  if (labels.length < 2) { return false; }
  for (const label of labels) {
    if (label.length === 0 || label.length > 63 || !/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(label)) {
      return false;
    }
  }
  return true;
}
