/**
 * Modex Zero-Knowledge E2EE Relay Pool Dispatcher (Cloudflare Serverless Worker)
 *
 * Deployed exclusively on `dispatcher.modex.page` (no wildcard `*.modex.page/*` route,
 * no legacy Cloudflare Tunnel provisioning, no public Web portal).
 *
 * Endpoints:
 *   GET  /healthz            -> Readonly dispatcher health & active pool count
 *   GET  /api/relay/pool     -> Region-sorted public readonly host_template catalog (5m edge cache)
 *   POST /api/tunnel/register -> Verifies shortId ownership (RELAY_OWNERS KV) and signs per-node
 *                                `mdxr1.<payload_b64url>.<sig_b64url>` HMAC-SHA256 tokens
 */

const WORKER_VERSION = "1.0.0";
const TOKEN_PREFIX = "mdxr1";
const SERVICE_NAME = "Modex E2EE Relay Dispatcher";
const BASE_DOMAIN_DEFAULT = "modex.page";
const DISPATCHER_HOSTS = new Set(["dispatcher.modex.page"]);
const MAX_REGISTER_BODY_BYTES = 4096;

const IP_RATE_WINDOW_MS = 60_000;
const IP_MAX_REGISTERS_PER_WINDOW = 10;
const IP_RATE_MAX_ENTRIES = 4096;
const OWNER_CACHE_MAX_ENTRIES = 4096;
const HMAC_KEY_CACHE_MAX = 64;

const TEXT_ENCODER = new TextEncoder();
const TEXT_DECODER = new TextDecoder();
const HEX_LUT = Array.from({ length: 256 }, (_, i) => i.toString(16).padStart(2, "0"));

const ipRegisterMap = new Map();
const relayOwnerCache = new Map();
const hmacKeyCache = new Map();
let cachedConfigSnapshot = null;

export function normalizeRateLimitIP(raw) {
  let s = String(raw || "").trim();
  if (!s) return "unknown";
  if (s.startsWith("[") && s.endsWith("]")) s = s.slice(1, -1);
  const pct = s.indexOf("%");
  if (pct >= 0) s = s.slice(0, pct);
  if (!s.includes(":")) {
    return s.slice(0, 64) || "unknown";
  }
  const lower = s.toLowerCase();
  const v4Mapped = lower.match(/^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/);
  if (v4Mapped) return v4Mapped[1];
  let work = lower;
  const lastColon = work.lastIndexOf(":");
  if (lastColon >= 0 && work.slice(lastColon + 1).includes(".")) {
    const octs = work.slice(lastColon + 1).split(".").map((n) => Number(n));
    if (octs.length === 4 && octs.every((n) => Number.isInteger(n) && n >= 0 && n <= 255)) {
      const hi = ((octs[0] << 8) | octs[1]).toString(16);
      const lo = ((octs[2] << 8) | octs[3]).toString(16);
      work = `${work.slice(0, lastColon)}:${hi}:${lo}`;
    } else {
      return lower.slice(0, 64);
    }
  }
  const halves = work.split("::");
  if (halves.length > 2) return lower.slice(0, 64);
  const left = halves[0] ? halves[0].split(":") : [];
  const right = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  let groups;
  if (halves.length === 2) {
    const missing = 8 - left.length - right.length;
    if (missing < 0) return lower.slice(0, 64);
    groups = [...left, ...Array(missing).fill("0"), ...right];
  } else {
    if (left.length !== 8) return lower.slice(0, 64);
    groups = left;
  }
  const nums = [];
  for (const g of groups) {
    if (!/^[0-9a-f]{1,4}$/.test(g)) return lower.slice(0, 64);
    nums.push(parseInt(g, 16));
  }
  if (nums[0] === 0 && nums[1] === 0 && nums[2] === 0 && nums[3] === 0 && nums[4] === 0 && nums[5] === 0xffff) {
    return `${nums[6] >> 8}.${nums[6] & 0xff}.${nums[7] >> 8}.${nums[7] & 0xff}`;
  }
  return `${nums[0].toString(16)}:${nums[1].toString(16)}:${nums[2].toString(16)}:${nums[3].toString(16)}::/64`;
}

export function resetIsolateCachesForTest() {
  ipRegisterMap.clear();
  relayOwnerCache.clear();
  hmacKeyCache.clear();
  cachedConfigSnapshot = null;
}

