# nl80211 HAL gap analysis for stock OpenWrt (MT7621 / MT7915E), r6 and r7

Scope: the prplMesh 6.0.1 `nl80211` HAL (`common/beerocks/bwl/nl80211/`) running on
stock OpenWrt 25.12 (`wpad-mbedtls` hostapd, `mt76`). The analysis is by source
reading and was triggered by the r5 hardware test, in which both agents reached
`STATE_OPERATIONAL` but the controller never learned about the 11 clients that
`iw` showed (`tlvAssociatedClients not present`), and channel utilization and link
metrics were always zero.

Nothing below has been validated on hardware. "Implemented" means the code path
exists and is covered by host-side tests/compilation, not that it was observed on
a device.

## How the HAL gets its data

* **Commands and events** use the hostapd control socket of every BSS
  (`wpa_ctrl`). There is no netlink *event* socket in this HAL.
* **Statistics** use `NL80211_CMD_GET_STATION`, `NL80211_CMD_GET_SURVEY` and
  `/sys` interface counters through `nl80211_client`.
* Other HALs: `dwpal` (Intel/MaxLinear) and `whm` (Prpl WiFi Hardware Manager,
  ubus) rely on vendor drivers/daemons; `dummy` only simulates. Only dwpal has a
  usable reference for client enumeration, which uses hostapd's own
  `STA-FIRST`/`STA-NEXT` commands. The stock hostapd supports the same commands,
  so no new dependency is needed.

## Gap matrix

Legend: **Implemented**, **Partial**, **Missing**, **HW** = depends on the
driver/hardware and cannot be decided from source.

| # | Area | State before r6 | State in r6 | Notes |
|---|------|-----------------|-------------|-------|
| 1 | Existing associated clients at start / after reconfiguration | Missing (`generate_connected_clients_events` stub in AP and monitor HAL) | **Implemented** (hostapd `STA-FIRST`/`STA-NEXT` per BSS, resumable, deadline-limited, only `[ASSOC]` stations) | Reported without association frame; capabilities are not invented. Needs hardware confirmation. |
| 2a | Live association events | Partial: `AP-STA-CONNECTED` handled, but BSSID stayed zero unless an association frame was captured (stock hostapd does not emit `AP-MGMT-FRAME-RECEIVED`) so the agent dropped the client ("Radio containing bssid ... not found") | **Implemented**: BSSID defaults to the BSS the event came from | Probable cause of missing live tracking; to be confirmed on hardware. |
| 2b | Live disassociation events | Implemented (`AP-STA-DISCONNECTED`) | unchanged | |
| 2c | Multi-BSS | Implemented per `vap_id` | enumeration covers every BSS in `available_vaps` | |
| 3 | Associated-client RSSI, bitrate, traffic | Partial: `GET_STATION` code existed, but the monitor never had stations because no client was ever reported (item 1/2a). `tx_errors` not filled; SNR unsupported | **Implemented** for RSSI, bitrates, bytes/packets, retries, `tx_errors` (`TX_FAILED`) | SNR stays unsupported (no source; not fabricated). `GET_STATION` with a MAC filter must be checked on mt76 (see risks). HW |
| 4 | "Couldn't get NL socket" | Benign but logged as ERROR | Downgraded to DEBUG with explanation (stock platform only) | The nl80211 HAL never provides an event socket; events arrive over hostapd sockets. |
| 5 | Unassociated-client measurements | Missing (`sta_unassoc_rssi_measurement`, `send_unassoc_sta_link_metric_query` stubs) although the capability was advertised | **Missing**, capability now **not advertised** on the stock platform | mt76/MT7915 has no standard nl80211 interface for off-channel per-MAC RSSI; would need vendor/debugfs support. HW |
| 6a | Channel utilization | Missing (never filled, always 0) | **Implemented** from survey busy/on time of the channel in use (delta between polls) | Value depends on the driver reporting survey times (`NL80211_SURVEY_INFO_TIME*`). HW |
| 6b | Transmit time / noise | Missing | **Implemented** (tx time delta; noise only when the survey reports a nonzero value) | `receive_self` is left 0 (not derivable). HW |
| 6c | Ethernet link metrics | Not investigated in detail | Not changed | Uses interface counters; to be reviewed in a later round. |
| 7a | 802.11k beacon request | Partial: hostapd `REQ_BEACON` is issued | unchanged | Requires hostapd built with RRM and a client that supports it. HW |
| 7b | 802.11k channel-load request, channel scan, ZWDFS, spatial reuse, MBO disallow | Missing (stubs) | unchanged | Out of scope for r6. |
| 7c | 802.11v steering (BSS Transition, disassoc, deauth, deny list) | Implemented through hostapd commands | unchanged | Client support and hostapd build options decide the outcome. HW |
| 7d | `support_agent_initiated_rcpi_based_steering`, `support_agent_backhaul_sta_reconfiguration` | Advertised as true unconditionally | unchanged: **advertised, unverified** | Listed so they are reviewed before any certification claim. |

