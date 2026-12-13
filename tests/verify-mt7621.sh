#!/usr/bin/env bash
# Static checks for the experimental MT7621 package variants.
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/.." && pwd)
agent="$repo_root/package/prplmesh-mt7621-agent"
full="$repo_root/package/prplmesh-mt7621-full"

grep -qxF 'PKG_NAME:=prplmesh-mt7621-agent' "$agent/Makefile"
grep -qxF 'PKG_NAME:=prplmesh-mt7621-full' "$full/Makefile"
grep -qF -- '-DBUILD_CONTROLLER=OFF' "$agent/Makefile"
grep -qF -- '-DBUILD_CONTROLLER=ON' "$full/Makefile"
grep -qF -- '-DBUILD_AGENT=ON' "$agent/Makefile"
grep -qF -- '-DBUILD_AGENT=ON' "$full/Makefile"

for dir in "$agent" "$full"; do
    grep -qxF 'PKG_VERSION:=6.0.1' "$dir/Makefile"
    grep -qxF 'PKG_HASH:=68602c7bdf521de1797c0e58e66bb45cf105726dfd5a75d8429038012e19a702' \
        "$dir/Makefile"
    grep -qF 'EXPERIMENTAL' "$dir/Makefile"
    # The packages must never pull in or replace the wireless daemons.
    if grep -E '^[[:space:]]*(DEPENDS|PROVIDES):=.*(wpad|hostapd|wpa-supplicant)' "$dir/Makefile"; then
        echo "package must not depend on or provide wpad/hostapd" >&2
        exit 1
    fi
    [[ -f "$dir/patches/130-stock-hostapd-reload-config.patch" ]]
    grep -qF 'RELOAD_CONFIG' "$dir/patches/130-stock-hostapd-reload-config.patch"

    config="$dir/files/prplmesh.config"
    # Installed disabled, in agent mode, and never rewriting the Wi-Fi config by default.
    grep -q "option enabled '0'" "$config"
    grep -q "option management_mode 'Multi-AP-Agent'" "$config"
    grep -q "option apply_controller_wifi_config '0'" "$config"
    grep -q "option master '0'" "$config"
    # The bridge and the wired backhaul port are independent; the port must not be the bridge.
    grep -q "option bridge_iface 'br-lan'" "$config"
    grep -q "option backhaul_wire_iface 'wan'" "$config"
    grep -qxF 'PKG_RELEASE:=11' "$dir/Makefile"
    # shellcheck disable=SC2016
    grep -qF '/brif/$wire' "$dir/files/prplmesh.init"
    [[ -f "$dir/patches/140-separate-bridge-and-wired-backhaul.patch" ]]
    [[ -f "$dir/patches/150-quiet-non-multiap-bss-log.patch" ]]
    [[ -f "$dir/patches/160-wsc-interop-options.patch" ]]
    [[ -f "$dir/patches/170-wsc-controller-mac-override.patch" ]]
    [[ -f "$dir/patches/180-nl80211-client-discovery-and-metrics.patch" ]]
    [[ -f "$dir/patches/190-passive-station-metrics-and-steering-safety.patch" ]]
    [[ -f "$dir/patches/200-measurement-separation-and-validity.patch" ]]
    [[ -f "$dir/patches/210-beacon-11k-and-central-roaming.patch" ]]
    [[ -f "$dir/patches/220-beacon-lifecycle-and-sta-capabilities.patch" ]]
    # The controller MAC override is a diagnostic experiment and must be off by default.
    grep -q "option wsc_controller_mac_override ''" "$config"
    # Experimental interop switches default to the unmodified upstream behaviour.
    grep -q "option wsc_uuid_e_mode 'ff'" "$config"
    grep -q "option wsc_serial_mode 'legacy'" "$config"
    grep -q "option multi_ap_profile '2'" "$config"
    grep -q "option wsc_diagnostics '0'" "$config"

    # Interface names must come from UCI, not be hard-coded in the init script.
    grep -qF 'prplmesh.config.mandatory_interfaces' "$dir/files/prplmesh.init"
    if grep -qE 'wl[01]-ap0' "$dir/files/prplmesh.init"; then
        echo "init script hard-codes interface names" >&2
        exit 1
    fi

    if grep -ERInq \
        '([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}|([0-9]{1,3}\.){3}[0-9]{1,3}' "$dir"; then
        echo "Recipe contains a concrete MAC or IPv4 address" >&2
        exit 1
    fi
done

# Variant-specific expectations.
if grep -q '^config bss_profile' "$agent/files/prplmesh.config"; then
    echo "agent-only config must not carry controller BSS profiles" >&2
    exit 1
fi
if grep -q 'beerocks_controller' "$agent/Makefile"; then
    echo "agent-only package must not install the controller" >&2
    exit 1
fi
cmp "$agent/patches/130-stock-hostapd-reload-config.patch" \
    "$full/patches/130-stock-hostapd-reload-config.patch"

for p in 140-separate-bridge-and-wired-backhaul 150-quiet-non-multiap-bss-log 160-wsc-interop-options 170-wsc-controller-mac-override 180-nl80211-client-discovery-and-metrics 190-passive-station-metrics-and-steering-safety 200-measurement-separation-and-validity 210-beacon-11k-and-central-roaming 220-beacon-lifecycle-and-sta-capabilities; do
    cmp "$agent/patches/$p.patch" "$full/patches/$p.patch"
done

printf 'MT7621_RECIPE=PASS\n'
