> **EXPERIMENTAL PRE-RELEASE — not validated on any physical device or against any EasyMesh controller (including Huawei firmware).** A successful build is not evidence of interoperability. No firmware is flashed; everything is installed and removed with `apk`.

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6, `ramips/mt7621`, `mipsel_24kc`** (target device: Zyxel Multy M1), built by GitHub Actions from commit `9d7be96e65ae59b95e33484cfd83ee8f560793b9` with the official SDK (SHA256 `e4e3f25962ddf3ed55207fed456ecd1d6e55f3482c976b3183a640df6ef0adf0`).

| Package | Contents | Compressed | Installed |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r12.apk` | Agent only, size-optimised | 1,968,581 B | 8,366,471 B |
| `prplmesh-mt7621-full-6.0.1-r12.apk` | Controller + Agent | 3,611,845 B | 14,712,849 B |

```text
98f664d385fae10e3281a7f0aa220d1e14ab5329e4f8728cfa511fbb2022ca2d  prplmesh-mt7621-agent-6.0.1-r12.apk
e40fd070d9fd0f134a0210706c514db2beb6c5303eae3a566f2a6547eb5d5b5a  prplmesh-mt7621-full-6.0.1-r12.apk
```

r12 quarantines replaced beacon requests and keeps measured and failed APs exclusive. r11 also matches the beacon channel against the block of the real BSS width, limits request lifetime to 3 s with replacement of repeated requests, and decodes client capabilities from hostapd's `STA` reply (unknown stays unknown). r10 matches reported channels against the primary channel or the wide-class center channel, counts a fresh 802.11k beacon measurement of the target (kept apart from uplink RSSI) as its trusted steering measurement, rejects token-0 reports that may be late or repeated answers of an ended request, and never takes a generic hostapd FAIL as missing 802.11k. r9 forwards 802.11k beacon reports after strict dialog-token/BSSID/channel matching (they were dropped by the monitor), reports refused or unacknowledged beacon requests as explicit failures instead of timeouts, decodes report fields correctly, and does not request unsupported cross measurements. r8 kept valid RSSI/PHY when an active measurement fails (separate active/passive storage, per-direction PHY age, steering needs trusted data on current and target AP, no repeats after an explicit failure, throttled debug logs). r7 added passive station metrics (no IPv4 needed), safe steering on invalid measurements, unknown-capability handling and unassociated-metric capability enforcement. r6 added existing-client discovery (hostapd `STA-FIRST`/`STA-NEXT`), BSSID on live association events, survey-based channel utilization/transmit/noise, per-station tx errors, and stops advertising unassociated STA link metrics. Not validated on hardware; see `docs/mt7621-nl80211-hal-gap-analysis.md`.

Key points:

- The two packages conflict and cannot be installed together.
- The service is installed **disabled** (`enabled='0'`); the default role is `Multi-AP-Agent`. The controller role must be enabled explicitly (`management_mode`).
- `wpad`, `hostapd` and `wpa_supplicant` are never replaced. Stock hostapd lacks the `UPDATE` command that prplMesh uses; the HAL uses `RELOAD_CONFIG` instead, and **only** when `apply_controller_wifi_config=1` (default `0`: the running Wi-Fi configuration is not rewritten).
- Runtime dependencies (`libopenssl3`, `libstdcpp6`, `libnl-route200`, …) come from the official feed. `libopenssl3` alone is ≈ 4.6 MB installed: check `df -h /overlay` first.
- All 37 ELF files are MIPS32r2, little-endian, musl soft-float; none needs `libatomic`. See `BUILD-INFO-*.txt`.

See `INSTALL.md` for installation, configuration, removal and rollback, known compatibility issues and the hardware test plan.
