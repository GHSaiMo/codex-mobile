import test from "node:test";
import assert from "node:assert/strict";
import crypto from "node:crypto";
import worker, {
  computeOwnerHash,
  generateStableShortId,
  normalizeRateLimitIP,
  resetIsolateCachesForTest,
} from "./worker.mjs";

function makeMemoryKV() {
  const store = new Map();
  return {
    store,
    async get(k) {
      return store.has(k) ? store.get(k) : null;
    },
    async put(k, v) {
      store.set(k, String(v));
    },
  };
}

function makePoolEnv(overrides = {}) {
  const pool = [
    {
      id: "hk1-direct",
      region: "ap",
      priority: 5,
      endpoint: "wss://ctl.hk1.modex.page/_modex_tunnel",
      health_url: "https://ctl.hk1.modex.page/healthz",
      host_template: "r-{sid}.hk1.modex.page",
      secret_env: "MODEX_RELAY_SECRET_HK1",
      enabled: true,
    },
    {
      id: "usw1-direct",
      region: "us",
      priority: 10,
      endpoint: "wss://ctl.usw1.modex.page/_modex_tunnel",
      health_url: "https://ctl.usw1.modex.page/healthz",
      host_template: "r-{sid}.usw1.modex.page",
      secret_env: "MODEX_RELAY_SECRET_USW1",
      enabled: true,
    },
    {
      id: "eu1-direct",
      region: "eu",
      priority: 10,
      endpoint: "wss://ctl.eu1.modex.page/_modex_tunnel",
      health_url: "https://ctl.eu1.modex.page/healthz",
      host_template: "r-{sid}.eu1.modex.page",
      secret_env: "MODEX_RELAY_SECRET_EU1",
      enabled: true,
    },
    {
      id: "disabled-node",
      region: "ap",
      priority: 1,
      endpoint: "wss://ctl.off.modex.page/_modex_tunnel",
      host_template: "r-{sid}.off.modex.page",
      secret_env: "MODEX_RELAY_SECRET_HK1",
      enabled: false,
    },
    {
      id: "sg1-cf",
      region: "global",
      priority: 999,
      endpoint: "wss://relay.modex.page/_modex_tunnel",
      health_url: "https://relay.modex.page/healthz",
      host_template: "r-{sid}.modex.page",
      secret_env: "MODEX_RELAY_SECRET_SG1",
      enabled: true,
    },
  ];
  return {
    BASE_DOMAIN: "modex.page",
    RELAY_POLICY: "prefer",
    RELAY_POOL: JSON.stringify(pool),
    MODEX_RELAY_SECRET_HK1: "secret-hk1-111111111111111111111111",
    MODEX_RELAY_SECRET_USW1: "secret-usw1-222222222222222222222222",
    MODEX_RELAY_SECRET_EU1: "secret-eu1-333333333333333333333333",
    MODEX_RELAY_SECRET_SG1: "secret-sg1-444444444444444444444444",
    RELAY_OWNERS: makeMemoryKV(),
    ...overrides,
  };
}

function makeReq(path, { method = "GET", host = "dispatcher.modex.page", ip = "198.51.100.10", continent = "AS", body, headers = {} } = {}) {
  const req = new Request(`https://${host}${path}`, {
    method,
    headers: {
      "CF-Connecting-IP": ip,
      ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
      ...headers,
    },
    body: body !== undefined ? (typeof body === "string" ? body : JSON.stringify(body)) : undefined,
  });
  Object.defineProperty(req, "cf", { value: { continent }, configurable: true });
  return req;
}

function verifyNodeHmacToken(token, secret) {
  const parts = token.split(".");
  assert.equal(parts.length, 3);
  assert.equal(parts[0], "mdxr1");
  const expectedSig = crypto
    .createHmac("sha256", secret)
    .update(parts[1])
    .digest("base64url");
  assert.equal(parts[2], expectedSig);
  return JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"));
}

test("GET /healthz and /api/relay/pool region ordering and disabled filtering", async () => {
  resetIsolateCachesForTest();
  const env = makePoolEnv();

  const hzRes = await worker.fetch(makeReq("/healthz"), env);
  assert.equal(hzRes.status, 200);
  const hz = await hzRes.json();
  assert.equal(hz.status, "ok");
  assert.equal(hz.token_prefix, "mdxr1");
  assert.equal(hz.relay_nodes_count, 4);

  const usPoolRes = await worker.fetch(makeReq("/api/relay/pool", { continent: "NA" }), env);
  assert.equal(usPoolRes.status, 200);
  const usPool = await usPoolRes.json();
  assert.equal(usPool.region, "us");
  assert.deepEqual(
    usPool.nodes.map((n) => n.id),
    ["usw1-direct", "hk1-direct", "eu1-direct", "sg1-cf"]
  );
  assert.equal(usPool.nodes[0].host_template, "r-{sid}.usw1.modex.page");

  const euPoolRes = await worker.fetch(makeReq("/api/relay/pool", { continent: "EU" }), env);
  const euPool = await euPoolRes.json();
  assert.equal(euPool.nodes[0].id, "eu1-direct");
});

