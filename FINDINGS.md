# Analysis notes: why Private Relay is off in some regions

See `README.md` for the installer. These are the raw findings.

macOS 27.2.1 (26B131), Mac16,6. Binary target: `/usr/libexec/networkserviceproxy`
plus `NetworkServiceProxy.framework`. Everything below was verified on this machine.

## 1. How the region decision actually works

**Domain / endpoint inventory (from the daemon's own strings):**

| Purpose | Host / path |
|---|---|
| Config fetch | `mask-api.icloud.com` `/v6_2/fetchConfigFile` (version comes from `NSPDefaults`, currently `v6_2`) |
| Config fetch fallback | `gateway.icloud.com/mask-api/` |
| Path probing | `probe.icloud.com`, `netcts.cdn-apple.com`, `pong.icloud.com/probe` |
| Preferred ingress selection | `mask-api.icloud.com/v1/fetchPreferredPath/{CloudFlare,Fastly}` |
| Relay ingress | `mask.icloud.com`, `mask-ic1.icloud.com` |
| Token attestation | `attester.gateway.icloud.com/token-request` |
| Auth tokens | `mask-api.icloud.com/prod/v1/fetchAuthTokens` |
| Relay data plane (from config) | `apple-relay.apple.com`, `apple-relay.akamaized.net`, `apple-relay.cloudflare.com`, `apple-relay.fastly-edge.com`, `apple-native-relay.apple.com`, `apple-carry-relay.{cloudflare,fastly-edge}.com`, `a.tthr.apple.com` |

**Decision flow**

1. `NSPPrivacyProxyLocationMonitor` calls `CLGeocoder reverseGeocodeLocation:` to get the
   `ISOcountryCode`, and builds `currentCountryPlusTimezone`.
2. That becomes the `Client-Region:` header (e.g. `XX-XXX`) sent with the config fetch.
3. **The server ignores it.** Proven by fetching with Clash *off* and every combination of
   `sec-ch-geohash` (`vcfc`, `ucfv`), `Client-Region: XX-XXX`, `True-Client-Ip`,
   `X-Mask-User-Tier: SUBSCRIBER_UNLIMITED` → always `regionId = XX-XXX`. With Clash on
   (Frankfurt egress) → `DE-CET`. Region is pure **server-side source-IP geolocation** at
   city granularity. No client input influences it; it cannot be spoofed by headers.
4. The returned config carries `policyTierMaps`, a list of `NSPPrivacyProxyPolicyTierMap`
   (`{tier, policy}`, both ints). `tier` is the same enum as `UserTier`
   (`0=UNKNOWN, 1=FREE, 2=SUBSCRIBER`).
5. `-[NSPConfiguration configurationSubscriberPoliciesCount]` counts *only* tier‑2 maps.
6. `-[NSPServiceStatusManager reportServiceActiveShouldReport:]` and
   `reportSubscriberUnsupportedRegion:` both bail out unless `_userTier == 2`.

So at tier 2 with **zero** tier‑2 policies the daemon concludes
"Subscriber Unsupported Region" and publishes nothing: agents register, MASQUE connects,
but the default route is never diverted.

## 2. The actual gate (measured with Apple's own parser)

Calling `-[NSPPrivacyProxyConfiguration initWithData:]` from the framework:

| region | tier‑1 conditions | tier‑2 conditions | result |
|---|---|---|---|
| `XX-XXX` (ours, live) | 11 | **0** | `Subscriber Unsupported Region` |
| `ES-CET` (friend, working) | 10 | 16 | Active |
| `DE-CET`, `US-PDT`, `JP-TYO` | 13 | **19** | Active |

The server ships the home region (`XX-XXX`) with an empty tier‑2 subscriber policy. The
region is not country-blocked — the config arrives fine and completely. Two secondary
traps that are *not* the cause: `UserTier` was stuck at `1` (FREE; set to `2` survived),
and plain HTTP header spoofing never works.

## 3. The fix

A byte patch is always rejected — the config is ECDSA-signed
(`SecKeyVerifySignature` → "Configuration Signature failed validation") and the daemon
re-fetches. So install a config that is **genuinely signed** for a working region.

Recipe:

1. Fetch the config from a working egress (here via Clash → DE): the response body *is* the
   signed wrapper (`field 1` = config, `field 2` = signature, `field 3` = certs).
2. Extract those three fields; put `field 1` into `NSPConfiguration/ProxyConfigurationData`
   and `field 2`/`field 3` into `NSPSignatureInfo/{signature,certificates}`.
3. Force `UserTier` and `UserPreferredTier` to `2` (keep `ProxyAccountType = 2`).
4. `defaults import com.apple.networkserviceproxy <file>` and restart:
   `pkill -x networkserviceproxy; launchctl kickstart gui/501/com.apple.networkserviceproxy`

Result in the log:

```
Configuration Signature validated
Setting service status Active, previous service status Subscriber Unsupported Region
```

**Verified working:** Safari now egresses `2001:db8::1`, `colo=LHR`,
instead of the home ISP IP `192.0.2.1`. Mail and Telegram report app status `1`.
`ServiceStatus = 1`.

Note: `curl` still shows the raw ISP IP — Apple only diverts opted-in apps, not every
socket. Use Safari (or Mail) to check.

## 4. Durability

The server re-issues a new ETag on every fetch and the daemon overwrites the injected
config, so the fix is not permanent on its own. Two guards are installed:

- `<install dir>/status.sh` — reads the installed config,
  asks Apple's parser for the tier‑2 policy count, and if it is 0 (or `UserTier != 2`)
  re-imports `good.plist` and restarts the daemon. Idempotent when healthy (does not
  restart).
- `~/Library/LaunchAgents/local.privatrelay.regionguard.plist` — runs the checker at login
  (`RunAtLoad`) and every 600 s.
- `<install dir>/nsp-tiers <file>` — tiny helper that prints the tier‑2 policy count (19 = good,
  0 = broken).

Log: `~/Library/Application Support/PrivateRelayFix/fix.log`

End-to-end regression test passed: after forcing a broken config (`ServiceStatus` dropped
to 6, policies 0), the guard restored it and status returned to `Active` within seconds.

Trade-off: the config server stays **enabled**, so entitlement/policy updates still arrive,
but the region stays pinned to DE until the guard decides the fetched config is healthy
again. If Apple ever ships a non-empty tier‑2 policy for `XX-XXX`, the guard stops firing
and the native configs take over naturally.


## Addendum: why Clash rules alone do not help

The daemon's fetch is created with `prefer no proxy` and `required interface: en7`.
It therefore bypasses both the system proxy and a TUN device, so no Clash rule can
change the region of its own config fetch. Tested with TUN, TUN + `strict-route`,
and the system proxy enabled on the active service — all still yielded the home region
with 0 tier-2 policies. Clash is still how a working payload is *obtained*
(`install.sh --country`).
