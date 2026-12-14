## Summary

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6 / `ramips/mt7621` / `mipsel_24kc`** (Zyxel Multy M1), in two variants: **agent-only** and **controller + agent**. Revision **r7** adds passive associated-client metrics, steering safety and capability enforcement on top of r6, which adds nl80211 HAL client discovery, live client tracking and associated-client/channel metrics (gap analysis in `docs/mt7621-nl80211-hal-gap-analysis.md`) on top of r5, which adds a diagnostic WSC M1 destination override on top of the r4 opt-in WSC interoperability switches, after r3/r4 hardware testing (r3 fixed the bridge/wired-backhaul blocker found with r2: backhaul now reaches OPERATIONAL and the Huawei UI shows the Zyxel as Agent). Remaining blocker: no WSC M2 is received. Controller-driven Wi-Fi configuration stays **disabled by default**. r2 and r3 were hardware-tested; r5 is not yet validated on hardware.

- **Final commit (built by CI):** `039891c3f2b4cda0e4e4ea810764a3083af1070f`
- Package revision: `6.0.1-r12`

## Changes in r12

- A beacon request replaced by a repeated one is quarantined like any ended request (late token-0 answers are not matched to the new request).
- An AP that gets a valid beacon answer is removed from the failed-AP set; an AP is never counted as measured and failed at once. Not validated on hardware.

## Changes in r11

- Reported beacon channel is also matched against the center of the block of the real BSS width (client reports class 121 with channel 122 for primary 116 of an 80 MHz BSS); the general check is unchanged.
- Request lifetime 3 s; a repeated request for the same station/BSSID/channel replaces the older one; duplicate valid answers are not counted twice.
- Client capabilities (bandwidth, short GI, VHT/HE streams and MCS) are decoded from hostapd's `STA <mac>` reply; fields it does not carry stay unknown.
- Test replays the real AP2 r10 capture. Not validated on hardware.

## Changes in r10

- Reported channel is matched with the requested primary channel or the center channel of the block named by the report's operating class (hardware: class 128, channel 122 for primary 116).
- A fresh valid 802.11k beacon RCPI of the target counts as its trusted measurement for steering, kept apart from the uplink RSSI; the current AP still needs a trusted uplink value.
- Token-0 reports are rejected for a BSS and channel whose earlier request ended within 10 s; a generic hostapd FAIL no longer means missing 802.11k; request fields are written little-endian on any host.
- Tests replay two raw hardware captures (AP1 token 12, AP2 token 0). Not validated on hardware.

## Changes in r9

- The monitor dropped every `BEACON-RESP-RX`; reports are now paired with an outstanding request (real hostapd dialog token; token 0 only for a unique BSSID/channel match; late/duplicate/unrelated reports rejected) and forwarded to the controller.
- `REQ_BEACON` refused by hostapd or not acknowledged: no pending entry, explicit failure to the controller, no repeat.
- Report decoding fixed (little-endian fields, hexadecimal report mode), request uses the 20 MHz operating class of the primary channel.
- Cross measurements are not requested from agents that cannot measure unassociated clients; `NL80211_SURVEY_INFO_NOISE` log limited.
- Test vectors reproduce the hardware values (tokens, RCPI) in hostapd's format; they are not raw captures. Not validated on hardware.

## Changes in r8

- A failed active RSSI measurement (-127 dBm, packets -1, PHY 0) no longer overwrites valid stored RSSI/PHY; active and passive RSSI are stored separately; RX and TX PHY rates have their own timestamps.
- Automatic steering requires trusted measurements on the current and the target AP (own radio only; no cross-band sibling fallback).
- No re-measurement of APs that reported failure; failed ARP probes are answered; unanswered 802.11k probe is "unconfirmed", not "unsupported"; per-poll debug logs throttled.
- Not validated on hardware.

## Changes in r7

- Associated-client RSSI/PHY rate/traffic from `GET_STATION` (exact MAC, signed range, freshness, units) without an IPv4 address; passive values are never reported as active measurements.
- Clients without a captured association frame: capability report `FAILURE`, unknown BTM/RRM stays unknown; hostapd-reported bits used when available.
- Controller ignores invalid/stale RSSI, blocks automatic steering on invalid data, queries unassociated metrics only from agents advertising them.
- Not validated on hardware.

## Changes in r6

- Existing associated clients are enumerated through hostapd `STA-FIRST`/`STA-NEXT` in the AP and monitor HALs (no new dependency).
- Live `STA_Connected` events carry the BSS BSSID when no association frame was captured (previously the agent dropped such clients).
- Channel utilization, transmit time and noise come from survey deltas; per-station `tx_errors` from `TX_FAILED`.
- Unassociated STA link metrics are no longer advertised on the stock platform (not implemented); NL-socket message downgraded to debug.
- New `tests/test-nl80211-clients.sh` (host unit tests + patched-source assertions). Not validated on hardware.

## Changes in r5

