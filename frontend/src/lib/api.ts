import { t } from "./i18n";
import {
  cacheScope, cacheRevision, readCachedJSON, writeCachedJSON,
  setCacheAccount, invalidateCachedLists, clearCachedScope, rememberShare,
} from "./local-cache";
import { ElMessage } from "element-plus";
let csrf = "";
export function sitePath(path: string) {
  return import.meta.env.BASE_URL + path.replace(/^\//, "");
}
export function setCSRF(value: string) {
  csrf = value;
}
type ApiOptions = RequestInit & { invalidateLists?: boolean };
export async function api<T = any>(
  path: string,
  { invalidateLists = true, ...options }: ApiOptions = {},
): Promise<T> {
  const method = options.method || "GET";
  const scope = cacheScope(path);
  const cacheable = method === "GET" && scope && options.cache !== "reload" && options.cache !== "no-store" && (
    /^\/(timeline|media|events|children|folders|stats|uploaders)(?:[/?]|$)/.test(path) && !path.includes("/url?") ||
    /^\/public\/shares\/[^/?]+(?:[?]|$|\/(days|folders)\/)/.test(path)
  );
  const revision = cacheRevision();
  if (cacheable) {
    const cached = await readCachedJSON(scope, path);
    if (cached !== undefined) {
      if (cached.share?.expires_at) rememberShare(path, cached.share.expires_at);
      return cached;
    }
  }
  const response = await apiResponse(path, options, scope);
  const value = await response.json();
  if ((path === "/auth/me" || path === "/auth/login") && value.id) setCacheAccount(value.id, value.role);
  if (method !== "GET" && invalidateLists) invalidateCachedLists();
  if (path === "/auth/logout") {
    if (scope) await clearCachedScope(scope);
    setCacheAccount(null);
  }
  if (value.share?.expires_at) rememberShare(path, value.share.expires_at);
  if (cacheable && revision === cacheRevision()) await writeCachedJSON(scope, path, value);
  return value;
}

async function apiResponse(path: string, options: RequestInit, scope = cacheScope(path)) {
  const response = await fetch(sitePath("/api" + path), {
    credentials: "same-origin",
    ...options,
    headers: {
      "Content-Type": "application/json",
      "X-CSRF-Token": csrf,
      ...options.headers,
    },
  });
  if (!response.ok) {
    if (response.status === 401 || response.status === 403 || response.status === 404) {
      if (scope) await clearCachedScope(scope);
      if (response.status === 401 && !path.startsWith("/public/")) setCacheAccount(null);
    }
    const body = await response.json().catch(() => ({}));
    const message =
      typeof body.detail === "string"
        ? body.detail
        : body.detail
            ?.map((d: any) => t(d.msg.replace(/^Value error, /, "")))
            .join("; ") || t("请求失败");
    if (
      response.status === 401 &&
      !path.startsWith("/auth/") &&
      !path.startsWith("/public/")
    )
      location.assign(sitePath("/login"));
    throw Object.assign(new Error(t(message)), { status: response.status });
  }
  return response;
}

export interface SearchItem {
  id: number;
  title?: string;
  timeline_day?: string;
  search_description?: string;
  search_hit_seconds?: number;
}

export interface SearchPage {
  items: SearchItem[];
  search_id: string;
  page: number;
  total: number;
  page_size: number;
  filters?: { start?: string; end?: string; media_type?: string } | null;
}

export async function searchMemories(body: Record<string, unknown>, signal: AbortSignal,
    onResult: (item: SearchItem) => void, onStage?: (stage: string) => void): Promise<SearchPage> {
  const response = await apiResponse("/ai-search", {
    method: "POST", body: JSON.stringify(body), signal, headers: { Accept: "text/event-stream" },
  });
  const interrupted = new Error(t("搜索连接中断，请重试。"));
  if (!response.body || response.headers.get("content-type")?.split(";")[0] !== "text/event-stream") throw interrupted;
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  const received = new Map<number, SearchItem>();
  let buffer = "";
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      const frames = (buffer + decoder.decode(value, { stream: true })).split(/\r?\n\r?\n/);
      buffer = frames.pop() ?? "";
      for (const frame of frames) {
        signal.throwIfAborted();
        const lines = frame.split(/\r?\n/);
        const event = lines.find(line => line.startsWith("event:"))?.slice(6).trim();
        if (!event) continue; // Keep-alive comments have no event.
        const data = JSON.parse(lines.filter(line => line.startsWith("data:")).map(line => line.slice(5).trimStart()).join("\n"));
        if (event === "stage") onStage?.(data.stage);
        if (event === "result") {
          received.set(data.id, data);
          onResult(data);
        }
        if (event === "error") throw Object.assign(new Error(t(data.detail)), { status: data.status });
        if (event === "done") {
          const { item_ids, ...page } = data as Omit<SearchPage, "items"> & { item_ids: number[] };
          const items = item_ids.map(id => received.get(id)).filter(item => item !== undefined);
          if (items.length !== item_ids.length) throw interrupted;
          return { ...page, items };
        }
      }
    }
    throw interrupted;
  } finally {
    await reader.cancel().catch(() => {});
  }
}

export const post = <T = any>(path: string, body: any = {}, options: ApiOptions = {}) =>
  api<T>(path, { ...options, method: "POST", body: JSON.stringify(body) });
export const put = <T = any>(path: string, body: any) =>
  api<T>(path, { method: "PUT", body: JSON.stringify(body) });
export const del = (path: string) => api(path, { method: "DELETE" });
export function notify(error: unknown) {
  ElMessage.error(error instanceof Error ? error.message : t("操作失败"));
}
export function bytes(n: number) {
  return n < 1024 ** 2
    ? (n / 1024).toFixed(1) + " KB"
    : n < 1024 ** 3
      ? (n / 1024 ** 2).toFixed(1) + " MB"
      : (n / 1024 ** 3).toFixed(2) + " GB";
}
export function localDate(value?: string) {
  return value ? value.slice(0, 10).replaceAll("-", ".") : t("拍摄时间未知");
}
