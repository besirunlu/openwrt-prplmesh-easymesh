> **EXPERIMENTAL PRE-RELEASE — not validated on any physical device or against any EasyMesh controller (including Huawei firmware).** A successful build is not evidence of interoperability. No firmware is flashed; everything is installed and removed with `apk`.

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6, `ramips/mt7621`, `mipsel_24kc`** (target device: Zyxel Multy M1), built by GitHub Actions from commit `c8e9466f4d63ca029729e4d21ba72c039ddf9eef` with the official SDK (SHA256 `e4e3f25962ddf3ed55207fed456ecd1d6e55f3482c976b3183a640df6ef0adf0`).

| Package | Contents | Compressed | Installed |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r4.apk` | Agent only, size-optimised | 1,947,905 B | 8,302,822 B |
| `prplmesh-mt7621-full-6.0.1-r4.apk` | Controller + Agent | 3,575,943 B | 14,628,836 B |

```text
3f531df2a8b1e0e46829e83fd10595ce0491ac917883a7c1dc67379c117baf96  prplmesh-mt7621-agent-6.0.1-r4.apk
92297c25d5e4f461bde2832a7e7e55bb018a85bafdc8097a1bdf5853f61931be  prplmesh-mt7621-full-6.0.1-r4.apk
```

Key points:

- The two packages conflict and cannot be installed together.
- The service is installed **disabled** (`enabled='0'`); the default role is `Multi-AP-Agent`. The controller role must be enabled explicitly (`management_mode`).
- `wpad`, `hostapd` and `wpa_supplicant` are never replaced. Stock hostapd lacks the `UPDATE` command that prplMesh uses; the HAL uses `RELOAD_CONFIG` instead, and **only** when `apply_controller_wifi_config=1` (default `0`: the running Wi-Fi configuration is not rewritten).
- Runtime dependencies (`libopenssl3`, `libstdcpp6`, `libnl-route200`, …) come from the official feed. `libopenssl3` alone is ≈ 4.6 MB installed: check `df -h /overlay` first.
- All 37 ELF files are MIPS32r2, little-endian, musl soft-float; none needs `libatomic`. See `BUILD-INFO-*.txt`.

See `INSTALL.md` for installation, configuration, removal and rollback, known compatibility issues and the hardware test plan.