function checkIPRegisterLimit(clientIP) {
  const now = Date.now();
  const key = normalizeRateLimitIP(clientIP);
  if (!ipRegisterMap.has(key) && ipRegisterMap.size >= IP_RATE_MAX_ENTRIES) {
    for (const [k, v] of ipRegisterMap) {
      if (now - v.windowStartAt >= IP_RATE_WINDOW_MS) {
        ipRegisterMap.delete(k);
      }
      if (ipRegisterMap.size < IP_RATE_MAX_ENTRIES) break;
    }
    if (ipRegisterMap.size >= IP_RATE_MAX_ENTRIES) {
      const oldestKey = ipRegisterMap.keys().next().value;
      if (oldestKey !== undefined) {
        ipRegisterMap.delete(oldestKey);
      }
    }
  }

  let entry = ipRegisterMap.get(key);
  if (!entry || now - entry.windowStartAt >= IP_RATE_WINDOW_MS) {
    entry = { windowStartAt: now, count: 0 };
  }
  entry.count += 1;
  ipRegisterMap.delete(key);
  ipRegisterMap.set(key, entry);
  return entry.count <= IP_MAX_REGISTERS_PER_WINDOW;
}

function rememberRelayOwner(shortId, ownerHash) {
  if (!shortId || !ownerHash) return;
  if (!relayOwnerCache.has(shortId) && relayOwnerCache.size >= OWNER_CACHE_MAX_ENTRIES) {
    const oldest = relayOwnerCache.keys().next().value;
    if (oldest !== undefined) relayOwnerCache.delete(oldest);
  }
  relayOwnerCache.delete(shortId);
  relayOwnerCache.set(shortId, ownerHash);
}

async function sha256Hex(text) {
  const buf = await crypto.subtle.digest("SHA-256", TEXT_ENCODER.encode(text));
  const bytes = new Uint8Array(buf);
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    out += HEX_LUT[bytes[i]];
  }
  return out;
}

export async function generateStableShortId(machineId) {
  // Domain-separated from Multigravity so the same computer never reuses an mgy shortId.
  const digest = await sha256Hex(`modex-sid:${machineId}`);
  return digest.slice(0, 8);
}

export async function computeOwnerHash(machineId) {
  return sha256Hex(`modex-owner:${machineId}`);
}

async function constantTimeStringEqual(a, b) {
  const [da, db] = await Promise.all([
    crypto.subtle.digest("SHA-256", TEXT_ENCODER.encode(String(a || ""))),
    crypto.subtle.digest("SHA-256", TEXT_ENCODER.encode(String(b || ""))),
  ]);
  const ba = new Uint8Array(da);
  const bb = new Uint8Array(db);
  let diff = 0;
  for (let i = 0; i < ba.length; i++) {
    diff |= ba[i] ^ bb[i];
  }
  return diff === 0;
}

async function readRequestTextLimited(request, maxBytes) {
  if (!request.body || typeof request.body.getReader !== "function") {
    const text = await request.text();
    if (TEXT_ENCODER.encode(text).byteLength > maxBytes) {
      return { tooLarge: true, text: "" };
    }
    return { tooLarge: false, text };
  }
  const reader = request.body.getReader();
  const chunks = [];
  let totalBytes = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;
      totalBytes += value.byteLength;
      if (totalBytes > maxBytes) {
        try { await reader.cancel(); } catch {}
        return { tooLarge: true, text: "" };
      }
      chunks.push(value);
    }
  } finally {
    try { reader.releaseLock(); } catch {}
  }
  if (chunks.length === 0) return { tooLarge: false, text: "" };
  if (chunks.length === 1) return { tooLarge: false, text: TEXT_DECODER.decode(chunks[0]) };
  const combined = new Uint8Array(totalBytes);
  let offset = 0;
  for (const c of chunks) {
    combined.set(c, offset);
    offset += c.byteLength;
  }
  return { tooLarge: false, text: TEXT_DECODER.decode(combined) };
}

export function detectClientRegion(request) {
  const continent = String(request?.cf?.continent || "").trim().toUpperCase();
  switch (continent) {
    case "AS":
    case "OC":
      return "ap";
    case "EU":
    case "AF":
      return "eu";
    case "NA":
    case "SA":
      return "us";
    default:
      return "auto";
  }
}

function parsePriority(rawPriority, fallback) {
  const value = typeof rawPriority === "string" && rawPriority.trim() !== ""
    ? Number(rawPriority)
    : rawPriority;
  // The gateway and both mobile clients decode an integer. Android uses Int32.
  return Number.isInteger(value) && value >= -2147483648 && value <= 2147483647
    ? value
    : fallback;
}

