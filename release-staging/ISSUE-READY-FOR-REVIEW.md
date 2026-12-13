## Summary

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6 / `ramips/mt7621` / `mipsel_24kc`** (Zyxel Multy M1), in two variants: **agent-only** and **controller + agent**. Revision **r5** adds a diagnostic WSC M1 destination override on top of the r4 opt-in WSC interoperability switches, after r3/r4 hardware testing (r3 fixed the bridge/wired-backhaul blocker found with r2: backhaul now reaches OPERATIONAL and the Huawei UI shows the Zyxel as Agent). Remaining blocker: no WSC M2 is received. Controller-driven Wi-Fi configuration stays **disabled by default**. r2 and r3 were hardware-tested; r5 is not yet validated on hardware.

- **Final commit (built by CI):** `7f7e83370756d738cf822d1b64f580b21599fb81`
- Package revision: `6.0.1-r5`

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
| [Build MT7621 EasyMesh APKs (experimental)](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49118023299) | success |
| [Verify (recipe, MT7621, regression tests, shellcheck)](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49118023245) | success |

## Packages

Artifacts of the build run above (separate per variant; reference dependencies are reference only, do not install over system libraries).

| Package | Compressed | Installed | SHA256 |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r5.apk` | 1,949,198 B | 8,321,127 B | `68aeaf36520b6dfc4e9819e7e1b889b4461b4d301a0b8906011a581e55188002` |
| `prplmesh-mt7621-full-6.0.1-r5.apk` | 3,573,641 B | 14,647,117 B | `d4fd2fd3fbedc5d6530c66f3cc5d9fe61811a47d2df59ae552125aac2e3772d5` |

## Known risks

- No validation of r5 on hardware. On r3 the Huawei UI shows the Zyxel as Agent and 1905.1 topology works, but WSC M2 has not been observed, so autoconfiguration is not working yet.
- The `RELOAD_CONFIG` path (`apply_controller_wifi_config=1`) is untested.
- Whether stock `wpad-mbedtls` honours the `multi_ap=` settings written by the agent is unverified.
- Builds are not bit-reproducible (timestamps).

## Device test plan

1. Install, confirm nothing runs. 2. Set `bridge_iface=br-lan`, `backhaul_wire_iface=wan`, `enabled=1`; confirm no restart loop for several minutes and the Wi-Fi stays up. 3. Confirm the agent appears in the Huawei topology. 4. Confirm SSID/key/channel are unchanged. 5. Check memory/overlay. 6. Reboot, confirm start only when enabled. 7. Exercise removal/rollback. See `docs/mt7621-experimental.md`.
