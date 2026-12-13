> **EXPERIMENTAL PRE-RELEASE — not validated on any physical device or against any EasyMesh controller (including Huawei firmware).** A successful build is not evidence of interoperability. No firmware is flashed; everything is installed and removed with `apk`.

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6, `ramips/mt7621`, `mipsel_24kc`** (target device: Zyxel Multy M1), built by GitHub Actions from commit `362085b` (see the issue text for the full SHA) with the official SDK (SHA256 `e4e3f25962ddf3ed55207fed456ecd1d6e55f3482c976b3183a640df6ef0adf0`).

| Package | Contents | Compressed | Installed |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r6.apk` | Agent only, size-optimised | 1,953,695 B | 8,333,451 B |
| `prplmesh-mt7621-full-6.0.1-r6.apk` | Controller + Agent | 3,578,957 B | 14,651,245 B |

```text
81658485df056f90efa4810ddc53b9b6788153e57ac4f4abcc476fd7e5084703  prplmesh-mt7621-agent-6.0.1-r6.apk
b5d0f5a2e79afdfb4fbff78627b97843fe0317115dca5558f59052cf56be9062  prplmesh-mt7621-full-6.0.1-r6.apk
```

r6 adds existing-client discovery (hostapd `STA-FIRST`/`STA-NEXT`), BSSID on live association events, survey-based channel utilization/transmit/noise, per-station tx errors, and stops advertising unassociated STA link metrics. Not validated on hardware; see `docs/mt7621-nl80211-hal-gap-analysis.md`.

Key points:

- The two packages conflict and cannot be installed together.
- The service is installed **disabled** (`enabled='0'`); the default role is `Multi-AP-Agent`. The controller role must be enabled explicitly (`management_mode`).
- `wpad`, `hostapd` and `wpa_supplicant` are never replaced. Stock hostapd lacks the `UPDATE` command that prplMesh uses; the HAL uses `RELOAD_CONFIG` instead, and **only** when `apply_controller_wifi_config=1` (default `0`: the running Wi-Fi configuration is not rewritten).
- Runtime dependencies (`libopenssl3`, `libstdcpp6`, `libnl-route200`, …) come from the official feed. `libopenssl3` alone is ≈ 4.6 MB installed: check `df -h /overlay` first.
- All 37 ELF files are MIPS32r2, little-endian, musl soft-float; none needs `libatomic`. See `BUILD-INFO-*.txt`.

See `INSTALL.md` for installation, configuration, removal and rollback, known compatibility issues and the hardware test plan.
