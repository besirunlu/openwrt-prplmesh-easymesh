# Experimental prplMesh APKs for MT7621 (Zyxel Multy M1)

[Türkçe](mt7621-experimental.tr.md)

> **EXPERIMENTAL.** These packages have not been validated on any physical
> device or against any EasyMesh controller (including Huawei firmware). A
> successful build is not evidence of interoperability. Nothing here requires
> flashing firmware; every step below is reversible with `apk`.

Target: `ramips/mt7621`, `mipsel_24kc`, OpenWrt 25.12.6 (Linux 6.12, musl, APK).
The original `prplmesh-stock` recipe (aarch64 targets) is left untouched.

## Two variants

| Package | Contents | Compressed | Installed |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r12.apk` | Agent only (`BUILD_CONTROLLER=OFF`), size-optimised | ≈ 1.95 MB | ≈ 8.30 MB |
| `prplmesh-mt7621-full-6.0.1-r12.apk` | Controller + Agent | ≈ 3.56 MB | ≈ 14.63 MB |

The authoritative SHA256 values, sizes and ELF checks are published with each
CI build (`SHA256SUMS`, `BUILD-INFO.txt`) and in the pre-release notes.

The two packages install the same paths and therefore cannot be installed
together (`apk` rejects the `prplmesh-runtime` conflict).

**Storage warning.** The agent-only package installs ≈ 8.3 MB, plus any
dependencies that are not yet present (notably `libopenssl3`, ≈ 4.6 MB
installed, `libstdcpp6`, `libnl-route200`). A device running `wpad-mbedtls`
probably does not have OpenSSL installed. With roughly 17.6 MB of free overlay
this is **tight**; check `df -h /overlay` and
`apk info -e libopenssl3 libstdcpp6 libnl-route200` before installing.

### Size optimisation (agent-only)

Compared with the first build of the same package, the agent-only variant is
built with `-Os` instead of upstream's forced `-O2`, with
`-ffunction-sections -fdata-sections` and `-Wl,--gc-sections --as-needed`:
compressed 2.50 MB → 1.95 MB (−22 %), installed 10.9 MB → 8.3 MB (−24 %). The
Controller + Agent variant keeps the upstream flags. RAM usage was not
measured (see the test plan). `-Os` changes code generation; it is covered by
the same hardware test plan.

## The `UPDATE` hostapd command and the Wi-Fi configuration

prplMesh's nl80211 HAL applies controller-provided BSS/channel settings by
rewriting the hostapd configuration file and sending hostapd an `UPDATE `
command. Stock OpenWrt hostapd has no such command (`UNKNOWN COMMAND`), so the
change cannot be applied and the rewritten file would diverge from the running
hostapd.

This is handled in the HAL, without touching the `wpad` package
(`patches/130-stock-hostapd-reload-config.patch`):

- The stock equivalent, `RELOAD_CONFIG`, re-reads the file netifd generated
  (`/var/run/hostapd-phyN.conf`) and is used instead of `UPDATE `.
- **Disabled by default.** With `prplmesh.config.apply_controller_wifi_config=0`
  the agent does **not** apply controller BSS/channel settings (it logs a
  warning) and leaves the running Wi-Fi untouched.
- With `=1`, the controller's SSID/key/channel settings are applied to the
  running radios (a BSS may restart briefly). The service must be restarted
  after changing the option.
- All changes are confined to `/var/run`; `wifi reload` or a reboot regenerates
  the configuration from UCI and restores the previous state.

This behaviour is **not validated on hardware**.

## Install (per device)

1. Take backups and gather information:

   ```sh
   sysupgrade -b /tmp/pre-prplmesh-backup.tar.gz   # copy it off the device
   cp /etc/config/wireless /etc/config/wireless.pre-prplmesh
   cp /etc/config/network  /etc/config/network.pre-prplmesh
   df -h /overlay
   ls -l /var/run/hostapd/
   ubus list 'hostapd.*'
   uci show wireless | grep -E "=wifi-(device|iface)|\.device=|\.mode="
   ```

2. Copy and install (dependencies come from the official feed if the device
   has Internet access):

   ```sh
   scp -O prplmesh-mt7621-agent-6.0.1-r12.apk root@<AP-IP>:/tmp/
   sha256sum /tmp/prplmesh-mt7621-agent-6.0.1-r12.apk   # compare with SHA256SUMS
   apk update
   apk add --allow-untrusted /tmp/prplmesh-mt7621-agent-6.0.1-r12.apk
   ```

   Installation does **not** start the service: with `enabled='0'` the init
   script registers no process. `wpad`, `hostapd` and `wpa_supplicant` are never
   replaced.

3. Adjust interface names to your device. Defaults are `phy0-ap0` / `phy1-ap0`
   and `default_radio0` / `default_radio1`; compare with step 1 and change if
   needed:

   ```sh
   uci set prplmesh.config.mandatory_interfaces='phy0-ap0,phy1-ap0'
   uci set prplmesh.radio0.hostap_iface='phy0-ap0'
   uci set prplmesh.radio0.hostap_iface_steer_vaps='phy0-ap0'
   uci set prplmesh.radio0.wireless_section='default_radio0'
   uci set prplmesh.radio0.wireless_device='radio0'
   uci set prplmesh.radio1.hostap_iface='phy1-ap0'
   uci set prplmesh.radio1.hostap_iface_steer_vaps='phy1-ap0'
   uci set prplmesh.radio1.wireless_section='default_radio1'
   uci set prplmesh.radio1.wireless_device='radio1'
   uci set prplmesh.config.bridge_iface='br-lan'
   uci set prplmesh.config.backhaul_wire_iface='wan'
   uci commit prplmesh
   ```

### Bridge versus wired backhaul port (changed in r3)

These are two independent options:

| Option | Meaning | Zyxel Multy M1 |
|---|---|---|
| `bridge_iface` | The Linux bridge that carries the mesh | `br-lan` |
| `backhaul_wire_iface` | The physical wired backhaul port; it **must be a member port** of `bridge_iface` | `wan` (DSA port enslaved to `br-lan`) |

Revision r2 reused `backhaul_wire_iface` as the bridge name, so both fronthaul
processes logged `wire iface br-lan is not on the bridge` and restarted every
~24 s. In r3 the init script refuses to start (message in `logread`, tag
`prplmesh`) if the wired port is empty, equals the bridge, or is not listed in
`/sys/class/net/<bridge>/brif/`. Configurations written for r2 must be
updated: set `bridge_iface` to the bridge and `backhaul_wire_iface` to a real
member port (check with `ls /sys/class/net/br-lan/brif/`). Upstream behaviour
is unchanged when `bridge_iface` is not set: the bridge from the agent
configuration file is used.

## Interoperability experiments (r4)

The first r3 hardware test reached an operational backhaul and a stable 1905.1
topology, but the controller never answered the WSC M1 messages (no M2). To
isolate the cause without rebuilding, the following UCI options in
`/etc/config/prplmesh` are independent of each other. **Every default keeps the
unmodified upstream behaviour.** Change one option at a time, then
`/etc/init.d/prplmesh restart`.

| Option | Values (default first) | Effect |
|---|---|---|
| `wsc_uuid_e_mode` | `ff`, `derived` | UUID-E in WSC M1. `ff` is upstream (all 0xFF). `derived` is an RFC 4122 version 5 UUID: SHA-1 over a fixed namespace and the AL MAC (the construction hostapd uses for WPS). Stable across reboots; identical for both radios. |
| `wsc_serial_mode` | `legacy`, `stable` | Serial number in WSC M1 and the Device Inventory TLV. `legacy` is the previous behaviour. `stable` uses the hardware serial number from the device tree when present, otherwise the documented synthetic identifier `prplmesh-<AL MAC as 12 lower-case hex digits>`. |
| `multi_ap_profile` | `2`, `1`, `3` | Profile the agent presents. With `1` the agent omits the Profile TLV in AP-Autoconfiguration Search and Topology Response and caps the controller profile at 1, so no Profile 2 TLVs (Profile-2 AP Capability, AP Radio Advanced Capabilities) are sent in M1. Advertised profile and transmitted TLVs stay consistent. |
| `wsc_diagnostics` | `0`, `1` | Logs `[interop]` lines to `logread`: the AP-Autoconfiguration Response source MAC, its relation to the 1905.1 neighbors learned from Topology Discovery (equal to a neighbor AL MAC, equal to a neighbor transmitting interface MAC, or neither), profiles on both sides, the M1 destination, AL MAC, UUID-E, serial and whether Profile 2 TLVs are included, received WSC messages (source, destination) and M2 timeouts. Nonces, public keys and credentials are never logged. |
| `wsc_controller_mac_override` | empty, or a unicast MAC | **Diagnostic experiment, not a confirmed fix.** Empty (default): the WSC M1 goes to the discovered AP-Autoconfiguration responder. When set to a valid address, only the WSC M1 is sent there instead. Rejected (logged at ERROR, the discovered controller is used): wrong syntax (exactly `xx:xx:xx:xx:xx:xx`), all-zero, broadcast, multicast and any address of this device (bridge/AL MAC, wired port, radio, BSSID). No address is built in. |

Notes:

- The WSC M1 MAC Address attribute stays the AL MAC (EasyMesh specification
  section 7.1, as read by the maintainers). It is not configurable.
- The controller destination is the Ethernet source address of the
  AP-Autoconfiguration Response, as upstream. It is **not** overridden and no
  controller address is hard-coded. The `[interop]` lines show whether that
  address equals a neighbor's AL MAC or a neighbor's transmitting interface
  MAC; they do not assume two different MAC addresses belong to the same device.
  If the response source matches no neighbor, the controller may be answering
  from an address that is not its AL MAC, and replies may not return to the
  agent; this is a hypothesis to confirm from the log and a packet capture.
- Controller-driven Wi-Fi configuration remains disabled by default
  (`apply_controller_wifi_config=0`). A missing M2 is reported as a timeout,
  never as successful onboarding.

The r4 hardware test showed the controller's responder MAC changing when the
Huawei EasyMesh service is toggled (responder `F2:92:…`, later `06:10:…`, while
the topology AL MAC stayed the same) and M1 messages sent to the responder
never being answered. `wsc_controller_mac_override` lets you send the M1 to a
different address, for example the topology AL MAC, to test whether the
responder address is the problem. Behaviour of the override:

- The discovered controller identity (`controller_info.bridge_mac`) is kept
  separately and is **not** changed. All other controller-bound traffic
  (capability reports, topology and so on) still uses the discovered address;
  nothing else is redirected automatically.
- The log shows both addresses: with the override active an INFO line
  `wsc_controller_mac_override active: WSC M1 ... goes to <override> instead of
  the discovered controller <discovered>`; with `wsc_diagnostics=1` the M1 line
  has `discovered_controller=` and `wsc_m1_dst=` separately.
- Incoming WSC messages are not filtered by source MAC: the agent accepts an
  M2 only if the WSC authenticator and nonces verify, so a response from the
  override address, the discovered address or any other address is processed
  identically and WSC authentication is not weakened. With
  `wsc_diagnostics=1` the log states whether the source equals the discovered
  controller or the override.
- AP-Autoconfiguration Renew messages are still matched against the
  discovered controller identity and are ignored if they come from another AL
  MAC.
- Controller-driven Wi-Fi configuration remains disabled by default, and an
  M2 that never arrives is never reported as successful onboarding.

Suggested sequence on the device (restart between steps, capture with
`wsc_diagnostics=1`): baseline; `wsc_uuid_e_mode=derived`; add
`wsc_serial_mode=stable`; set `multi_ap_profile=1` (alone, from the baseline).

## Run, and the controller role

The role is selected with `management_mode`; the controller role is **not**
enabled by default:

| Value | Meaning |
|---|---|
| `Multi-AP-Agent` (default) | Join an external controller (e.g. Huawei) as an agent |
| `Multi-AP-Controller` | Controller only (`-full` package only) |
| `Multi-AP-Controller-and-Agent` | Both (`-full` package only) |

```sh
uci set prplmesh.config.management_mode='Multi-AP-Agent'
uci set prplmesh.config.enabled='1'
uci commit prplmesh
/etc/init.d/prplmesh start
logread -e prplmesh; ps w | grep -E '[i]eee1905|[b]eerocks'
```

If the preflight check fails (missing hostapd socket or binary, invalid mode)
the service does **not** start and the reason is written to `logread`.

## Remove and roll back

```sh
/etc/init.d/prplmesh stop
uci set prplmesh.config.enabled='0'; uci commit prplmesh
wifi reload                          # regenerate hostapd configuration from UCI
apk del prplmesh-mt7621-agent        # or prplmesh-mt7621-full
rm -rf /opt/prplmesh /etc/prplmesh /etc/config/prplmesh   # optional: leftover settings
```

If Wi-Fi or networking misbehaves:

```sh
cp /etc/config/wireless.pre-prplmesh /etc/config/wireless
cp /etc/config/network.pre-prplmesh  /etc/config/network
/etc/init.d/network restart && wifi
```

As a last resort restore the backup with
`sysupgrade -r /tmp/pre-prplmesh-backup.tar.gz` (this restores configuration;
it does not write firmware).

## Known compatibility issues and unverified items

- **No device validation:** never run on a Zyxel Multy M1.
- **Huawei interoperability unknown:** whether the Huawei HG8245X6-10 firmware,
  acting as controller, works with a prplMesh agent (IEEE 1905.1 / Multi-AP
  profile, AP-autoconfiguration WSC/M2) is not verified.
- **Radio/interface names** (`phy0-ap0`, `phy1-ap0`) are assumed from the
  MT7915E layout and must be checked on the device.
- **The `RELOAD_CONFIG` path** (only with `apply_controller_wifi_config=1`) is
  untested: BSS restarts, client drops or races with netifd are possible. In
  the default mode the agent may report success to the controller although the
  controller's BSS/channel request was intentionally not applied.
- **Multi-AP hostapd options:** whether the stock `wpad-mbedtls` build supports
  the `multi_ap=` BSS settings the agent writes is unverified.
- **MIPS compatibility:** all ELF files were verified as MIPS32r2, little-endian,
  o32, musl soft-float (`BUILD-INFO.txt`). No binary has unresolved
  `__atomic`/`__sync` symbols or needs `libatomic`. Runtime alignment and atomic
  behaviour have not been exercised on hardware.
- **Placeholder credentials:** `ssid`, `mode_enabled` and `key_passphrase` in
  `/etc/config/prplmesh` are required by the agent to initialise but are *not*
  written to hostapd while `apply_controller_wifi_config=0`; the placeholders
  are inert in agent mode. Replace them before using a controller mode.
- **Benign log lines on the nl80211 HAL** (observed on hardware, r2):
  - `radio_max_bss=0`: the nl80211 HAL never fills this capability; the
    capability report falls back to the BSSes actually present. It only limits
    creating *additional* BSSes from controller data (disabled by default).
  - `Monitor: Couldn't get NL socket`: the nl80211 HAL has no event socket;
    the monitor continues without it (a debug message since r6).
  - `Multi AP configuration value is unrecognized 0`: a plain BSS (`multi_ap=0`)
    was logged as an error; r3 treats it as a normal fronthaul BSS (debug log).