function readSigningSecret(env, key) {
  if (!key || !Object.hasOwn(env, key)) return "";
  const value = env[key];
  return typeof value === "string" ? value.trim() : "";
}

export function parseRelayPool(env) {
  const nodes = [];
  const seenIds = new Set();
  const defaultPrefix = String(env?.RELAY_SUBDOMAIN_PREFIX || "r-").trim().toLowerCase();

  const deriveHealthUrl = (endpoint) => {
    try {
      const u = new URL(endpoint);
      const scheme = u.protocol === "wss:" ? "https:" : (u.protocol === "ws:" ? "http:" : u.protocol);
      return `${scheme}//${u.host}/healthz`;
    } catch {
      return "";
    }
  };

  const rawPool = String(env?.RELAY_POOL || "").trim();
  if (!rawPool.startsWith("[")) return nodes;

  let parsed;
  try {
    parsed = JSON.parse(rawPool);
  } catch (e) {
    console.error("Failed to parse RELAY_POOL JSON:", e);
    return nodes;
  }
  if (!Array.isArray(parsed)) return nodes;

  for (const raw of parsed) {
    if (!raw || typeof raw !== "object" || raw.enabled === false) continue;
    const endpoint = String(raw.endpoint || "").trim();
    let baseDomain = String(raw.base_domain || raw.baseDomain || "").trim().toLowerCase().replace(/^\.+|\.+$/g, "");
    let prefix = raw.subdomain_prefix !== undefined
      ? String(raw.subdomain_prefix || "").trim().toLowerCase()
      : (raw.subdomainPrefix !== undefined ? String(raw.subdomainPrefix || "").trim().toLowerCase() : defaultPrefix);

    const hostTemplate = String(raw.host_template || raw.hostTemplate || "").trim().toLowerCase();
    if (!baseDomain && hostTemplate.includes("{sid}.")) {
      const idx = hostTemplate.indexOf("{sid}.");
      prefix = hostTemplate.slice(0, idx);
      baseDomain = hostTemplate.slice(idx + "{sid}.".length).replace(/^\.+|\.+$/g, "");
    }
    if (!endpoint || !baseDomain) continue;

    const region = String(raw.region || "auto").trim().toLowerCase() || "auto";
    const id = String(raw.id || `${region}-${nodes.length + 1}`).trim().toLowerCase();
    if (seenIds.has(id)) continue;
    seenIds.add(id);

    const priority = parsePriority(raw.priority, (nodes.length + 1) * 10);
    const healthUrl = String(raw.health_url || raw.healthUrl || "").trim() || deriveHealthUrl(endpoint);
    // Only omission opts into the shared secret. An invalid or conflicting
    // declaration must never silently change which key signs this node.
    const snake = Object.hasOwn(raw, "secret_env");
    const camel = Object.hasOwn(raw, "secretEnv");
    if (snake && camel && raw.secret_env !== raw.secretEnv) continue;
    const key = snake ? raw.secret_env : raw.secretEnv;
    const secretEnv = typeof key === "string" ? key.trim() : "";
    const signingSecret = readSigningSecret(env, snake || camel ? secretEnv : "RELAY_SIGNING_SECRET");

    nodes.push({
      id,
      region,
      priority,
      endpoint,
      healthUrl,
      baseDomain,
      subdomainPrefix: prefix,
      secretEnv,
      signingSecret,
    });
  }

  nodes.sort((a, b) => a.priority - b.priority || a.id.localeCompare(b.id));
  return nodes;
}

export function orderRelayNodesForRegion(pool, region) {
  if (!Array.isArray(pool) || pool.length === 0) return [];
  const norm = String(region || "auto").toLowerCase();
  return pool.slice().sort((a, b) => {
    const aMatch = (norm !== "auto" && a.region === norm) ? 0 : 1;
    const bMatch = (norm !== "auto" && b.region === norm) ? 0 : 1;
    if (aMatch !== bMatch) return aMatch - bMatch;
    if (a.priority !== b.priority) return a.priority - b.priority;
    return a.id.localeCompare(b.id);
  });
}

function matchesCachedConfig(snap, env) {
  if (!snap || !env) return false;
  if (
    snap.rawBaseDomain !== (env.BASE_DOMAIN || "") ||
    snap.rawRelayPolicy !== (env.RELAY_POLICY || "") ||
    snap.relaySigningSecret !== readSigningSecret(env, "RELAY_SIGNING_SECRET") ||
    snap.rawRelaySubdomainPrefix !== (env.RELAY_SUBDOMAIN_PREFIX || "") ||
    snap.rawRelayPool !== (env.RELAY_POOL || "")
  ) {
    return false;
  }
  for (let i = 0; i < snap.secretEnvChecks.length; i++) {
    const [k, v] = snap.secretEnvChecks[i];
    if (readSigningSecret(env, k) !== v) return false;
  }
  return true;
}