test("POST /api/tunnel/register signs per-node mdxr1 tokens with isolated secrets and enforces KV ownership", async () => {
  resetIsolateCachesForTest();
  const kv = makeMemoryKV();
  const env = makePoolEnv({ RELAY_OWNERS: kv });
  const machineId = "modex-machine-id-0123456789abcdef";

  const res = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      continent: "AS",
      body: { machine_id: machineId },
    }),
    env
  );
  assert.equal(res.status, 200);
  const data = await res.json();
  assert.equal(data.success, true);
  assert.equal(data.mode, "relay_v1");
  assert.equal(data.relay_nodes.length, 4);

  const sid = await generateStableShortId(machineId);
  const oh = await computeOwnerHash(machineId);
  assert.equal(kv.store.get(`modex-owner:${sid}`), oh);

  const byId = Object.fromEntries(data.relay_nodes.map((n) => [n.id, n]));
  const hkClaims = verifyNodeHmacToken(byId["hk1-direct"].token, env.MODEX_RELAY_SECRET_HK1);
  assert.equal(hkClaims.v, 1);
  assert.equal(hkClaims.sid, sid);
  assert.equal(hkClaims.oh, oh.slice(0, 32));
  assert.equal(hkClaims.dom, `r-${sid}.hk1.modex.page`);

  const usClaims = verifyNodeHmacToken(byId["usw1-direct"].token, env.MODEX_RELAY_SECRET_USW1);
  assert.equal(usClaims.dom, `r-${sid}.usw1.modex.page`);

  // Verify HK1 token does NOT verify with USW1 secret
  assert.throws(() => verifyNodeHmacToken(byId["hk1-direct"].token, env.MODEX_RELAY_SECRET_USW1));

  // Simulate 32-bit shortId collision hijack attempt from a different machineId
  kv.store.set(`modex-owner:${sid}`, "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff");
  const hijackRes = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip: "198.51.100.11",
      body: { machine_id: machineId },
    }),
    env
  );
  assert.equal(hijackRes.status, 403);
});

test("fail-closed without RELAY_OWNERS KV on public dispatcher, allows with invite code", async () => {
  resetIsolateCachesForTest();
  const envNoKV = makePoolEnv({ RELAY_OWNERS: undefined });
  const res = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      body: { machine_id: "modex-machine-id-no-kv-test-0001" },
    }),
    envNoKV
  );
  assert.equal(res.status, 503);

  const envInvite = makePoolEnv({ RELAY_OWNERS: undefined, INVITE_CODE: "alpha-secret-code" });
  const badInvite = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip: "198.51.100.12",
      body: { machine_id: "modex-machine-id-no-kv-test-0001", invite_code: "wrong" },
    }),
    envInvite
  );
  assert.equal(badInvite.status, 403);

  const okInvite = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip: "198.51.100.13",
      body: { machine_id: "modex-machine-id-no-kv-test-0001", invite_code: "alpha-secret-code" },
    }),
    envInvite
  );
  assert.equal(okInvite.status, 200);
});

test("rejects unknown hosts, oversized bodies, invalid machine_id, and rate limits IPv6 /64", async () => {
  resetIsolateCachesForTest();
  const env = makePoolEnv();

  const wrongHost = await worker.fetch(makeReq("/healthz", { host: "r-abcd1234.modex.page" }), env);
  assert.equal(wrongHost.status, 404);

  const tooBig = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip: "198.51.100.20",
      body: "a".repeat(5000),
    }),
    env
  );
  assert.equal(tooBig.status, 413);

  const shortIdErr = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip: "198.51.100.21",
      body: { machine_id: "too-short" },
    }),
    env
  );
  assert.equal(shortIdErr.status, 400);

  // IPv6 /64 grouping: two hosts in same /64 share one rate limit bucket
  assert.equal(normalizeRateLimitIP("2001:db8:1:2::1"), normalizeRateLimitIP("2001:db8:1:2::9999"));
  for (let i = 0; i < 10; i++) {
    const r = await worker.fetch(
      makeReq("/api/tunnel/register", {
        method: "POST",
        ip: `2001:db8:1:2::${i + 1}`,
        body: { machine_id: "modex-machine-id-ipv6-rate-0001" },
      }),
      env
    );
    assert.equal(r.status, 200);
  }
  const limited = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip: "2001:db8:1:2::ff",
      body: { machine_id: "modex-machine-id-ipv6-rate-0001" },
    }),
    env
  );
  assert.equal(limited.status, 429);
});