- **Client discovery and metrics (r6, not validated on hardware):** the agent now
  enumerates already associated stations through the hostapd control interface
  and reports live associations with the BSSID of the BSS. Unassociated-client
  measurements are not implemented and are no longer advertised. See
  [nl80211 HAL gap analysis](mt7621-nl80211-hal-gap-analysis.md) for the gap
  matrix and the open risks.
- **Passive station metrics and steering safety (r7, not validated on hardware):** the
  RSSI, PHY rates and traffic of associated clients come from `NL80211_CMD_GET_STATION`
  and no longer need an IPv4 address; invalid or stale values are never used for steering;
  clients without an association frame are registered with unknown (not unsupported)
  capabilities; unassociated measurement requests go only to agents that advertise the
  capability. See the "r7" section of the
  [nl80211 HAL gap analysis](mt7621-nl80211-hal-gap-analysis.md).
- **Measurement separation and validity (r8, not validated on hardware):** a failed
  active RSSI measurement (`rx_rssi=-127`, `rx_packets=-1`, PHY rate 0) no longer
  overwrites valid stored values; active and passive RSSI are stored separately (the
  newer trusted one is used) and the uplink RCPI of Associated STA Link Metrics is kept
  as the passive RSSI of the serving radio; PHY rates are only updated from reports with
  a valid RSSI and a non-zero rate; automatic steering requires trusted measurements on
  the current **and** the target AP (and a fresh non-zero PHY rate for PHY-based
  decisions); an AP that explicitly reported a failed measurement is not re-measured; an
  unanswered 802.11k probe is reported as "unconfirmed", not "unsupported"; a failed ARP
  probe is answered towards the controller instead of timing out; repeated per-poll HAL
  and ARP debug messages are limited to one per minute and key. See the "r8" section of the
  [nl80211 HAL gap analysis](mt7621-nl80211-hal-gap-analysis.md).