## What r6 changes in the code

Patch `180-nl80211-client-discovery-and-metrics.patch` (both packages):

* `hostapd_sta_reply.h`: pure parser of `STA-FIRST`/`STA-NEXT` replies.
* `survey_utilization.h`: pure survey-delta tracker (utilization and transmit,
  scaled to 255).
* `base_wlan_hal_nl80211`: `wpa_ctrl_request_text()` (the existing
  `wpa_ctrl_send_msg(cmd, char **reply)` overload fails for a null reply buffer
  and is not used), and a resumable `enumerate_connected_clients()`.
* AP HAL: implements `pre_generate/generate_connected_clients_events`; live
  `STA_Connected` events carry the BSSID.
* Monitor HAL: same enumeration, survey based `utilization`/`transmit`/`noise`,
  `tx_errors`.
* `monitor.cpp`: quieter message for the missing NL event socket (stock only).
* `capability_reporting_task.cpp`: unassociated STA link metric capabilities are
  not advertised on the stock platform.

Unchanged by design: `apply_controller_wifi_config=0`, `wpad-mbedtls`, the WSC
options and the MAC override of r4/r5, authentication handling.

## Risks and open points

* The cause of the missing clients is deduced from source: the hardware log
  will show it. After r6 the topology response should contain
  `tlvAssociatedClients`; if it still does not, collect the agent log lines
  `Existing client ... found` and `Radio containing bssid`.
* `STA-FIRST` on a BSS with many stations is bounded by the caller's deadline;
  an interrupted enumeration restarts the BSS at most three times.
* `NL80211_CMD_GET_STATION` is sent with a MAC filter; if mt76 returns another
  station the stats of a client would be wrong. The first hardware log of
  `rssi`/`tx_phy_rate` per client should be compared with `iw dev <if> station get`.
* Utilization is an approximation of the radio busy time and is only as good as
  the survey data of the driver.

## r7: passive station metrics and steering safety

r6 hardware result (two Zyxel units, AP2 on r6, AP1 on r5): existing clients discovered
with correct BSSIDs, associations recognised by the controller, survey based channel
utilization nonzero. Remaining: the controller received `rx_rssi=-127`, zero PHY rates and
`rx_packets=-1`; the monitor logged `Sta IP is missing`; client capability reports failed to
parse; Optimal Path tasks ran on invalid data; AP2 kept receiving unassociated-client
measurement requests.

### Causes found in the source

| Symptom | Cause |
|---|---|
| RSSI -127, rates 0 | The only RSSI path to the controller was the *active* cross-AP measurement (ARP probes). With no IPv4 address the monitor dropped the request without any answer, so the controller kept its defaults (`-127`, `-1`). The driver data (`GET_STATION`) was collected but never used for the reply. |
| Fake success risk | The RSSI change notification carried a dummy `rx_packets=100`. Old values were kept after the driver stopped answering. |
| `rx_packets=-1` | `Station::get_cross_rx_rssi()` default for "no measurement" (also logged by Optimal Path). |
| Rates averaged wrongly | The poll counter was incremented before the driver call, so failed polls lowered the average. |
| `Failed to parse Association Request frame` | The agent reported `SUCCESS` with a zero-length frame for clients whose frame was never captured. |
| BTM treated as unsupported | A client without a frame had `btm_supported=0`, so the agent refused BTM steering and the controller could block the original BSS. |
| Repeated unassociated requests | `LinkMetricsTask` sent the periodic (and "remove all") unassociated query to every connected agent without checking the advertised capability. The capability flags were also uninitialised in the controller database. |
| Steering on invalid data | Nothing checked the validity of the current-AP RSSI or PHY rate before `SEND_STEER_ACTION`. |

### What r7 does