export function readWorkerConfig(env) {
  if (!env || typeof env !== "object") return null;
  if (matchesCachedConfig(cachedConfigSnapshot, env)) {
    return cachedConfigSnapshot.cfg;
  }

  const rawBaseDomain = env.BASE_DOMAIN || "";
  const rawRelayPolicy = env.RELAY_POLICY || "";
  const rawRelaySubdomainPrefix = env.RELAY_SUBDOMAIN_PREFIX || "";
  const rawRelayPool = env.RELAY_POOL || "";

  const baseDomain = String(rawBaseDomain || BASE_DOMAIN_DEFAULT).trim().toLowerCase();
  const normPolicy = String(rawRelayPolicy || "prefer").trim().toLowerCase();
  const relayPolicy = normPolicy === "off" ? "off" : "prefer";
  const relaySigningSecret = readSigningSecret(env, "RELAY_SIGNING_SECRET");
  const parsedPool = parseRelayPool(env);

  const secretEnvChecks = [];
  const seenSecretKeys = new Set();
  for (const n of parsedPool) {
    if (n.secretEnv && !seenSecretKeys.has(n.secretEnv)) {
      seenSecretKeys.add(n.secretEnv);
      secretEnvChecks.push([n.secretEnv, n.signingSecret]);
    }
  }

  const relayPool = relayPolicy === "off" ? [] : parsedPool.filter((n) => Boolean(n.signingSecret));
  const hasDispatchableRelay = relayPool.length > 0;
  const cfg = {
    baseDomain,
    relayPolicy,
    relaySigningSecret,
    relayPool,
    hasDispatchableRelay,
    orderedByRegion: new Map(),
    poolJsonByRegion: new Map(),
  };

  cachedConfigSnapshot = {
    rawBaseDomain,
    rawRelayPolicy,
    relaySigningSecret,
    rawRelaySubdomainPrefix,
    rawRelayPool,
    secretEnvChecks,
    cfg,
  };
  return cfg;
}

function getOrderedRelayNodes(cfg, region) {
  const norm = String(region || "auto").toLowerCase();
  let ordered = cfg.orderedByRegion.get(norm);
  if (!ordered) {
    ordered = orderRelayNodesForRegion(cfg.relayPool, norm);
    cfg.orderedByRegion.set(norm, ordered);
  }
  return ordered;
}

function getCachedHmacKey(secret) {
  let keyPromise = hmacKeyCache.get(secret);
  if (!keyPromise) {
    if (hmacKeyCache.size >= HMAC_KEY_CACHE_MAX) {
      const oldest = hmacKeyCache.keys().next().value;
      if (oldest !== undefined) hmacKeyCache.delete(oldest);
    }
    keyPromise = crypto.subtle
      .importKey(
        "raw",
        TEXT_ENCODER.encode(secret),
        { name: "HMAC", hash: "SHA-256" },
        false,
        ["sign"]
      )
      .catch((err) => {
        hmacKeyCache.delete(secret);
        throw err;
      });
    hmacKeyCache.set(secret, keyPromise);
  }
  return keyPromise;
}