test("missing per-node secret_env fails closed without falling back to shared RELAY_SIGNING_SECRET and refreshes cache when restored", async () => {
  resetIsolateCachesForTest();
  const env = makePoolEnv({
    RELAY_SIGNING_SECRET: "shared-fallback-secret-000000000000",
    MODEX_RELAY_SECRET_HK1: "",
  });

  // hk1-direct explicitly declares secret_env=MODEX_RELAY_SECRET_HK1; with that secret missing,
  // it must be omitted from /healthz, /api/relay/pool, and /api/tunnel/register rather than
  // silently signing with RELAY_SIGNING_SECRET.
  const hz = await (await worker.fetch(makeReq("/healthz"), env)).json();
  assert.equal(hz.relay_nodes_count, 3);

  const pool = await (await worker.fetch(makeReq("/api/relay/pool", { continent: "AS" }), env)).json();
  assert.deepEqual(
    pool.nodes.map((n) => n.id),
    ["eu1-direct", "usw1-direct", "sg1-cf"]
  );

  const regRes = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      continent: "AS",
      body: { machine_id: "modex-machine-id-secret-isolation-01" },
    }),
    env
  );
  assert.equal(regRes.status, 200);
  const reg = await regRes.json();
  assert.equal(reg.relay_nodes.some((n) => n.id === "hk1-direct"), false);

  // Restoring MODEX_RELAY_SECRET_HK1 in the same isolate must invalidate cached config.
  const restoredEnv = { ...env, MODEX_RELAY_SECRET_HK1: "secret-hk1-restored-111111111111" };
  const hzAfter = await (await worker.fetch(makeReq("/healthz"), restoredEnv)).json();
  assert.equal(hzAfter.relay_nodes_count, 4);

  const regAfterRes = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      continent: "AS",
      ip: "198.51.100.30",
      body: { machine_id: "modex-machine-id-secret-isolation-01" },
    }),
    restoredEnv
  );
  assert.equal(regAfterRes.status, 200);
  const regAfter = await regAfterRes.json();
  const hkNode = regAfter.relay_nodes.find((n) => n.id === "hk1-direct");
  assert.ok(hkNode, "hk1-direct should reappear once its dedicated secret_env is set");
  verifyNodeHmacToken(hkNode.token, restoredEnv.MODEX_RELAY_SECRET_HK1);
});

test("nodes without any signing secret and pools with RELAY_POLICY=off are not advertised", async () => {
  resetIsolateCachesForTest();
  const poolWithUnkeyed = [
    {
      id: "unkeyed-node",
      region: "ap",
      priority: 5,
      endpoint: "wss://ctl.unkeyed.modex.page/_modex_tunnel",
      host_template: "r-{sid}.unkeyed.modex.page",
      enabled: true,
    },
    {
      id: "keyed-node",
      region: "us",
      priority: 10,
      endpoint: "wss://ctl.keyed.modex.page/_modex_tunnel",
      host_template: "r-{sid}.keyed.modex.page",
      secret_env: "MODEX_RELAY_SECRET_KEYED",
      enabled: true,
    },
  ];
  const envPartial = {
    BASE_DOMAIN: "modex.page",
    RELAY_POLICY: "prefer",
    RELAY_POOL: JSON.stringify(poolWithUnkeyed),
    MODEX_RELAY_SECRET_KEYED: "secret-keyed-11111111111111111111",
    RELAY_OWNERS: makeMemoryKV(),
  };

  const hzPartial = await (await worker.fetch(makeReq("/healthz"), envPartial)).json();
  assert.equal(hzPartial.relay_nodes_count, 1);

  const poolPartial = await (await worker.fetch(makeReq("/api/relay/pool", { continent: "AS" }), envPartial)).json();
  assert.deepEqual(poolPartial.nodes.map((n) => n.id), ["keyed-node"]);

  // RELAY_POLICY=off must hide nodes from /healthz and /api/relay/pool as well as /api/tunnel/register.
  const envOff = makePoolEnv({ RELAY_POLICY: "off" });
  const hzOff = await (await worker.fetch(makeReq("/healthz"), envOff)).json();
  assert.equal(hzOff.relay_policy, "off");
  assert.equal(hzOff.relay_nodes_count, 0);

  const poolOff = await (await worker.fetch(makeReq("/api/relay/pool", { continent: "AS" }), envOff)).json();
  assert.equal(poolOff.relay_policy, "off");
  assert.deepEqual(poolOff.nodes, []);

  const regOff = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      body: { machine_id: "modex-machine-id-policy-off-test01" },
    }),
    envOff
  );
  assert.equal(regOff.status, 503);
});

