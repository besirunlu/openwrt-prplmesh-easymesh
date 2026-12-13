## Summary

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6 / `ramips/mt7621` / `mipsel_24kc`** (target: Zyxel Multy M1, MT7621), in two variants: **agent-only** and **controller + agent**. Both build in GitHub Actions on native x86-64 runners from the official SDK. **Nothing has been validated on physical hardware or against any EasyMesh controller (including Huawei firmware).**

- **Final commit:** `c8e9466f4d63ca029729e4d21ba72c039ddf9eef`
- Package revision is `6.0.1-r2`. (The `r4` in this issue title is the requested label, not the APK release number.)
- Commits are layered on top of the existing fork history (`a59b5df`, `dc84631`, `ebdafdc` are untouched).

## Changes

1. **New packages** `prplmesh-mt7621-agent` (`BUILD_CONTROLLER=OFF`) and `prplmesh-mt7621-full`. The original `prplmesh-stock` recipe is not modified, so the existing aarch64 recipe checks keep passing.
2. **Safe defaults:** installed with `enabled='0'`; default `management_mode='Multi-AP-Agent'`, so the controller role must be enabled explicitly. `wpad`/`hostapd`/`wpa_supplicant` are never replaced or depended on.
3. **init script:** the preflight now reads `mandatory_interfaces` from UCI instead of hard-coding `wl0-ap0`/`wl1-ap0` sockets. Behaviour was exercised with stubs: disabled → no process registered; missing socket / missing controller binary / invalid mode → refuses to start.
4. **Stock hostapd `UPDATE` incompatibility:** stock hostapd has no `UPDATE` control command (prplOS extension). New `130-stock-hostapd-reload-config.patch` uses `RELOAD_CONFIG` (re-reads netifd's `/var/run/hostapd-phyN.conf`) and is **opt-in** via `apply_controller_wifi_config` (default `0`: controller BSS/channel settings are not applied and the running Wi-Fi is untouched). All changes stay in `/var/run`, so `wifi reload` restores the UCI-defined state.
5. **Agent-only size optimisation:** `-Os` (upstream CMake forces `-O2`), `-ffunction-sections -fdata-sections`, `--gc-sections --as-needed`. Compressed 2,498,309 → 1,945,475 B (−22 %), installed 10,902,147 → 8,302,822 B (−24 %). The full variant keeps upstream flags. (An earlier attempt to add the OpenWrt target flags via `TARGET_CXXFLAGS` gave no measurable gain and was dropped.)
6. **Build/CI:** `scripts/build-mt7621.sh` (both packages; keeps the earlier `PRPLMESH_HOST_PYTHON` and Lua workarounds), `scripts/collect-mt7621.sh` (sizes, SHA256, ELF/NEEDED checks), `tests/verify-mt7621.sh`, updated `build-mt7621.yml` (separate artifact per variant + reference dependencies + logs) and `verify.yml`.
7. **Pre-existing breakage fixed:** `SOURCE-SHA256SUMS.txt` was stale after the earlier Makefile edit, which made `tests/verify-recipe.sh` fail on the fork; refreshed in a separate commit.
8. **Docs (English primary, Turkish additional):** [`docs/mt7621-experimental.md`](https://github.com/besirunlu/openwrt-prplmesh-easymesh/blob/c8e9466f4d63ca029729e4d21ba72c039ddf9eef/docs/mt7621-experimental.md) (install, configuration, removal, rollback, known issues, test plan) and [`docs/mt7621-experimental.tr.md`](https://github.com/besirunlu/openwrt-prplmesh-easymesh/blob/c8e9466f4d63ca029729e4d21ba72c039ddf9eef/docs/mt7621-experimental.tr.md).

## CI results (commit `c8e9466`)

| Workflow | Result |
|---|---|
| [Build MT7621 EasyMesh APKs (experimental)](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49067068112) | success |
| [Verify Revision 1 recipe](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49067068030) | success (includes `tests/verify-mt7621.sh`, `shellcheck`, `git diff --check`) |

Local from-scratch build with the same script was also successful; installed sizes are byte-identical to CI (compressed sizes differ by a few hundred bytes because of timestamps, so builds are not bit-reproducible).

## Packages

Artifacts of the [build run](https://github.com/besirunlu/openwrt-prplmesh-easymesh/actions/runs/49067068112) (retained until 2026-12-27):

- `experimental-prplmesh-mt7621-agent-only-mipsel_24kc-openwrt-25.12.6`
- `experimental-prplmesh-mt7621-controller-agent-mipsel_24kc-openwrt-25.12.6`
- `reference-dependencies-mipsel_24kc-openwrt-25.12.6` (reference only; do **not** install over system libraries)
- `mt7621-build-logs`

| Package | Compressed | Installed | SHA256 (CI build) |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r2.apk` | 1,945,191 B | 8,302,822 B | `092673a5c4be83f07a79bf9db17b683023616d0402cffd429a4e9a1d3a88850e` |
| `prplmesh-mt7621-full-6.0.1-r2.apk` | 3,565,535 B | 14,628,836 B | `2d129acd155dc50e8be6121a4a4ab826ae845c59b7d07c8b55bc7a9034b52ace` |

All 37 ELF files are MIPS32r2, 32-bit little-endian, musl soft-float; none has unresolved `__atomic`/`__sync` symbols or needs `libatomic`.

**Not done:** the experimental **GitHub pre-release** was *not* published. The API refused release creation for this session (HTTP 403, "not permitted for this session type"), and I did not work around it. Prepared notes and assets (APKs, `SHA256SUMS`, `BUILD-INFO-*.txt`, `INSTALL.md`) can be published manually from the artifacts above.

## Known risks

- **No hardware or controller validation.** Huawei HG8245X6-10 compatibility with a prplMesh agent (IEEE 1905.1 / Multi-AP, AP-autoconfiguration WSC/M2) is unknown.
- **Storage:** agent-only installs ≈ 8.3 MB plus missing dependencies; `libopenssl3` alone is ≈ 4.6 MB installed and probably absent on a `wpad-mbedtls` device. Against ≈ 17.6 MB free overlay this is tight and must be checked before installing.
- **RAM was not measured** (no target hardware). Only static sizes are known.
- **`-Os` build (agent-only)** changes code generation relative to the upstream-tested `-O2`; it is untested at runtime and the full variant does not use it, so behaviour differences between variants are possible.
- **`RELOAD_CONFIG` path** (only with `apply_controller_wifi_config=1`) is untested: BSS restarts, client drops, races with netifd.
- **Default mode:** the agent may report configuration success to the controller although the controller's BSS/channel request was intentionally not applied.
- **Interface names** (`phy0-ap0`, `phy1-ap0`, `default_radio0/1`) are assumed from the MT7915E layout and must be verified on the device.
- Whether stock `wpad-mbedtls` honours the `multi_ap=` BSS options the agent writes is unverified.
- Packages are not bit-reproducible; hashes come from the CI run.

## Device test plan

1. After `apk add`, confirm no prplMesh process is running.
2. Start with `enabled=1`; check `logread` for hostapd-socket, nl80211 and ubus errors; confirm Wi-Fi stays up.
3. On the Huawei controller, confirm the agent appears in the 1905.1 topology with an Ethernet link.
4. With `apply_controller_wifi_config=0`, confirm SSID, key and channel do not change.
5. Optionally with `=1`, check whether controller settings are applied and that `wifi reload` restores the previous state.
6. Measure RAM (`free`, `top`), overlay use (`df -h /overlay`) and CPU for agent-only vs. full.
7. After reboot, confirm the service starts only when `enabled=1`.
8. Exercise removal and rollback (`apk del`, restore `/etc/config/wireless` and `network` backups).

## Review requested

- Correctness of `130-stock-hostapd-reload-config.patch` and the opt-in gating (including the `set_channel` early-return that avoids PPM-1928).
- `-Os` / section-GC build changes in `package/prplmesh-mt7621-agent/Makefile`.
- Whether the new packages should be upstreamed as separate recipes or folded into `prplmesh-stock`.
