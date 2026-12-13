## Summary

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6 / `ramips/mt7621` / `mipsel_24kc`** (Zyxel Multy M1), in two variants: **agent-only** and **controller + agent**. Revision **r3** fixes the blocker found in the first hardware test of r2. Controller-driven Wi-Fi configuration stays **disabled by default**. Only the first hardware test of r2 has been done; r3 is not yet validated on hardware.

- **Final commit (built by CI):** `37537de2c2e3d9155ed242229e9d9834291c1bd7`
- Package revision: `6.0.1-r3`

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
| [Build MT7621 EasyMesh APKs (experimental)](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49104709809) | success |
| [Verify (recipe, MT7621, regression tests, shellcheck)](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49104758454) | success (later commit, test-only shellcheck fix) |

## Packages

Artifacts of the build run above (separate per variant; reference dependencies are reference only, do not install over system libraries).

| Package | Compressed | Installed | SHA256 |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r3.apk` | 1,945,379 B | 8,307,767 B | `90aabde5ac3567603f0ea394a3bf1a43f1f79fae6a6cbe9119f79cdd95e62f7d` |
| `prplmesh-mt7621-full-6.0.1-r3.apk` | 3,567,161 B | 14,629,681 B | `7e37816e0ede632aa07442fafbbeb3e16411aab734080ac801ee2349606e33cb` |

## Known risks

- No validation of r3 on hardware; no validation against Huawei controller firmware beyond the r2 observation that it shows the Role as Controller.
- The `RELOAD_CONFIG` path (`apply_controller_wifi_config=1`) is untested.
- Whether stock `wpad-mbedtls` honours the `multi_ap=` settings written by the agent is unverified.
- Builds are not bit-reproducible (timestamps).

## Device test plan

1. Install, confirm nothing runs. 2. Set `bridge_iface=br-lan`, `backhaul_wire_iface=wan`, `enabled=1`; confirm no restart loop for several minutes and the Wi-Fi stays up. 3. Confirm the agent appears in the Huawei topology. 4. Confirm SSID/key/channel are unchanged. 5. Check memory/overlay. 6. Reboot, confirm start only when enabled. 7. Exercise removal/rollback. See `docs/mt7621-experimental.md`.
