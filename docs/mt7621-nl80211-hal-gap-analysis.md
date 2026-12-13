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

## r8: measurement separation and validity

Hardware feedback on r7: after a valid measurement (-54 dBm, 907.4 Mbps PHY) a failed active
measurement arrived and `optimal_path_task` saw a PHY rate of zero.

### Causes found in the source

| # | Finding | Source |
|---|---------|--------|
| 1 | `Station::set_cross_rx_rssi()` stored every report unconditionally, including `rx_rssi=-127, rx_packets=-1`; the PHY rates `cross_{rx,tx}_phy_rate_100kb` were assigned directly from the report (`controller.cpp`, RX RSSI measurement response and notification), so a failed report replaced valid values with 0. | `db/station.cpp`, `controller.cpp` |
| 2 | One storage for all measurements: active and passive values were indistinguishable except by the packet count of the last report. | `db/station.cpp` |
| 3 | The r7 steering guard checked only the current AP; the target AP could be chosen on a value that later turned invalid. | `tasks/optimal_path_task.cpp` |
| 4 | `BEACON_MEAS_UNSUPPORTED` is both the default and the result of an unanswered probe, so "unknown" and "unsupported" are the same state. | `db/db.cpp`, `tasks/association_handling_task.cpp` |
| 5 | A failed ARP probe (no reply after the retries) sent only a "no response" notification; the controller waited for its timeout. A request for an AP that already reported a failure was repeated. | `monitor_rssi.cpp`, `optimal_path_task.cpp` |
| 6 | Per-poll debug messages in the monitor HAL and ARP code were logged on every poll for every station. | `mon_wlan_hal_nl80211.cpp`, `monitor_rssi.cpp` |

### What r8 does

- Reports are classified (`failed` / `passive` / `active`). A failed report only increments a
  failure counter. PHY rates are updated only from non-failed reports and only with non-zero
  values, and RX and TX each carry their own timestamp; a PHY rate older than 300 s counts as missing for PHY-based
  steering.
- Active and passive RSSI are kept in separate maps; reading returns the newer trusted one
  (active wins a tie). The uplink RCPI of Associated STA Link Metrics (a real, driver-reported
  value) is stored as the passive RSSI of the serving radio. Nothing is averaged or relabelled.
- Automatic steering needs a trusted measurement on the current and the target AP. The target is
  looked up under its own radio; the only other key accepted is the 5 GHz sibling BSS under which
  the measurement flow itself stores the backhaul-manager radio for a 5 GHz client. A radio never
  borrows the measurement of a sibling radio of another band.
- An AP that explicitly reported a failed measurement is skipped instead of re-measured; the
  task decides with the measurements that exist. Unanswered requests keep the previous bounded
  retry (`DELAY_COUNT_LIMIT`).
- An unanswered 802.11k probe keeps the conservative behavior (no beacon data is used) but is
  logged as unconfirmed and stored separately from a known incapability.
- The agent answers a failed ARP probe with a passive value (if the driver has a fresh one) or an
  explicit failed response.
- Per-poll debug messages are limited to once per minute and key, with a suppressed counter.

### Protocol notes (not changed, not verified against the standard text)

- An Associated STA Extended Link Metrics TLV with an empty metrics list is accepted by the
  controller and logged ("No metrics provided"); the agent sends the TLV with only the STA MAC
  (upstream behavior). Whether the specification requires omitting the TLV could not be
  verified from the sources available here and is left unchanged.
- For a client without an association frame the agent reports a failure in the Client
  Capability Report (no frame is fabricated). Whether an Error Code TLV is mandatory in that
  report could not be verified; no such TLV is added.

### Risks

- The PHY and RSSI of a client that is idle may only be refreshed by the periodic metrics; a
  steering decision then waits for a fresh measurement instead of using old data.
- Skipping re-measurement of failed APs means such APs are never chosen as steering targets until
  a valid measurement arrives.

## r9: 802.11k beacon measurements and central roaming

Hardware feedback on r8: failed measurements no longer overwrote valid PHY values, but central roaming still did not work. AP1: `BEACON-REQ-TX-STATUS token=12 ack=1`, `BEACON-RESP-RX token=12 RCPI=207`, HAL parsed it, controller timed out. AP2: tokens 10, 11, 12 sent, reports carried token 0, RCPI 198. For some clients hostapd answered `REQ_BEACON` with FAIL while the monitor still created a pending entry.