function base64UrlEncode(bytes) {
  const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let binary = "";
  for (let i = 0; i < u8.length; i += 0x8000) {
    binary += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export async function signModexRelayToken(secret, payload) {
  const payloadB64 = base64UrlEncode(TEXT_ENCODER.encode(JSON.stringify(payload)));
  const key = await getCachedHmacKey(secret);
  const sigBuf = await crypto.subtle.sign("HMAC", key, TEXT_ENCODER.encode(payloadB64));
  const sigB64 = base64UrlEncode(new Uint8Array(sigBuf));
  return `${TOKEN_PREFIX}.${payloadB64}.${sigB64}`;
}

async function verifyAndBindRelayOwner(env, shortId, ownerHash) {
  const kv = env && env.RELAY_OWNERS;
  const hasKV = kv && typeof kv.get === "function" && typeof kv.put === "function";

  if (hasKV) {
    const key = `modex-owner:${shortId}`;
    let stored;
    try {
      stored = await kv.get(key);
    } catch (e) {
      console.error("Failed to read RELAY_OWNERS KV:", shortId, e);
      return { ok: false, status: 503, error: "Relay ownership store temporarily unavailable" };
    }
    if (stored && typeof stored === "string" && stored.trim()) {
      const ownerOK = await constantTimeStringEqual(ownerHash, stored.trim());
      if (!ownerOK) {
        return { ok: false, status: 403, error: "Forbidden: relay subdomain ownership verification failed" };
      }
      return { ok: true };
    }
    try {
      await kv.put(key, ownerHash);
    } catch (e) {
      console.error("Failed to write RELAY_OWNERS KV:", shortId, e);
      return { ok: false, status: 503, error: "Relay ownership store temporarily unavailable" };
    }
    return { ok: true };
  }

  // Fail closed on public dispatchers without INVITE_CODE unless explicitly allowed for dev/testing.
  const hasInvite = Boolean(env && String(env.INVITE_CODE || "").trim());
  const allowUnbound = Boolean(env && String(env.ALLOW_UNBOUND_RELAY_OWNERS || "").trim().toLowerCase() === "true");
  if (!hasInvite && !allowUnbound) {
    return { ok: false, status: 503, error: "Relay ownership KV (RELAY_OWNERS) must be bound on public dispatchers" };
  }

  const cached = relayOwnerCache.get(shortId);
  if (cached) {
    const ownerOK = await constantTimeStringEqual(ownerHash, cached);
    if (!ownerOK) {
      return { ok: false, status: 403, error: "Forbidden: relay subdomain ownership verification failed" };
    }
    return { ok: true };
  }
  rememberRelayOwner(shortId, ownerHash);
  return { ok: true };
}

async function buildRelayV1Response(cfg, shortId, ownerHash, region) {
  if (!cfg.hasDispatchableRelay) return null;
  const ordered = getOrderedRelayNodes(cfg, region);
  const iat = Math.floor(Date.now() / 1000);
  const ohPrefix = ownerHash.slice(0, 32);

  const signTasks = [];
  let primaryBaseDomain = "";
  for (const node of ordered) {
    const secret = node.signingSecret;
    if (!secret) continue;
    if (!primaryBaseDomain) primaryBaseDomain = node.baseDomain;
    const subdomain = `${node.subdomainPrefix}${shortId}.${node.baseDomain}`;
    signTasks.push(
      signModexRelayToken(secret, {
        v: 1,
        sid: shortId,
        oh: ohPrefix,
        dom: subdomain,
        reg: node.region || region,
        iat,
      }).then((token) => ({
        id: node.id,
        region: node.region,
        priority: node.priority,
        endpoint: node.endpoint,
        health_url: node.healthUrl,
        subdomain,
        url: `https://${subdomain}`,
        token,
      }))
    );
  }
  if (signTasks.length === 0) return null;

  const relayNodes = await Promise.all(signTasks);
  const primary = relayNodes[0];
  return {
    success: true,
    mode: "relay_v1",
    region,
    relay_endpoint: primary.endpoint,
    zone_domain: primaryBaseDomain || cfg.baseDomain,
    tunnel_id: `modex-${shortId}`,
    tunnel_name: `modex-${shortId}`,
    subdomain: primary.subdomain,
    url: primary.url,
    token: primary.token,
    relay_nodes: relayNodes,
  };
}

function isDispatcherHost(hostname) {
  const h = String(hostname || "").toLowerCase();
  return DISPATCHER_HOSTS.has(h) || h.endsWith(".workers.dev") || h === "localhost" || h === "127.0.0.1";
}

function jsonResponse(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      ...extraHeaders,
    },
  });
}

