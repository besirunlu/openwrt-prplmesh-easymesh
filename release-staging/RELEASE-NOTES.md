> **EXPERIMENTAL PRE-RELEASE — not validated on any physical device or against any EasyMesh controller (including Huawei firmware).** A successful build is not evidence of interoperability. No firmware is flashed; everything is installed and removed with `apk`.

Experimental prplMesh 6.0.1 packages for **OpenWrt 25.12.6, `ramips/mt7621`, `mipsel_24kc`** (target device: Zyxel Multy M1), built by GitHub Actions from commit `c8e9466f4d63ca029729e4d21ba72c039ddf9eef` with the official SDK (SHA256 `e4e3f25962ddf3ed55207fed456ecd1d6e55f3482c976b3183a640df6ef0adf0`).

| Package | Contents | Compressed | Installed |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r2.apk` | Agent only, size-optimised | 1,945,191 B | 8,302,822 B |
| `prplmesh-mt7621-full-6.0.1-r2.apk` | Controller + Agent | 3,565,535 B | 14,628,836 B |

```text
092673a5c4be83f07a79bf9db17b683023616d0402cffd429a4e9a1d3a88850e  prplmesh-mt7621-agent-6.0.1-r2.apk
2d129acd155dc50e8be6121a4a4ab826ae845c59b7d07c8b55bc7a9034b52ace  prplmesh-mt7621-full-6.0.1-r2.apk
```

Key points:

- The two packages conflict and cannot be installed together.
- The service is installed **disabled** (`enabled='0'`); the default role is `Multi-AP-Agent`. The controller role must be enabled explicitly (`management_mode`).
- `wpad`, `hostapd` and `wpa_supplicant` are never replaced. Stock hostapd lacks the `UPDATE` command that prplMesh uses; the HAL uses `RELOAD_CONFIG` instead, and **only** when `apply_controller_wifi_config=1` (default `0`: the running Wi-Fi configuration is not rewritten).
- Runtime dependencies (`libopenssl3`, `libstdcpp6`, `libnl-route200`, …) come from the official feed. `libopenssl3` alone is ≈ 4.6 MB installed: check `df -h /overlay` first.
- All 37 ELF files are MIPS32r2, little-endian, musl soft-float; none needs `libatomic`. See `BUILD-INFO-*.txt`.

See `INSTALL.md` for installation, configuration, removal and rollback, known compatibility issues and the hardware test plan.