- New UCI option `wsc_controller_mac_override` (empty by default): a **diagnostic experiment, not a confirmed fix**. When set to a valid unicast MAC, only the WSC M1 is sent there; the discovered controller identity is kept separately and all other traffic is unaffected. Zero, broadcast, multicast, this device's own addresses and bad syntax are rejected. No vendor MAC is built in. Both addresses are logged separately.
- Incoming M2 is accepted by WSC authenticator/nonce checks, not by source MAC; authentication is not weakened.
- Motivation (r4 hardware test): the Huawei responder MAC changes when its EasyMesh service is toggled while the topology AL MAC stays constant, and M1 to the responder gets no M2.

## Changes in r4

All options are UCI-selectable, independent and default to the unmodified upstream behaviour (see `docs/mt7621-experimental.md`):

- `wsc_uuid_e_mode=derived`: stable RFC 4122 v5 UUID-E from the AL MAC (same for every radio); default `ff` (upstream).
- `wsc_serial_mode=stable`: hardware serial, else `prplmesh-<AL MAC>`; default `legacy`.
- `multi_ap_profile=1`: Profile 1 compatibility test, with Profile TLVs and controller profile kept consistent; default `2`.
- `wsc_diagnostics=1`: `[interop]` logs for controller discovery, source MAC vs 1905.1 neighbors, profiles and WSC M1/M2 (no secrets).
- The M1 MAC attribute stays the AL MAC; the controller destination is not overridden; controller-driven Wi-Fi configuration stays disabled.
- New regression test `tests/test-wsc-interop.sh`.

## Changes in r3

1. **Bridge vs wired backhaul port separated.** `100-stock-platform.patch` used `backhaul_wire_iface` as the bridge name, so the backhaul manager logged `wire iface ... is not on the bridge` and both fronthaul processes restarted every ~24 s. New patch `140-separate-bridge-and-wired-backhaul.patch` adds an independent `bridge_iface` option (`bpl_cfg_get_bridge_iface`). Agent, controller and `cfg_get_private_bridge_iface()` (used by traffic separation) read it; `backhaul_wire_iface` is only applied to the wired port. The linux/dm backends keep upstream behaviour. Defaults: `bridge_iface=br-lan`, `backhaul_wire_iface=wan`.
2. **Init preflight** refuses to start (logged with tag `prplmesh`) unless `backhaul_wire_iface` is a member of `bridge_iface`.
3. `multi_ap=0` BSSes are treated as plain fronthaul without an ERROR log (`150-quiet-non-multiap-bss-log.patch`).
4. **Regression tests** (run in CI): patched-source assertions, host unit test of the bridge selection helper, init preflight behaviour with a fake sysfs.
5. Docs updated (English primary, Turkish additional), including a migration note for r2 configs.

## Non-blocking observations from the hardware test

- `radio_max_bss=0`: nl80211 HAL never sets it; capability reports fall back to the BSS count. Only limits creating additional BSSes from controller data (off by default). Documented, not changed.
- `Monitor: Couldn't get NL socket`: nl80211 HAL has no event socket; monitor continues. Documented, not changed.
- `Multi AP configuration value is unrecognized 0`: fixed as above.
- Placeholder `ssid`/`key_passphrase`: required by the agent to initialise, not written to hostapd while `apply_controller_wifi_config=0` (not verified on hardware). Replace before any controller mode.

## CI results

| Workflow | Result |
|---|---|
| [Build MT7621 EasyMesh APKs (experimental)](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49181366493) | success |
| [Verify (recipe, MT7621, regression tests, shellcheck)](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49181366469) | success |

## Packages

Artifacts of the build run above (separate per variant; reference dependencies are reference only, do not install over system libraries).

| Package | Compressed | Installed | SHA256 |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r12.apk` | 1,968,581 B | 8,366,471 B | `98f664d385fae10e3281a7f0aa220d1e14ab5329e4f8728cfa511fbb2022ca2d` |
| `prplmesh-mt7621-full-6.0.1-r12.apk` | 3,611,845 B | 14,712,849 B | `e40fd070d9fd0f134a0210706c514db2beb6c5303eae3a566f2a6547eb5d5b5a` |

## Known risks

- No validation of r6 on hardware (r5 onboarding between two Zyxel units worked; Huawei interop still unresolved). On r3 the Huawei UI shows the Zyxel as Agent and 1905.1 topology works, but WSC M2 has not been observed, so autoconfiguration is not working yet.
- The `RELOAD_CONFIG` path (`apply_controller_wifi_config=1`) is untested.
- Whether stock `wpad-mbedtls` honours the `multi_ap=` settings written by the agent is unverified.
- Builds are not bit-reproducible (timestamps).

## Device test plan

1. Install, confirm nothing runs. 2. Set `bridge_iface=br-lan`, `backhaul_wire_iface=wan`, `enabled=1`; confirm no restart loop for several minutes and the Wi-Fi stays up. 3. Confirm the agent appears in the Huawei topology. 4. Confirm SSID/key/channel are unchanged. 5. Check memory/overlay. 6. Reboot, confirm start only when enabled. 7. Exercise removal/rollback. See `docs/mt7621-experimental.md`.
