# Modex 零知识 E2EE 中继接入方案与多租户节点部署蓝图

> 定位：为 Modex（`codex-mobile`）引入与 Multigravity 同级的零配置公网零知识 E2EE 中继连接能力，初期采用 **6 台零推送密钥常驻大盘机同机多租户强隔离复用**（零新增 VPS 成本），全链路与 `multigravity.app` 做到域名、证书、HMAC 密钥、配额、调度面与加密域六重隔离，并支持后续 5 分钟热切拆分至 Modex 独立专机（客户端零发版）。

---

## 一、架构全景与六重隔离边界

```mermaid
flowchart TB
    subgraph Edge["控制面：独立 Cloudflare Worker (modex-tunnel · dispatcher.modex.page)"]
        W1["GET /api/relay/pool\n按大洲排序返回 r-{sid}.<node>.modex.page\n(5m 边缘缓存，零密钥/零用户数据)"]
        W2["POST /api/tunnel/register\nRELAY_OWNERS KV 防 32-bit 碰撞抢注\n逐节点独立密钥签发 mdxr1.* HMAC 令牌"]
    end

    subgraph Nodes["数据面：6 台零推送密钥常驻 VPS (mgy-relay v1.3.0 多租户 + SNI 多证书 + SIGHUP 热重载)"]
        N1["hk1 (vps-hk4 · 野草云 2C2G/600G)\n大陆电信 44ms CN2 第一主力 · cap=300"]
        N2["hk2 (vps-hk5 · OrangeVPS 2C4G/2TB)\n香港跨厂商双活大盘 · cap=600"]
        N3["jp1 (vps-jp3 · CSTserver 2C2G/1TB)\n日本 & 华东直连主力 · cap=300"]
        N4["sg1 + sg1-cf (vps-sg4 · OrangeVPS 2C4G/2TB)\n东南亚主力 + 全球橙云穿透兜底 · cap=600"]
        N5["usw1 (vps-la2 · CloudCone 1C1G/3TB)\n美西大流量主力 · cap=200"]
        N6["eu1 (vps-eu2 · Servitro 1C4G/1TB)\n欧洲主力 · cap=500"]
    end

    subgraph Host["用户电脑端：cmgateway (保留既有 LAN/Tailscale 物理边界)"]
        H1["RelayPoolProvider\n物理直连优先 3 样本测速 + 15ms 决胜带\n3 条并发 WSS(/_modex_tunnel)+yamux 池\n滞回切换 + 双时钟 4s 休眠自愈"]
        H2["StreamListener + RelayGuardMiddleware\n独立内存 net.Listener + 私有 ConnContext\n中继明文硬返 HTTP 426 e2ee_required\n不放宽 localNets / Tailscale 边界"]
        H3["modex-e2ee-v1 终结层\nECDH P-256 + HKDF-SHA256 + AES-256-GCM\nbin2+flate + ReplayGuard + SSE seq-AAD"]
    end

    subgraph Mobile["手机端：原生 iOS / Android (无公网 Web 管理页)"]
        M1["ConnectionRoutePolicy\nLAN 优先 -> Tailscale -> E2EE 中继自动切换"]
        M2["RelayPoolResolver\n在线：加密头 X-Modex-Cloud-URL 热更新\n离线：查 /api/relay/pool 并发探活 + 公钥指纹防串台"]
    end

    Host -- "启动 / 每6h刷池续签" --> W2
    Host -- "反连最优 1 台 VPS (mdxr1.*)" --> N1
    Mobile -- "全程 modex-e2ee-v1 密文" --> N1
    Mobile -. "失联时拉模板并发寻路" .-> W1
```

### 与 Multigravity 的六重硬隔离