* **Station measurements (nl80211 `GET_STATION`)**: the reply must carry exactly the requested
  station MAC; the signal is a signed dBm value accepted only in -120..-1 dBm (last frame
  signal, else the average); it counts as current only if the station was active in the last
  30 s; bitrates are in 100 kbps units (`BITRATE32` preferred); byte counters use the 64 bit
  attributes; counter resets (re-association) are handled; PHY rate averages use only the polls
  where the driver reported a rate. Validity is kept per sample, a failed window invalidates
  the RSSI instead of serving the old value.
* **No IPv4 needed**: Wi-Fi metrics (AP metrics, associated STA link metrics with RCPI 255 when
  not available) never depend on an address. A request for the RSSI of a client without an
  address is answered immediately:
  * local request: the driver value, flagged passive (`rx_packets=0`; an active measurement
    needs more than 4),
  * cross-AP request: a failure (`rx_rssi=-127`, `rx_packets=-1`), never a passive value.
  The dummy `rx_packets=100` is gone on the stock platform.
* **Passive IPv4 discovery**: the monitor's raw ARP socket now learns the sender address of
  any ARP request/reply from a known station (nothing is sent; unspecified, broadcast and
  multicast senders are ignored), plus the kernel ARP table on demand. DHCP snooping is not
  implemented. On a bridged AP the learned address is only used to enable active probing.
* **Missing association frames**: registration and tracking never depended on the frame; the
  agent now reports `FAILURE` (no frame, no invented data) in the Client Capability Report
  and the controller treats an empty frame as "capabilities unknown". The Error Code TLV is
  not added (the specification text could not be checked from this environment).
* **Capabilities from hostapd**: the `STA <mac>` entry gives the Capability Information field
  (802.11k RRM bit) and, when the hostapd build prints `ext_capab`, the Extended Capabilities
  (802.11v BTM bit). Only reported values are used; otherwise they stay *unknown*, which is not
  "unsupported": the agent may send BTM to a client of unknown capability, the controller does
  not block the original BSS for it, and 802.11k beacon capability is still probed by the
  controller as before. `ht/vht/he` details cannot be derived from the hostapd entry without
  inventing data and are left unset.
* **Steering safety (controller)**: `get_cross_rx_rssi()` no longer returns invalid (-127, >=0)
  or stale (>300 s) values, and `SEND_STEER_ACTION` aborts the task with a warning unless the
  current-AP RSSI is trusted and, for a PHY-rate based decision, the PHY rate is nonzero.
  Steering required by the client steering policy (forced) is unchanged. This covers roaming
  and band steering, which both end in that state.
* **Capability enforcement**: the periodic and the "remove all" unassociated STA link metrics
  queries go only to agents whose radios advertised the capability. The r6/r7 agent no longer
  advertises it, so an r7 controller stops asking; an r5 controller still does, and the agent then only acknowledges
  the request without measuring (r5 controllers cannot be fixed from the agent side).

### Updated gap matrix rows

| Area | r7 state |
|---|---|
| Associated-client RSSI / PHY rate / traffic | Implemented from `GET_STATION`; validity, freshness and exact matching enforced. Hardware-dependent (mt76 must report `signal`). |
| Active cross-AP RSSI measurement | Requires a station IPv4 address (ARP probes); without one it fails explicitly. Passive measurement is never reported as active. |
| Passive IPv4 discovery | Partially implemented (ARP sniffing, ARP table); DHCP snooping missing. |
| Client capabilities without association frame | Partially implemented: RRM/BTM bits from hostapd when reported; others unknown. |
| Steering with invalid measurements | Blocked (controller). |
| Unassociated STA measurements | Missing; not advertised; controller does not query agents that did not advertise it. |
| Extended associated STA link metrics (`No metrics provided`) | The agent sends the TLV with only the MAC (upstream behaviour). The controller message is informational and unchanged. |
| `Failed to add AssociationEventData` | Raised when the controller data model rejects the event; unrelated to frames and unchanged. |

### Risks and open points

* Not validated on hardware. Check that `iw dev <if> station get <mac>` signal, tx/rx bitrate
  and byte counters match the agent log lines `STA <mac> on <if>: signal_valid=...`.
* A client idle for more than 30 s has no *current* RSSI by design; the controller then sees
  RCPI 255 and does not steer it.
* With roaming/band steering enabled (`client_roaming`, `band_steering`, default `1` in the
  shipped config) and clients without IPv4 addresses, automatic steering will rarely happen
  because the cross-AP measurement fails. This is the intended safe behaviour.