test("null, empty, or boolean priority falls back to default order instead of coercing to 0", async () => {
  resetIsolateCachesForTest();
  const pool = [
    {
      id: "explicit-primary",
      region: "ap",
      priority: 5,
      endpoint: "wss://ctl.p1.modex.page/_modex_tunnel",
      host_template: "r-{sid}.p1.modex.page",
      enabled: true,
    },
    {
      id: "null-priority",
      region: "ap",
      priority: null,
      endpoint: "wss://ctl.p2.modex.page/_modex_tunnel",
      host_template: "r-{sid}.p2.modex.page",
      enabled: true,
    },
    {
      id: "empty-priority",
      region: "ap",
      priority: "   ",
      endpoint: "wss://ctl.p3.modex.page/_modex_tunnel",
      host_template: "r-{sid}.p3.modex.page",
      enabled: true,
    },
    {
      id: "false-priority",
      region: "ap",
      priority: false,
      endpoint: "wss://ctl.p4.modex.page/_modex_tunnel",
      host_template: "r-{sid}.p4.modex.page",
      enabled: true,
    },
    {
      id: "zero-priority",
      region: "ap",
      priority: 0,
      endpoint: "wss://ctl.p0.modex.page/_modex_tunnel",
      host_template: "r-{sid}.p0.modex.page",
      enabled: true,
    },
  ];
  const env = {
    BASE_DOMAIN: "modex.page",
    RELAY_POLICY: "prefer",
    RELAY_SIGNING_SECRET: "shared-secret-11111111111111111111",
    RELAY_POOL: JSON.stringify(pool),
    RELAY_OWNERS: makeMemoryKV(),
  };

  const res = await (await worker.fetch(makeReq("/api/relay/pool", { continent: "AS" }), env)).json();
  assert.deepEqual(
    res.nodes.map((n) => n.id),
    ["zero-priority", "explicit-primary", "null-priority", "empty-priority", "false-priority"]
  );
  assert.equal(res.nodes[0].priority, 0);
  assert.equal(res.nodes[1].priority, 5);
  assert.equal(res.nodes[2].priority, 20);
  assert.equal(res.nodes[3].priority, 30);
  assert.equal(res.nodes[4].priority, 40);
});

test("only omitted secret keys allow shared signing, including camelCase configuration", async () => {
  resetIsolateCachesForTest();
  const pool = [
    { id: "shared" },
    { id: "dedicated", secretEnv: " NODE_KEY " },
    { id: "empty", secret_env: "" },
    { id: "blank", secret_env: "   " },
    { id: "null", secret_env: null },
    { id: "blank-camel", secretEnv: " " },
    { id: "not-a-name", secret_env: ["NODE_KEY"] },
    { id: "not-a-secret", secret_env: "RELAY_OWNERS" },
    { id: "conflict", secret_env: "MISSING", secretEnv: "NODE_KEY" },
  ].map((node) => ({
    ...node,
    endpoint: "wss://ctl." + node.id + ".test/tunnel",
    base_domain: node.id + ".test",
  }));
  const env = makePoolEnv({
    RELAY_POOL: JSON.stringify(pool),
    RELAY_SIGNING_SECRET: "shared-test-secret",
    NODE_KEY: "dedicated-test-secret",
  });
  const health = await (await worker.fetch(makeReq("/healthz"), env)).json();
  assert.equal(health.relay_nodes_count, 2);
  const listed = await (await worker.fetch(makeReq("/api/relay/pool"), env)).json();
  assert.deepEqual(listed.nodes.map((node) => node.id), ["shared", "dedicated"]);

  const register = () => makeReq("/api/tunnel/register", {
    method: "POST", body: { machine_id: "modex-declared-secret-test" },
  });
  const { relay_nodes } = await (await worker.fetch(register(), env)).json();
  assert.deepEqual(relay_nodes.map((node) => node.id), ["shared", "dedicated"]);
  verifyNodeHmacToken(relay_nodes[0].token, env.RELAY_SIGNING_SECRET);
  verifyNodeHmacToken(relay_nodes[1].token, env.NODE_KEY);

  // A warm cache must not retain a binding that is no longer the env's own.
  const inherited = Object.assign(Object.create({ NODE_KEY: env.NODE_KEY }), env);
  delete inherited.NODE_KEY;
  const after = await (await worker.fetch(makeReq("/api/relay/pool"), inherited)).json();
  assert.deepEqual(after.nodes.map((node) => node.id), ["shared"]);

  const invalid = { ...env, RELAY_POOL: JSON.stringify(pool.slice(2)) };
  assert.equal((await worker.fetch(register(), invalid)).status, 503);
});

