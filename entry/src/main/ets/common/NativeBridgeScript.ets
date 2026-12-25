/**
 * Page-side adapter installed into ArkWeb at page end.
 * Receives the WebMessagePort posted by `WebviewController.postMessage`, wraps it in the
 * upstream `window.dshMobileNative` / `window.__DSH_MOBILE_NATIVE__` contract, and queues
 * messages posted before the port arrives.
 */
export const NATIVE_BRIDGE_SHIM: string = `
(() => {
  if (window.__DSH_MOBILE_NATIVE__) return;
  let h5Port = null;
  const queue = [];
  const bridge = {
    postMessage: raw => {
      if (h5Port) h5Port.postMessage(raw);
      else if (queue.length < 64) queue.push(raw);
    },
    onmessage: null
  };
  window.dshMobileNative = bridge;
  window.addEventListener("message", event => {
    if (!event.ports || !event.ports.length) return;
    h5Port = event.ports[0];
    h5Port.onmessage = ev => {
      if (typeof bridge.onmessage === "function") bridge.onmessage(ev);
    };
    while (queue.length) h5Port.postMessage(queue.shift());
  });
  const pending = new Map();
  const materialize = value => {
    if (!value || typeof value !== "object" || typeof value.base64 !== "string") return value;
    try {
      const raw = atob(value.base64);
      const bytes = Uint8Array.from(raw, ch => ch.charCodeAt(0));
      return new File([bytes], value.name, { type: value.type || "application/octet-stream" });
    } catch (_) { return value; }
  };
  bridge.onmessage = event => {
    try {
      const response = JSON.parse(typeof event === "string" ? event : event.data);
      const item = pending.get(response.requestId);
      if (!item) return;
      pending.delete(response.requestId);
      clearTimeout(item.timer);
      if (response.ok) item.resolve(materialize(response.value));
      else { const err = new Error(response.message || response.code); err.code = response.code; item.reject(err); }
    } catch (_) {}
  };
  window.__DSH_MOBILE_NATIVE_STATE__ = { pending };
  window.__DSH_MOBILE_NATIVE__ = {
    capabilities: () => Promise.resolve(["files.pick", "camera.capture", "share", "files.share", "files.save", "clipboard.read", "clipboard.write", "auth.renew", "notification.notify", "notification.settings", "notification.background.get", "notification.background.set", "mobile.switch-computer", "mobile.display-scale.get", "mobile.display-scale.set"]),
    invoke: (action, input = {}) => new Promise((resolve, reject) => {
      const requestId = String(Date.now()) + "-" + String(Math.random()).slice(2);
      const timer = setTimeout(() => {
        if (!pending.has(requestId)) return;
        pending.delete(requestId);
        const err = new Error("native capability timed out"); err.code = "timeout"; reject(err);
      }, 120000);
      pending.set(requestId, { resolve, reject, timer });
      try { bridge.postMessage(JSON.stringify({ version: 1, requestId, action, input })); }
      catch (_) { pending.delete(requestId); clearTimeout(timer); reject(new Error("native capability unavailable")); }
    })
  };
  window.dispatchEvent(new Event("dsh-mobile-native-ready"));
})();
`;