### Causes found in the source

| # | Finding | Source |
|---|---------|--------|
| 1 | `Monitor::hal_event_handler`, case `RRM_Beacon_Response`: the code is `break;` followed by the forwarding code ("the AP Manager already handles it"). The stock nl80211 HAL does not deliver radio measurement report frames to the AP manager, so the report was parsed and then dropped. | `monitor.cpp` |
| 2 | `sta_beacon_11k_request` set `dialog_token = 0` and ignored the number hostapd returns for `REQ_BEACON`; the status handler then copied a token onto the first pending entry of the station regardless of its own token. | `mon_wlan_hal_nl80211.cpp`, `monitor.cpp` |
| 3 | The legacy match was `token == reported || reported == 0` combined with a wildcard BSSID: any token-0 report (and with several outstanding requests, the first one) satisfied any request. | `monitor.cpp` (dead code) |
| 4 | `REQ_BEACON` failure (hostapd answers FAIL, e.g. the station never advertised beacon report support) was ignored and `expected_reports_count` entries were still inserted; the controller waited for its timeout and repeated. | `monitor.cpp` |
| 5 | Report decoding: report mode (`%02x`) parsed as decimal, parent TSF not byte-swapped (the fields are little-endian), start time/duration only correct on little-endian hosts. | `mon_wlan_hal_nl80211.cpp` |
| 6 | The request used the operating class of the BSS (for example 128 for an 80 MHz BSS, whose channel numbers are center channels) together with the primary channel; beacon requests need the 20 MHz class of the channel to measure. | `association_handling_task.cpp`, `optimal_path_task.cpp` pass `get_radio_operating_class()` |
| 7 | Cross measurements were requested from agents that cannot measure unassociated clients (nl80211 stock agents), and from wired topologies they are skipped by upstream. | `optimal_path_task.cpp` |

### What r9 does

- `beacon_report.h` (HAL) decodes the report and the `REQ_BEACON` reply with checked, host-independent code; `beacon_pending.h` (monitor) holds outstanding requests and the pairing rules (see the experimental document). Both are unit-tested by replaying hostapd event lines.
- Refused requests, unacknowledged requests (ack=0) and station answers without a report are reported to the controller with an explicit report mode (0x80 refused by hostapd, 0x81 not acknowledged; bit 7 is reserved in the standard and never sent by a station). The controller records the AP as having no 802.11k measurement and does not request it again. A generic hostapd `FAIL` has several possible causes, so it does not mark the client as lacking 802.11k; the capability stays unconfirmed in every such case. No 1905.1 Beacon Metrics Response is generated for these.
- Cross measurement: agents that do not advertise unassociated measurements are skipped; with no candidate left the log says that only the current AP is measured and alternative APs need 802.11k. Nothing is estimated in place of a measurement.
- The r8 steering guard is unchanged: no automatic steering without a trusted measurement of the target AP.

### Not verified

- The raw hardware captures were not available when r9 was written: the test vectors reproduce the reported tokens and RCPI values in the documented hostapd format. Whether a hostapd version puts the dialog token or the measurement token into the `BEACON-RESP-RX` token field is not determined from the source available here; token matching therefore accepts the token hostapd handed out and, for token 0, the unique BSSID/channel match.
- 6 GHz operating classes are not handled (the package does not support 6 GHz).
- The optional wide band channel switch subelement of a report is not parsed.

### r10: review of r9 (hardware captures)

Two real captures were added to the tests: AP1 (`BEACON-RESP-RX` token 12, class 128, channel 100, RCPI 207) and AP2 (token 0, class 128, channel 122, RCPI 198, requested primary channel 116).

