# PrivateRelayFix

Makes iCloud Private Relay work on macOS when Apple's config server geolocates you
to a region that ships a broken config.

Built and verified on macOS 27.2.1 (26B131), Mac16,6 (arm64e).

---

## TL;DR

```sh
cd ~/Building/PrivateRelayFix
./install.sh                 # install using the bundled payload
./install.sh --direct        # or: connect your VPN, fetch a fresh payload over it
```

Then open Safari. Your egress IP should no longer be your ISP's.

Uninstall with `./uninstall.sh`, which restores the prefs backup taken at install.

---

## The problem

Private Relay is often not blocked at all. The daemon fetches a config fine. What
happens instead:

1. `NSPPrivacyProxyLocationMonitor` reverse-geocodes you and sends `Client-Region`.
   **The server ignores it** — region is pure server-side source-IP geolocation,
   at city granularity. No header spoofing helps.
2. The server returns a config tagged with your city.
3. That config's `policyTierMaps` contains a tier-2 (subscriber) map whose
   `policy` has **zero conditions**.
4. `-[NSPConfiguration configurationSubscriberPoliciesCount]` counts only tier-2
   maps, and both `-[NSPServiceStatusManager reportServiceActiveShouldReport:]`
   and `reportSubscriberUnsupportedRegion:` bail out unless `_userTier == 2`.
5. The daemon therefore concludes **"Subscriber Unsupported Region"**. It still
   registers agents and connects MASQUE, but publishes nothing: no routes, no
   `utun`, no diverted traffic.

Measured with Apple's own parser (`initWithData:` on
`NSPPrivacyProxyConfiguration`):

| region | tier-1 conditions | tier-2 conditions | result |
|---|---|---|---|
| `XX-XXX` (home region, example) | — | **0** | unsupported |
| `ES-CET` (Madrid) | 10 | 16 | Active |
| `DE-CET`, `US-PST`, `JP-TYO` | 13 | **19** | Active |

So the failure is the *payload*, not the account, not the entitlements, and not
the network path. `networking.privacy.subscriber` reports `canUse: true` — the
only client-side gate was `UserTier`, which was stuck at `1` (FREE).

## The fix

The config is ECDSA-signed over its own bytes (`SecKeyVerifySignature`), and the
daemon re-fetches and overwrites anything that fails validation. So a byte patch
alone never sticks — the payload must be **genuinely signed**.

`bin/fetch-remote.sh` does the real work: it fetches the config over a working
egress, then splits the signed wrapper (field 1 = config, field 2 = signature,
field 3 = certificates) and rebuilds the prefs so both the config and
`NSPSignatureInfo` are valid. `UserTier` and `UserPreferredTier` are forced to
`2` with `ProxyAccountType = 2`, which the signature does not cover.

The daemon then logs `Configuration Signature validated` followed by
`Setting service status Active`, and traffic starts diverting.

## Why it needs a guard

The server mints a fresh ETag on every fetch, so it always wins eventually.
`bin/guard.sh` runs at login and every 10 minutes, checks the installed config,
and restores the good one only when it has regressed. It is idempotent — a
healthy install is left alone, so a working tunnel is not bounced.

## Why Clash rules alone are not enough

Tested directly, with TUN on, TUN + `strict-route`, and with the system HTTP/HTTPS
proxy set on the active service. Every time, the daemon's own config fetch still
came back with 0 tier-2 policies.

The reason is in the daemon's own log line for the fetch:

```
quic-connection, ..., prefer no proxy, required interface: en7(28)
```

The fetch is **pinned to the physical interface** and marked `prefer no proxy`,
so it bypasses the system proxy, and it is created against `en7` rather than the
default route, so a TUN `utun` does not carry it either. A rule engine only
influences traffic that actually enters it.

Clash still matters in two places:

- **Fetching the payload.** With the fetch going out through a proxy, the server
  returns the *egress* country's config — that is how a signed `ES-CET`/`DE-CET`
  payload with 19 policies is obtained. `./install.sh --country "Spain Auto"`
  does this.
Clash is not required for that, though: any VPN that carries ordinary traffic
works. Connect it and run `./install.sh --direct`, which does a plain fetch with
no proxy and accepts the result only if it has tier-2 policies.