test("pool and registration return portable integer priorities for every node", async () => {
  resetIsolateCachesForTest();
  const priorities = [1.5, "2.5", "0", " 5 ", -2147483648, 2147483647, -2147483649, "2147483648", "1e99"];
  const expected = [10, 20, 0, 5, -2147483648, 2147483647, 70, 80, 90];
  const pool = priorities.map((priority, i) => ({
    id: "node-" + i,
    endpoint: "wss://ctl.n" + i + ".test/tunnel",
    base_domain: "n" + i + ".test",
    priority,
  }));
  const env = makePoolEnv({
    RELAY_POOL: JSON.stringify(pool), RELAY_SIGNING_SECRET: "shared-test-secret",
  });
  const listed = await (await worker.fetch(makeReq("/api/relay/pool"), env)).json();
  const registered = await (await worker.fetch(makeReq("/api/tunnel/register", {
    method: "POST", body: { machine_id: "modex-priority-test" },
  }), env)).json();
  for (const nodes of [listed.nodes, registered.relay_nodes]) {
    const byId = new Map(nodes.map((node) => [node.id, node.priority]));
    assert.deepEqual(pool.map((node) => byId.get(node.id)), expected);
  }
});

test("enforces JSON Content-Type, string machine_id, Retry-After, nosniff, and private pool cache", async () => {
  resetIsolateCachesForTest();
  const env = makePoolEnv();

  // /healthz and /api/relay/pool carry nosniff; /api/relay/pool uses private cache for region-varying body.
  const hzRes = await worker.fetch(makeReq("/healthz"), env);
  assert.equal(hzRes.headers.get("X-Content-Type-Options"), "nosniff");

  const poolRes = await worker.fetch(makeReq("/api/relay/pool", { continent: "NA" }), env);
  assert.equal(poolRes.headers.get("Cache-Control"), "private, max-age=300");
  assert.equal(poolRes.headers.get("X-Content-Type-Options"), "nosniff");

  // Simple text/plain cross-origin POST must return 415 without consuming IP rate limit.
  const ip = "198.51.100.77";
  for (let i = 0; i < 12; i++) {
    const csrfRes = await worker.fetch(
      makeReq("/api/tunnel/register", {
        method: "POST",
        ip,
        headers: { "Content-Type": "text/plain" },
        body: JSON.stringify({ machine_id: "modex-csrf-test-0123456789abcdef" }),
      }),
      env
    );
    assert.equal(csrfRes.status, 415);
    assert.equal(csrfRes.headers.get("X-Content-Type-Options"), "nosniff");
  }
  assert.equal(env.RELAY_OWNERS.store.size, 0);

  // Legitimate JSON request from same IP still succeeds because 415 did not burn rate limit.
  const okRes = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip,
      headers: { "Content-Type": "application/json; charset=utf-8" },
      body: { machine_id: "modex-valid-json-0123456789abcdef" },
    }),
    env
  );
  assert.equal(okRes.status, 200);

  // Non-string machine_id values (array/number/object) must be rejected with 400.
  for (const badId of [123456789012345678, ["a", "b", "c", "d", "e", "f", "g", "h", "i"], { id: "x" }]) {
    const badRes = await worker.fetch(
      makeReq("/api/tunnel/register", {
        method: "POST",
        ip: "198.51.100.78",
        body: { machine_id: badId },
      }),
      env
    );
    assert.equal(badRes.status, 400);
  }

  // 429 rate-limit response includes Retry-After: 60.
  for (let i = 0; i < 10; i++) {
    const r = await worker.fetch(
      makeReq("/api/tunnel/register", {
        method: "POST",
        ip: "198.51.100.79",
        body: { machine_id: "modex-valid-json-0123456789abcdef" },
      }),
      env
    );
    assert.equal(r.status, 200);
  }
  const limRes = await worker.fetch(
    makeReq("/api/tunnel/register", {
      method: "POST",
      ip: "198.51.100.79",
      body: { machine_id: "modex-valid-json-0123456789abcdef" },
    }),
    env
  );
  assert.equal(limRes.status, 429);
  assert.equal(limRes.headers.get("Retry-After"), "60");
  assert.equal(limRes.headers.get("X-Content-Type-Options"), "nosniff");
});