async function handleTunnelRegister(request, env) {
  const cfg = readWorkerConfig(env);
  if (!cfg || !cfg.hasDispatchableRelay) {
    return jsonResponse({
      error: cfg && cfg.relayPolicy === "off"
        ? "Relay pool is temporarily disabled"
        : "Relay dispatcher misconfigured: RELAY_POOL and node signing secrets are required",
    }, 503);
  }

  // Require application/json before consuming IP rate-limit quota so cross-origin
  // simple requests (e.g. text/plain no-cors POSTs) cannot burn victim quota or KV writes.
  const mediaType = String(request.headers.get("content-type") || "").split(";")[0].trim().toLowerCase();
  if (mediaType !== "application/json") {
    return jsonResponse({ error: "Content-Type must be application/json" }, 415);
  }

  const clientIP = normalizeRateLimitIP(request.headers.get("CF-Connecting-IP") || "unknown");
  if (!checkIPRegisterLimit(clientIP)) {
    return jsonResponse({ error: "Too many registration requests, please retry later" }, 429, {
      "Retry-After": "60",
    });
  }

  const contentLen = Number(request.headers.get("content-length") || "0");
  if (contentLen > MAX_REGISTER_BODY_BYTES) {
    return jsonResponse({ error: "Payload too large" }, 413);
  }

  let readResult;
  try {
    readResult = await readRequestTextLimited(request, MAX_REGISTER_BODY_BYTES);
  } catch {
    return jsonResponse({ error: "Failed to read request body" }, 400);
  }
  if (readResult.tooLarge) {
    return jsonResponse({ error: "Payload too large" }, 413);
  }

  let body;
  try {
    body = JSON.parse(readResult.text);
  } catch {
    return jsonResponse({ error: "Invalid JSON body" }, 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return jsonResponse({ error: "JSON body must be an object" }, 400);
  }

  if (typeof body.machine_id !== "string") {
    return jsonResponse({ error: "machine_id must be a string" }, 400);
  }
  const machineId = body.machine_id.trim();
  if (machineId.length < 16 || machineId.length > 256) {
    return jsonResponse({ error: "machine_id must be between 16 and 256 characters" }, 400);
  }

  const requiredInvite = String(env.INVITE_CODE || "").trim();
  if (requiredInvite !== "") {
    const bodyInvite = typeof body.invite_code === "string" ? body.invite_code : "";
    const inviteCode = String(bodyInvite || request.headers.get("X-Invite-Code") || "").trim();
    const inviteOK = await constantTimeStringEqual(inviteCode, requiredInvite);
    if (!inviteOK) {
      return jsonResponse({ error: "Invalid invite code" }, 403);
    }
  }

  const region = detectClientRegion(request);
  const [shortId, ownerHash] = await Promise.all([
    generateStableShortId(machineId),
    computeOwnerHash(machineId),
  ]);

  const ownerCheck = await verifyAndBindRelayOwner(env, shortId, ownerHash);
  if (!ownerCheck.ok) {
    return jsonResponse({ error: ownerCheck.error }, ownerCheck.status);
  }

  const relayResp = await buildRelayV1Response(cfg, shortId, ownerHash, region);
  if (!relayResp) {
    return jsonResponse({ error: "No dispatchable relay nodes available" }, 503);
  }
  return jsonResponse(relayResp, 200);
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const hostname = url.hostname.toLowerCase();

    if (!isDispatcherHost(hostname)) {
      return jsonResponse({ error: "Not Found" }, 404);
    }

    if (request.method === "GET" && (url.pathname === "/" || url.pathname === "/healthz")) {
      const cfg = readWorkerConfig(env);
      return jsonResponse({
        status: "ok",
        service: SERVICE_NAME,
        version: WORKER_VERSION,
        token_prefix: TOKEN_PREFIX,
        base_domain: cfg ? cfg.baseDomain : BASE_DOMAIN_DEFAULT,
        relay_policy: cfg ? cfg.relayPolicy : "off",
        relay_nodes_count: cfg ? cfg.relayPool.length : 0,
      });
    }

    if (request.method === "GET" && url.pathname === "/api/relay/pool") {
      const cfg = readWorkerConfig(env);
      const region = detectClientRegion(request);
      let bodyJson = cfg && cfg.poolJsonByRegion ? cfg.poolJsonByRegion.get(region) : "";
      if (!bodyJson) {
        const ordered = cfg ? getOrderedRelayNodes(cfg, region) : [];
        bodyJson = JSON.stringify({
          status: "ok",
          version: WORKER_VERSION,
          region,
          relay_policy: cfg ? cfg.relayPolicy : "off",
          nodes: ordered.map((n) => ({
            id: n.id,
            region: n.region,
            priority: n.priority,
            health_url: n.healthUrl,
            host_template: `${n.subdomainPrefix}{sid}.${n.baseDomain}`,
          })),
        });
        if (cfg && cfg.poolJsonByRegion) {
          cfg.poolJsonByRegion.set(region, bodyJson);
        }
      }
      return new Response(bodyJson, {
        status: 200,
        headers: {
          "Content-Type": "application/json; charset=utf-8",
          "Cache-Control": "private, max-age=300",
          "X-Content-Type-Options": "nosniff",
        },
      });
    }

    if (url.pathname === "/api/tunnel/register" && request.method === "POST") {
      return handleTunnelRegister(request, env);
    }

    return jsonResponse({ error: "Not Found" }, 404);
  },
};
