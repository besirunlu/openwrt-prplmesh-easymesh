# nl80211 HAL gap analysis for stock OpenWrt (MT7621 / MT7915E), r6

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