| 隔离维度 | Multigravity (`default` 租户) | Modex (`modex` 租户) | 强校验点 |
| :--- | :--- | :--- | :--- |
| **控制面 Worker** | `mgy-tunnel` (`dispatcher.multigravity.app`) | `modex-tunnel` (`dispatcher.modex.page`) | 独立脚本、独立 KV `RELAY_OWNERS`、不绑 `*.modex.page/*` 通配路由 |
| **域名与 DNS** | `*.hk4.multigravity.app` 等 | `*.hk1.modex.page` 等（独立逻辑编号） | `mgy-relay v1.3.0` 启动强校验跨租户后缀零重叠 |
| **TLS 证书** | `/etc/mgy-relay/origin.{crt,key}` | `/etc/mgy-relay/modex.{crt,key}`（SNI 独立路由） | 绝不共签同一张证书；`SIGHUP` 原子热重载零断流 |
| **HMAC 密钥与令牌** | `MGY_RELAY_SIGNING_SECRET` + `mgyr1.*` + `/_mgy_tunnel` | `MODEX_RELAY_SECRET_*` + `mdxr1.*` + `/_modex_tunnel` | 前缀、路径、密钥、域名后缀四者绑定校验，零跨签可能 |
| **容量、限流与监控** | `default` 独立 `max_tunnels` + SID/IP 配额桶 + `/healthz` | `modex` 独立 `max_tunnels` + `modex\|*` 配额桶 + 独立 `/healthz` | Modex 触顶或被限速绝不挤占 `mgy` 槽位与监控指标 |
| **应用层 E2EE 域** | `mgy-e2ee-v1` + `X-Mgy-E2EE-Device` | `modex-e2ee-v1` + `X-Modex-E2EE-Device` | 二维码、设备密钥、配对票据 100% 不可互通 |

---

## 二、6 台共享节点分配与生产部署模板

> **红线排除**：严格排除 `la3`/`use3`/`eu1`（承载 `push.multigravity.app` APNs/FCM 私钥）、`tw2`/`hk2`/`jp2`/`sg2`（`2027-02/03` 退场 GCP）、`tw1`（78G 小盘）、`lax`（Cogent 故障且临期）。

| Modex 节点 ID | 共享物理机 | Cloudflare DNS (`modex.page` Zone) | Worker Secret 名 | `max_tunnels` | 优先级 |
| :--- | :--- | :--- | :--- | :---: | :---: |
| `hk1-direct` | `vps-hk4` (`187.53.92.126`) | `ctl.hk1` / `*.hk1` → A (灰云) | `MODEX_RELAY_SECRET_HK1` | `300` | `ap / P5` |
| `hk2-direct` | `vps-hk5` (`61.15.193.253`) | `ctl.hk2` / `*.hk2` → A (灰云) | `MODEX_RELAY_SECRET_HK2` | `600` | `ap / P8` |
| `jp1-direct` | `vps-jp3` (`154.36.181.189`) | `ctl.jp1` / `*.jp1` → A (灰云) | `MODEX_RELAY_SECRET_JP1` | `300` | `ap / P10` |
| `sg1-direct` + `sg1-cf` | `vps-sg4` (`104.234.177.72`) | `ctl.sg1` / `*.sg1` → A (灰云)；`relay` / `*` → A (橙云) | `MODEX_RELAY_SECRET_SG1` | `600` | `ap P12 / global P999` |
| `usw1-direct` | `vps-la2` (`113.20.12.140`) | `ctl.usw1` / `*.usw1` → A (灰云) | `MODEX_RELAY_SECRET_USW1` | `200` | `us / P10` |
| `eu1-direct` | `vps-eu2` (`89.106.85.198`) | `ctl.eu1` / `*.eu1` → A (灰云) | `MODEX_RELAY_SECRET_EU1` | `500` | `eu / P10` |

> **一级泛域橙云兜底说明**：`modex.page` 与 `www.modex.page` 使用 Workers Custom Domain 绑给 `modex-website`（优先级高于泛解析 A 记录），且 `modex-tunnel` 仅绑 `dispatcher.modex.page`（不绑 `*.modex.page/*`）。因此 `relay.modex.page` + `*.modex.page`（橙云 Proxied A 记录指向 `vps-sg4`）可零成本复用 Cloudflare Free Universal SSL 并在企业防火墙/封锁场景穿透兜底，同时零 Worker 空转发计费。

### 单机 `/etc/mgy-relay/tenants.json` 模板（权限 `0600`）

普通直连节点示例（以 `vps-hk4` 承载 `hk1.modex.page` 为例）：

```json
[
  {
    "id": "modex",
    "service_name": "modex-relay",
    "token_prefix": "mdxr1",
    "upgrade_path": "/_modex_tunnel",
    "pool_max_header": "X-Modex-Relay-Pool-Max",
    "proxy_header": "X-Modex-Relay",
    "signing_secret": "<64-hex-from-openssl-rand-hex-32>",
    "control_hosts": ["ctl.hk1.modex.page"],
    "allowed_suffixes": [".hk1.modex.page"],
    "max_tunnels": 300,
    "max_streams_per_tunnel": 64,
    "disable_offline_html": true,
    "tls_cert": "/etc/mgy-relay/modex.crt",
    "tls_key": "/etc/mgy-relay/modex.key"
  }
]
```

`vps-sg4`（同时承载灰云直连 `sg1.modex.page` + 橙云兜底 `relay.modex.page` / `*.modex.page`）：