| # | Finding | Change |
|---|---------|--------|
| 1 | `beacon_pending.h` compared the reported channel with the requested one for equality; AP2 reports the center channel of its 80 MHz block. | `report_channel_matches()`: primary channel, or the center of the block of the width given by the report's own operating class (40/80/160 MHz; 2.4 GHz 40 MHz); other channels do not match. |
| 2 | A beacon measurement is stored in `m_beacon_measurements` (downlink RCPI) and the r8 guard only read `get_cross_rx_rssi()` (uplink), so a successful 802.11k measurement of the target could never allow a steer in a wired topology. | The target counts as trusted with a valid fresh uplink RSSI **or** a valid fresh beacon RCPI (`get_trusted_beacon_rcpi()`); each keeps its own store, validity (RSSI -120..-1 dBm, RCPI 0..220) and age (300 s); no conversion between them. The current AP still needs its own trusted uplink value. |
| 3 | A late or repeated answer of an earlier request carries token 0 like the genuine answer of a later request for the same BSS and channel. | The table remembers requests that ended (answered, expired, not acknowledged) for 10 s; a token-0 report for a BSS and channel that ended in that window is rejected. Non-zero tokens are unaffected. |
| 4 | hostapd `FAIL` was treated as a certain incapability. | Never; the capability stays unconfirmed, and the request is simply not repeated within the task. |
| 5 | The request fields were formatted with `htobe16()`, correct only on little-endian hosts. | `build_beacon_request_body()` writes little-endian octets on any host and is covered by a test. |

Open: the requested BSSID and channel of the two captured requests are not part of the captured lines; the tests assume the request named the BSSID and (for AP2) the primary channel 116 that the report and the hardware notes show.

## r11: review of r10 (hardware captures)

r10 hardware test: AP1 gave a valid beacon measurement and a steering comparison; AP2 answered but the report was rejected. Real AP2 capture: request token 15, requested BSSID `d4:1a:d1:14:59:4a`, primary channel 116, `BEACON-RESP-RX 02:11:5b:60:84:6f 0 00 797a304b22b101000000330000c61fd41ad114594a0000000000` (token 0, operating class 121, channel 122, RCPI 198). It is a regression vector of `tests/test-beacon-11k.sh`.

| # | Finding | Change |
|---|---------|--------|
| 1 | The client names a 20 MHz class (121) together with the center channel (122) of the 80 MHz BSS. r10 derived the block width from the class named in the report, so the report was rejected as a channel mismatch and the controller repeated the request. | The monitor keeps the real width of the requested BSS with the pending request (`bss_width_mhz`, from the wide operating class the controller names for the BSS's radio, e.g. 128 = 80 MHz). A reported channel matches the primary channel or the center of the block *of that width* that contains the primary channel, whatever class the report names. A block wider than the BSS never matches; when the width is not known (the controller named a 20 MHz class) the r10 rule applies unchanged. The general check is not loosened: other blocks (106), other widths (40 MHz BSS) and unknown width still give `CHANNEL_MISMATCH`. |
| 2 | The association-handling flow waits 3 s and asks again after about 3.5 s while the monitor kept a request for 5 s, so two requests with the same key (station, BSSID, channel) and token 0 could be outstanding together. | Request lifetime 3 s (shorter than the controller's wait). A new request for the same station, BSSID and channel replaces the outstanding one (logged as superseded). The 10 s rule of r10 for token-0 reports after an *ended* request is kept and also applies to a replaced request (r12: its late answer must not be taken for the new one). In the controller, a repeated or late valid answer for an AP that already has its measurement is stored but not counted twice, and a late failure answer cannot cancel a valid measurement, and an AP that gets a valid answer after a failure is removed from the failed set (r12), so an AP is never counted as measured and failed at once. |
| 3 | `sta_capabilities` were all zero for clients seen without association frame. | Stock hostapd does not give the association frame, but its `STA <mac>` reply carries `ht_caps_info`, `vht_caps_info`/`vht_capab` (info and MCS map) and `he_capab` (PHY capabilities and MCS map). They are decoded (`derive_capabilities()`): bandwidth, short GI, beamformer bits, VHT/HE spatial streams and highest MCS from the Rx MCS map, wifi standard bits. Not reported by the reply, and therefore left at 0 = unknown: the HT MCS set (HT streams/MCS), supported rates, power capability, RM-enabled capability octets (only the RRM bit of the capability field is available), and the actual rates. Estimated PHY rates of a client for which only HT is reported therefore stay conservative; the controller never gets invented values. |

Not verified on hardware. The hostapd reply layout was read from the hostapd 2025.08.26 source (`hostapd_ctrl_iface_sta_mib`), the decoding is tested with synthetic replies.
