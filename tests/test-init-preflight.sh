#!/usr/bin/env bash
# shellcheck disable=SC2317,SC2329  # stub functions are invoked by the sourced init script
# Behavioural test of the init script start decisions, using stubbed rc.common, procd, uci and
# a fake sysfs/hostapd socket tree. Nothing touches the host network configuration.
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# run_case <init> <enabled> <mode> <bridge> <wire> <members: space list of bridge ports>
run_case() {
    local init=$1 t_enabled=$2 t_mode=$3 t_bridge=$4 t_wire=$5 members=$6
    local root="$work/root.$RANDOM"
    mkdir -p "$root/bin" "$root/sock" "$root/sys/class/net/$t_bridge/brif"
    touch "$root/bin/ieee1905_transport" "$root/bin/beerocks_agent" "$root/bin/beerocks_controller"
    chmod +x "$root"/bin/*
    local m
    for m in $members; do mkdir -p "$root/sys/class/net/$t_bridge/brif/$m"; done
    # Plain files stand in for sockets; the [ -S ] test is rewritten to [ -e ].
    touch "$root/sock/phy0-ap0" "$root/sock/phy1-ap0"
    (
        procd_open_instance() { echo "REGISTER $1"; }
        procd_set_param() { :; }
        procd_close_instance() { :; }
        procd_add_reload_trigger() { :; }
        logger() { echo "LOG $*"; }
        uci() {
            case "$3" in
                prplmesh.config.enabled) echo "$t_enabled" ;;
                prplmesh.config.management_mode) echo "$t_mode" ;;
                prplmesh.config.mandatory_interfaces) echo "phy0-ap0,phy1-ap0" ;;
                prplmesh.config.bridge_iface) [[ -n $t_bridge ]] && echo "$t_bridge" ;;
                prplmesh.config.backhaul_wire_iface) [[ -n $t_wire ]] && echo "$t_wire" ;;
                *) return 1 ;;
            esac
        }
        # shellcheck disable=SC2034
        PRPLMESH_TEST_ROOT=$root
        body=$(sed -e '1d' \
            -e "s#/var/run/hostapd/#$root/sock/#g" \
            -e "s#/sys/class/net/#$root/sys/class/net/#g" \
            -e 's#\[ -S "#[ -e "#' \
            -e "s#^PRPLMESH_DIR=.*#PRPLMESH_DIR=$root#" "$init")
        eval "$body"
        start_service
        echo "rc=$?"
    ) 2>&1 || true
}

for variant in agent full; do
    init="$repo_root/package/prplmesh-mt7621-$variant/files/prplmesh.init"

    out=$(run_case "$init" 1 Multi-AP-Agent br-lan wan "lan1 lan2 wan")
    grep -q 'REGISTER agent' <<<"$out" || fail "$variant: valid DSA topology refused: $out"

    out=$(run_case "$init" 1 Multi-AP-Agent br-lan br-lan "lan1 wan")
    grep -q 'REGISTER' <<<"$out" && fail "$variant: bridge used as wired port was accepted"
    grep -q 'not a member port' <<<"$out" || fail "$variant: no diagnostic for bridge-as-wire"

    out=$(run_case "$init" 1 Multi-AP-Agent br-lan wan "lan1 lan2")
    grep -q 'REGISTER' <<<"$out" && fail "$variant: non-member wired port was accepted"

    out=$(run_case "$init" 1 Multi-AP-Agent br-lan "" "lan1 wan")
    grep -q 'REGISTER' <<<"$out" && fail "$variant: empty wired port was accepted"

    out=$(run_case "$init" 0 Multi-AP-Agent br-lan wan "wan")
    grep -q 'REGISTER' <<<"$out" && fail "$variant: started while enabled=0"
done

printf 'INIT_PREFLIGHT=PASS\n'