```json
[
  {
    "id": "modex",
    "service_name": "modex-relay",
    "token_prefix": "mdxr1",
    "upgrade_path": "/_modex_tunnel",
    "pool_max_header": "X-Modex-Relay-Pool-Max",
    "proxy_header": "X-Modex-Relay",
    "signing_secret": "<64-hex-from-openssl-rand-hex-32>",
    "control_hosts": ["ctl.sg1.modex.page", "relay.modex.page"],
    "allowed_suffixes": [".sg1.modex.page", ".modex.page"],
    "max_tunnels": 600,
    "max_streams_per_tunnel": 64,
    "disable_offline_html": true,
    "tls_cert": "/etc/mgy-relay/modex.crt",
    "tls_key": "/etc/mgy-relay/modex.key"
  }
]
```

配套在 `/etc/mgy-relay/relay.env` 追加 1 行：
```dotenv
MGY_RELAY_TENANTS_FILE=/etc/mgy-relay/tenants.json
```

在 `/etc/systemd/system/mgy-relay.service` `[Service]` 追加热重载指令（从此 `acme.sh` 续期双域证书均**零断流、不踢在线隧道**）：
```ini
ExecReload=/bin/kill -HUP $MAINPID
```

`acme.sh` 为 Modex 签发独立通配符证书（不碰 `origin.{crt,key}`）：
```bash
# 常规直连节点 (hk1/hk2/jp1/usw1/eu1):
~/.acme.sh/acme.sh --issue --dns dns_cf -k ec-384 \
  -d 'hk1.modex.page' -d '*.hk1.modex.page'
~/.acme.sh/acme.sh --install-cert -d 'hk1.modex.page' --ecc \
  --fullchain-file /etc/mgy-relay/modex.crt \
  --key-file /etc/mgy-relay/modex.key \
  --reloadcmd 'chmod 600 /etc/mgy-relay/modex.key && systemctl reload mgy-relay'

# sg4 (直连 + 橙云兜底):
~/.acme.sh/acme.sh --issue --dns dns_cf -k ec-384 \
  -d 'sg1.modex.page' -d '*.sg1.modex.page' -d 'modex.page' -d '*.modex.page'
```

---

## 三、`codex-mobile` 网关与双端客户端接入设计

### 3.1 `cmgateway` 零破坏接入架构（严守 `localNets` 边界）

现有 `host/cmd/cmgateway/routes.go` 通过 `localNets` 在 TCP `Accept()` 层强拦截非私网/非 Tailscale 流量，且 `pair.go` 的 `g.mobile()` 要求 `r.TLS != nil && (localSource(src) || tailscalePeer(src) != "")`。

接入中继时**禁止放宽 `localNets` 或允许公网明文直连 `g.mobile()`**，而是按以下分层接入：

1. **进程内物理隔离（复刻 `mgy` `StreamListener` 模式）**：
   - 新增 `host/internal/relay/`（直接复用 `antigravity-mobile/internal/relay` 的 `pool.go`、`wsconn.go`、`listener.go`，将协议头与默认路径参数化为 `X-Modex-Relay-Pool-Max`、`/_modex_tunnel`、`mdxr1`）；
   - 新增 `host/internal/e2ee/`（基于 `antigravity-mobile/internal/e2ee`，全面域隔离为 `modex-e2ee-v1`）；
   - `cmgateway` 后台拉起 `RelayPoolProvider`，将 `yamux.AcceptStream()` 推入独立的进程内 `StreamListener`；
   - 在 `StreamListener` 上挂载独立 `relayHTTPServer`，`ConnContext` 注入不可伪造的包私有 `relayTransportKey`。
2. **强制防降级中间件（`RelayGuardMiddleware`）**：
   - 凡携带 `relayTransportKey` 的请求，**仅放行 4 个端点**：
     - `GET /healthz`（返回 `{"status":"ok","e2ee":true,"e2ee_pub":"<65B-b64url>","gateway_id":"<sha256[:16]>","enc":["bin2","flate","stream-sse1"]}`）
     - `POST /v1/e2ee/pair`（使用临时 ECDH + `gateway_pub` 派生 `pairKey`，提交一次性配对码与设备名，签发 `device_id`、`token` 与 16B 随机 `e2ee_salt` 派生永久 `deviceKey`）
     - `POST /v1/e2ee/rpc`（外层仅露 `X-Modex-E2EE-Device: <device_id>`，解密验重放后，经内部 `httptest.ResponseRecorder` / 内存合成请求调用 `g.mobileDispatch(w, innerReq, deviceID, routeRelay)`，并将响应 `bin2+flate` 加密回传，附带加密响应头 `X-Modex-Cloud-URL` 供客户端静默刷新最新中继节点）
     - `POST /v1/e2ee/stream`（专用于 `GET /v1/events?thread=<id>` 的加密实时事件流，见 3.2 节）
   - 其余一切明文 `/v1/*` 路由经中继进入时**无条件返回 `HTTP 426 Upgrade Required` (`{"error":"e2ee_required"}`)**。
