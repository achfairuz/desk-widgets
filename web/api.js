// Token handling, JSON API calls and the Server-Sent Events stream of `deskctl serve`.

const TOKEN_KEY = "deskwidgets.token";
let memToken = "";

/** Move ?token=… from the URL into sessionStorage so it does not stay in the address bar or history. */
export function captureToken() {
  const url = new URL(location.href);
  const tok = url.searchParams.get("token");
  if (tok) {
    setToken(tok);
    url.searchParams.delete("token");
    history.replaceState(history.state, "", url.pathname + url.search + url.hash);
  }
}

export function getToken() {
  try {
    return sessionStorage.getItem(TOKEN_KEY) || memToken;
  } catch {
    return memToken;
  }
}

export function setToken(tok) {
  memToken = String(tok || "").trim();
  try {
    if (memToken) sessionStorage.setItem(TOKEN_KEY, memToken);
    else sessionStorage.removeItem(TOKEN_KEY);
  } catch {
    /* storage unavailable: keep it in memory */
  }
}

export class ApiError extends Error {
  constructor(message, status, data) {
    super(message);
    this.status = status;
    this.data = data || null;
  }
}

let onAuthError = () => {};
export function setAuthHandler(fn) {
  onAuthError = fn;
}

/** Call /api<path>. Resolves with the JSON body; rejects with ApiError (401 also calls the auth handler). */
export async function api(method, path, body, opts = {}) {
  const headers = { "X-DeskWidgets-Token": getToken() };
  let payload;
  if (opts.raw) {
    payload = body;
    headers["Content-Type"] = opts.contentType || "application/octet-stream";
  } else if (body !== undefined) {
    payload = JSON.stringify(body);
    headers["Content-Type"] = "application/json";
  }
  let res;
  try {
    res = await fetch("/api" + path, { method, headers, body: payload, cache: "no-store" });
  } catch (e) {
    throw new ApiError(e && e.message ? e.message : "network error", 0);
  }
  let data = null;
  try {
    data = await res.json();
  } catch {
    data = null;
  }
  if (res.status === 401) {
    onAuthError();
    throw new ApiError((data && data.error) || "unauthorized", 401, data);
  }
  if (!res.ok || (data && data.ok === false)) {
    throw new ApiError((data && data.error) || `HTTP ${res.status}`, res.status, data);
  }
  return data || {};
}

export function imageUrl(name) {
  return `/api/images/${encodeURIComponent(name)}?token=${encodeURIComponent(getToken())}`;
}

/**
 * Keep an EventSource open. EventSource retries by itself on dropped connections; when it gives up
 * (CLOSED, e.g. after a server restart) we open a new one after a short pause.
 */
export function connectEvents({ onStatus, onChange, onNotify, onOpen }) {
  let es = null;
  let retry = null;
  let stopped = false;

  const open = () => {
    if (stopped) return;
    clearTimeout(retry);
    onStatus("connecting");
    es = new EventSource(`/api/events?token=${encodeURIComponent(getToken())}`);
    es.addEventListener("hello", () => {
      onStatus("live");
      onOpen();
    });
    es.addEventListener("change", (ev) => {
      let topics = [];
      try {
        topics = JSON.parse(ev.data).topics || [];
      } catch {
        /* ignore */
      }
      onChange(topics);
    });
    es.addEventListener("notify", (ev) => {
      try {
        onNotify(JSON.parse(ev.data));
      } catch {
        /* ignore */
      }
    });
    es.onerror = () => {
      onStatus("offline");
      if (es.readyState === EventSource.CLOSED) {
        es.close();
        retry = setTimeout(open, 3000);
      }
    };
  };
  open();
  return {
    close() {
      stopped = true;
      clearTimeout(retry);
      if (es) es.close();
    },
    reopen() {
      if (es) es.close();
      stopped = false;
      open();
    },
  };
}