- **802.11k beacon measurements and central roaming (r9/r10/r11, not validated on hardware):** the
  monitor dropped every `BEACON-RESP-RX` (the handler returned before using it), so the
  controller always timed out although the HAL parsed the report. r9 forwards the report after
  pairing it strictly with an outstanding request: hostapd's real dialog token is read from the
  `REQ_BEACON` reply (it was hard-coded to 0), a non-zero token must be one that was handed out,
  token 0 (sent by some clients) is accepted only if exactly one request of that station
  matches the reported BSSID and channel, and late, duplicate or unrelated reports are
  rejected. A `REQ_BEACON` that hostapd refuses, or whose frame is not acknowledged, creates no
  pending entry and is reported to the controller as an explicit failure that is not repeated;
  a generic hostapd `FAIL` has several possible causes and is never taken as proof that the
  client lacks 802.11k (the capability stays unconfirmed). The reported channel is compared with
  the requested primary channel, or with the center channel of its block for the wide operating
  class named in the report (class 128, channel 122 for primary channel 116), and a token-0
  report is not accepted for a BSS and channel for which an earlier request ended within the last
  10 s (it may be that request's late or repeated answer). A successful beacon measurement (the
  downlink RCPI seen by the client) is kept apart from the uplink RSSI and counts as the
  trusted target measurement of the steering decision on its own validity and age.
  r11: the reported channel is also matched against the center of the block of the real width of
  the requested BSS (known from the radio's operating class), because clients report a 20 MHz
  class with the center channel of an 80 MHz BSS (class 121, channel 122 for primary 116); the
  general check is unchanged. A request lives 3 s and a repeated request for the same
  station/BSSID/channel replaces the older one; duplicate valid answers are not counted twice. r12: a replaced request is quarantined like an ended one, and an AP with a valid answer is removed from the failed-AP set.
  Client capabilities (bandwidth, short GI, VHT/HE streams and MCS) are decoded from hostapd's
  `STA <mac>` reply; fields the reply does not carry (HT MCS set, rates) stay unknown.
  Report fields are decoded as little-endian octets (parent TSF was not byte-swapped), the report
  mode is hexadecimal, and the operating class of the request is the 20 MHz class of the primary
  channel instead of the 80 MHz class of the BSS. Cross measurements are only requested from
  agents that advertise unassociated measurements (none of the stock agents do) and are never
  invented; the `NL80211_SURVEY_INFO_NOISE` message is limited to once per minute. Steering still
  requires trusted measurements on the current and the target AP (r8). See the "r9" section of the
  [nl80211 HAL gap analysis](mt7621-nl80211-hal-gap-analysis.md).
- **Dependency APKs** (the `reference-dependencies-*` artifact) are for
  reference only; do not install them over system libraries.

## Test plan on physical devices

1. After `apk add`, confirm no prplMesh process is running.
2. Start with `enabled=1`; confirm there are no hostapd socket, nl80211 or ubus
   errors in `logread` and that Wi-Fi stays up without interruption.
3. On the Huawei controller, confirm the agent appears in the 1905.1 topology
   with an Ethernet connection.
4. With `apply_controller_wifi_config=0`, confirm SSID, key and channel do not
   change.
5. (Optional) With `=1`, check whether the controller's settings are applied and
   that `wifi reload` restores the previous state.
6. Measure memory, overlay usage and CPU load with `free`, `df -h /overlay` and
   `top` (agent-only vs. full).
7. After a reboot, confirm the service starts only when `enabled=1`.
8. Exercise the removal and rollback procedure.
9. (r6) Client discovery: with clients connected before starting the agent,
   confirm the controller topology shows them (`tlvAssociatedClients`), that the
   agent log has `Existing client ... found` once per client, and that a client
   joining or leaving later appears and disappears. Compare per-client RSSI and
   bitrate with `iw dev <if> station dump`. Confirm AP Metrics channel
   utilization is no longer always zero.

10. (r7) Clients without IPv4 on the AP: compare `iw dev <if> station get <mac>`
    (signal, tx/rx bitrate, byte counters) with the agent log line
    `STA <mac> on <if>: signal_valid=...`; confirm the controller no longer logs
    `rx_rssi=-127` for connected clients that were recently active, that
    `Failed to parse Association Request frame` is gone, that Optimal Path does not steer
    when the log says `not steering ...: no valid current measurement`, and that an r7
    controller sends no unassociated-client queries to an r7 agent.
11. (r8) With a client whose RSSI/PHY were valid, trigger an active measurement that fails
    (for example a client that does not answer ARP): the controller log must show
    `failed RSSI measurement ... ignored, stored measurements kept` and
    `optimal_path_task` must still report the earlier PHY rate (not 0). Check
    `not steering ...: no trusted measurement (current ... target ...)` when one AP has no
    valid measurement, and that Ethernet-backhaul topologies log
    `no usable measurement ... not repeating` once instead of repeating requests.
12. (r9) With a client that supports 802.11k: the agent log must show
    `beacon request pending: sta=... token=N`, then `Sending beacon measurement response ...
    (token N, rcpi ...)` and the controller log `beacon measurement response on bssid ... is
    valid!`; a client for which hostapd answers FAIL must give `was refused, not pending` and
    `no 802.11k measurement ... not repeating` instead of a timeout (the client is not marked as
    unsupported). A report with an unknown
    token or BSSID is logged as `Ignoring beacon report ...: <reason>`.