3. **老设备免重新扫码升级**：
   - 在现有 LAN/Tailscale 通道新增 `POST /v1/e2ee/upgrade`（需已配对 Device Bearer Token），已配对的 v0.3.0 手机升级 App 后连上 LAN 自动协商 `deviceKey` 并拉取 `cloud_url` + `e2ee_pub`，离开家门自动切入公网 E2EE 中继，**免重新扫码**。

### 3.2 为什么 `/v1/events` 用「加密 SSE (`POST /v1/e2ee/stream`)」而不是额外引入 WebSocket？

核查现有双端代码（[Connection.swift](file:///Users/hal9000/Projects/codex-mobile/ios/CodexMobile/Connection.swift#L150-L191) 与 [chat.go](file:///Users/hal9000/Projects/codex-mobile/host/cmd/cmgateway/chat.go#L637-L639)），Modex 的全部实时对话流均基于 **HTTP 逐行 JSON 流（`GET /v1/events?thread=<id>`）**，移动端目前零 WebSocket 依赖：

- 客户端向 `POST /v1/e2ee/stream` 发送一个加密 `StreamOpenFrame`（含 `thread`、`grantVersion`、`Authorization`、`ts`、`req_id`，走 `ReplayGuard` 校验，AAD = `modex-e2ee-v1:<device_id>:stream-open`）；
- 网关解密验证后返回 `HTTP 200` + `Content-Type: text/event-stream` + `Cache-Control: no-store`：
  - `mgy-relay` 已对 `text/event-stream` 原生支持 `FlushInterval: -1` 并自动解除 `ReadDeadline`/`WriteDeadline`（不会触发 240s 断流）；
  - 每条 `ChatEvent` JSON 行先按需 `flate` 压缩，再用 `deviceKey` + 递增帧号 `seq` 加密（AAD = `modex-e2ee-v1:<device_id>:stream-s2c:<seq>`，彻底防重放/乱序/截断），输出为 `data: <base64url(nonce || ct || tag)>\n\n`；
  - 每 20 秒输出 `: keepalive\n\n` 穿透 Cloudflare 橙云与移动蜂窝 NAT 空闲回收；
  - iOS `URLSession.bytes(for:).lines` 与 Android `BufferedReader.readLine()` 原生零依赖逐行解密即可直接喂给现有 `ChatEvent` 解码器！

### 3.3 严格兼容 v0.3.0 的配对 URI 与双端存储改造

> **关键发现（源码核实）**：[Protocol.kt](file:///Users/hal9000/Projects/codex-mobile/android/app/src/main/java/page/modex/app/Protocol.kt#L120-L125) 对 `v=1` 配对码做了**严格键集相等校验** `map.keys != setOf("v", "h", "fp", "p", "k")`。因此绝不能往 `v=1` 链接里硬塞新字段，否则会导致未升级的 v0.3.0 Android 客户端直接报错。

- **双版本配对 URI 规范**：
  - `v=1`（本地模式 / 仅局域网）：保持 `codexmobile://pair?v=1&h=<lan_ips>&p=47357&fp=<cert_sha256>&k=<code43>` 逐字节不变；
  - `v=2`（开启 E2EE 远程中继）：`codexmobile://pair?v=2&h=<lan_ips_optional>&p=47357&fp=<cert_sha256>&k=<code43>&r=<https_relay_url>&pk=<gateway_e2ee_pub_b64url>`（`h` 可为空以支持纯异地远程扫码配对）。
- **iOS（[Pairing.swift](file:///Users/hal9000/Projects/codex-mobile/ios/CodexMobile/Pairing.swift) + [Connection.swift](file:///Users/hal9000/Projects/codex-mobile/ios/CodexMobile/Connection.swift)）与 Android（[Protocol.kt](file:///Users/hal9000/Projects/codex-mobile/android/app/src/main/java/page/modex/app/Protocol.kt) + [Vault.kt](file:///Users/hal9000/Projects/codex-mobile/android/app/src/main/java/page/modex/app/Vault.kt)）扩展字段**：
  - 在 `Host` / `Device` 持久化结构中向后兼容地新增可选字段：`relayURL: String?`、`e2eePub: String?`、`e2eeKey: String?`、`gatewayID: String?`（老数据缺省为 `nil`，通过 LAN 首连静默调用 `/v1/e2ee/upgrade` 补齐）；
  - 路由优先级：`LAN 直连 (1.5s 探测) → Tailscale → 公网 E2EE 中继`；中继返回 `502/503 gateway_offline` 时，单飞调用 `GET https://dispatcher.modex.page/api/relay/pool` 用 `sid` 并发探活并校验 `gateway_id` 一致性后自动切节点。

---

## 四、自建中继单文件上限自定义与上线触发线

### 4.1 自建中继自定义传输上限（10 ~ 256 MiB）

官方共享中继（`*.modex.page`）在服务端、电脑端网关与双端客户端强制锁死单文件 **64 MiB**，避免大文件挤占公共带宽。若用户通过自有 `MODEX_RELAY_DISPATCHER` + 私有 `mgy-relay` VPS 自建中继，可按以下两步将单文件上限调整至 **10 ~ 256 MiB**（默认仍为 64 MiB；受整包 AES-256-GCM 内存缓冲物理约束，硬封顶 256 MiB）：

1. **自建中继 VPS（`/etc/mgy-relay/relay.env`）**：
   - 将 `MGY_RELAY_MAX_REQ_BODY_MB` 调至 `目标上限 + 16` 以上（例如 200 MiB 填 `216`，或 `0` 关闭限制）；`mgy-relay` 会按请求体上限自动把大文件读写超时从 `240s` 放大至最高 `900s`（也可通过 `MGY_RELAY_LARGE_TRANSFER_TIMEOUT` 显式覆盖）；
   - 若前方存在 Nginx/Caddy 反代，同步调大请求体上限；若超过 **100 MiB**，请使用**灰云直连**而非 Cloudflare Free/Pro 橙云代理（受平台 100 MB 硬限）。
2. **电脑端网关（`~/.codex-mobile/.env`）**：
   ```env
   MODEX_RELAY_DISPATCHER=https://dispatcher.example.com
   MODEX_CUSTOM_RELAY_MAX_MB=200
   # 若设置超过 200 MiB（如 256），同步放宽局域网直连上限
   # MODEX_MAX_UPLOAD_MB=256
   ```
   重启 `modex restart` 后，网关通过 `/v1/overview` 的 `relayMaxUploadMB` 自动下发给 iOS / Android 客户端（当客户端连接官方 `*.modex.page` 域名时，两端均会二次兜底强制钳制在 `64 MiB`）。

### 4.2 上线与拆分触发线

1. **上线顺序**：
   - Step 1：将 `antigravity-mobile` `feat/relay-multi-tenant`（`mgy-relay v1.3.0`）灰度滚动升级至 6 台共享节点（先金丝雀 `vps-sg4`，再 `eu2 → la2 → jp3 → hk5 → hk4`，每台保留 `mgy-relay.bak` 回滚）；
   - Step 2：在 Cloudflare `modex.page` Zone 添加 12 条灰云 A 记录 + 2 条橙云兜底 A 记录，创建 `RELAY_OWNERS` KV，生成 6 份独立 256-bit 密钥写入 `modex-tunnel` Worker Secrets 与各机 `/etc/mgy-relay/tenants.json`，`acme.sh` 签发 6 份独立 `modex.{crt,key}` 并 `SIGHUP` 热加载，部署 `relay-worker/` 至 `dispatcher.modex.page`；
   - Step 3：逐台冒烟验证 `ctl.<node>.modex.page/healthz`、`wss://ctl.<node>.modex.page/_modex_tunnel`（`101` + `X-Modex-Relay-Pool-Max: 4`）以及 `mgy` 原入口零影响；
   - Step 4：落地 `codex-mobile` `cmgateway` + iOS + Android `modex-e2ee-v1` 与 `v=2` 配对发版。
2. **物理拆分触发线（满足任一即新购专机热切）**：
   - Modex 站稳 **500–800 DAU** 或任一共享机 Modex 月流量占比 > **20%**；
   - `vps-la2`（1C1G）总 RSS 持续超过 **280 MB / 450 MB**（优先为 Modex 单独采购 1 台 `\$12.88/年` 2GB 北美专机）；
   - `2027-02-15` 前（`mgy` 四台亚洲 GCP 退场窗口）联合复核双项目亚太总水位。
