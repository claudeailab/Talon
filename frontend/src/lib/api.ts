export class ApiError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

let onUnauthorized: () => void = () => {};
export function setUnauthorizedHandler(fn: () => void) {
  onUnauthorized = fn;
}

/**
 * The Talon version this page was loaded with. When the NAS answers with another one, an
 * update was installed while the page stayed open (another tab, another computer): the
 * page reloads, so it never goes on showing the old screens. Once per version, so a page
 * that somehow still gets the old files cannot reload in a loop.
 */
let pageVersion: string | null = null;
/* while this page shows a Talon update, the update screen reloads it at the end itself */
let updating = false;
export function setUpdating(on: boolean) {
  updating = on;
}
function noteVersion(v: string | null) {
  if (!v) return;
  if (pageVersion === null) {
    pageVersion = v;
    return;
  }
  if (updating || v === pageVersion || sessionStorage.getItem("talon-reloaded-for") === v) return;
  sessionStorage.setItem("talon-reloaded-for", v);
  location.reload();
}

async function request<T>(method: string, url: string, body?: unknown): Promise<T> {
  let res: Response;
  try {
    res = await fetch(url, {
    method,
    credentials: "same-origin",
    headers: {
      "X-Requested-With": "talon",
      ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
    },
    body: body !== undefined ? JSON.stringify(body) : undefined,
    });
  } catch {
    // network error: the NAS is restarting or unreachable
    throw new ApiError(0, "Cannot reach the NAS");
  }
  noteVersion(res.headers.get("X-Talon-Version"));
  if (res.status === 401 && !url.endsWith("/auth/login")) onUnauthorized();
  const text = await res.text();
  let data: any = null;
  try {
    data = text ? JSON.parse(text) : null;
  } catch {
    data = { detail: text };
  }
  if (!res.ok) {
    let msg = data?.detail ?? res.statusText;
    if (Array.isArray(msg)) msg = msg.map((m: any) => m.msg).join(", ");
    throw new ApiError(res.status, String(msg));
  }
  return data as T;
}

export const api = {
  get: <T>(url: string) => request<T>("GET", "/api" + url),
  post: <T>(url: string, body: unknown = {}) => request<T>("POST", "/api" + url, body),
  put: <T>(url: string, body: unknown = {}) => request<T>("PUT", "/api" + url, body),
  del: <T>(url: string) => request<T>("DELETE", "/api" + url),
};