- **Once the relay is active** it is redundant for relayed apps, though your
  rules still route everything Private Relay does not cover.

An important corollary: because the region follows source IP, picking a nearer
egress matters for latency. Spain (`ES-CET`, 19 policies) is much closer than
Germany.

## Layout

```
bin/common.sh        shared paths and helpers
bin/status.sh        prints tier and tier-2 policy count; exit 0 = healthy
bin/guard.sh         restores the payload when degraded (login + every 10 min)
bin/fetch-remote.sh  fetches and reassembles a freshly signed payload (Clash or your VPN)
bin/nsp-tiers-prebuilt   fallback binary if clang is missing
src/tiercount.m      source for nsp-tiers
payload/good.plist   bundled signed payload (DE-CET, 19 policies)
launchd/             login agent template
```

Installed to `~/Library/Application Support/PrivateRelayFix`, with the agent at
`~/Library/LaunchAgents/local.privatrelay.regionguard.plist`. Log:
`~/Library/Application Support/PrivateRelayFix/fix.log`.

## Usage

```sh
./install.sh                              # bundled payload
./install.sh --fetch                      # refresh directly (via Clash if CLASH_GROUP is set)
./install.sh --country "Spain Auto"       # refresh via Clash from Spain
./install.sh --country "🇪🇸 Spain Auto"    # names are the real group names
./install.sh --direct                     # refresh without Clash, over your own VPN
~/Library/Application Support/PrivateRelayFix/status.sh
./uninstall.sh                            # restore prefs, remove guard
./uninstall.sh --purge                    # ...and delete backups and the log
```

`--country` requires Clash reachable on its unix socket. Set `CLASH_GROUP`
instead of passing a flag if you prefer. `--fetch` uses Clash only when a group
is named that way; otherwise it behaves like `--direct`.

`--direct` needs no Clash: connect your VPN first, and the fetch goes out over
whatever the system routes `curl` through (proxy env vars such as `HTTPS_PROXY`
are honoured). A fetch that comes back with 0 tier-2 policies is rejected and
the existing payload is kept.

## Notes and caveats

- Nothing here needs root. `networkserviceproxy` is a LaunchAgent in `gui/<uid>`
  running as you.
- `curl` will still show your ISP IP — Private Relay only diverts opted-in apps.
  Check with Safari or Mail. That is expected, not a failure.
- The launchd agent is a `StartInterval` timer; if it is unloaded the fix drifts
  back at the next config refresh. Re-run `./install.sh` to reload it.
- A byte-identical copy of `good.plist` will keep working until Apple rotates its
  signing certificate (months). Re-run with `--fetch` to refresh proactively.
- If Apple ever ships non-empty tier-2 policies for your region, the guard stops
  firing and the native config takes over on its own — no need to uninstall.
- Payload configs come from Apple's real config service via a proxy egress, so
  trusting them is trusting Apple.

## Verification

Good state:

```sh
~/Library/Application Support/PrivateRelayFix/status.sh   # tier=2 tier2Policies=19
/usr/bin/log show --last 2m --info --debug | grep -e 'Setting service status' -e 'Signature validated'
```

Expect `Signature validated` and `Setting service status Active`.

Tested on the build machine: install, uninstall, reinstall, `--country` fetch,
guard no-op when healthy, and guard recovery from a forced regression (status
went `tier=1 tier2Policies=0` → guard fired → `tier=2 tier2Policies=19`, daemon
back to Active).

## Troubleshooting

`fetch-remote.sh` says "Clash not reachable" — the unix socket is
`/var/run/clash-verge-service/users/<uid>/verge-mihomo.sock` and only exists while
Clash Verge runs. Pass the group name and make sure Clash is up.

Payload verifies but status stays `Subscriber Unsupported Region` — check
`log show` for `Signature failed validation`; if present the payload was edited
after signing. Re-run with `--fetch`.

Everything reverts after a while — the launchd agent is unloaded. Check
`launchctl print gui/$(id -u)/local.privatrelay.regionguard`, then reinstall.

Status is Active but `curl` shows the ISP IP — expected; Private Relay only
diverts opted-in apps. Test with Safari.

## Reference

Domain and decision-path inventory, plus the full analysis, are in
`FINDINGS.md` in this directory.
