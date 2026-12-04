#!/usr/bin/env bash
# Testet lxc_disable_networkd aus install/auto-updates.sh mit PATH-Stubs
# (systemd-detect-virt, systemctl, networkctl). Ändert nichts am System.
set -Eeuo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
mkdir -p "${tmp}/bin" "${tmp}/netdir"

# Funktion aus dem Skript extrahieren
sed -n '/^lxc_disable_networkd() {/,/^}/p' "${root}/install/auto-updates.sh" >"${tmp}/func.sh"
[[ -s "${tmp}/func.sh" ]] || { echo "Funktion nicht gefunden"; exit 1; }

cat >"${tmp}/bin/systemd-detect-virt" <<'EOF'
#!/usr/bin/env bash
[[ -n "${STUB_VIRT:-}" ]] && { echo "${STUB_VIRT}"; exit 0; }
echo none; exit 1
EOF
cat >"${tmp}/bin/networkctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${STUB_LINKS:-1 lo loopback carrier unmanaged}"
EOF
# systemctl-Stub mit Zustand: Datei state listet aktive/aktivierte Units
cat >"${tmp}/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
state="${STUB_STATE}"
case "$1" in
    list-unit-files) echo "$2 enabled enabled" ;;
    is-enabled|is-active) shift; [[ "$1" == "--quiet" ]] && shift; grep -qx "$1" "${state}" ;;
    disable) shift; shift; for u in "$@"; do echo "disable $u" >>"${STUB_LOG}"; sed -i "/^${u}\$/d" "${state}"; done ;;
    *) exit 0 ;;
esac
EOF
chmod +x "${tmp}/bin/"*

fail=0
run() { # Name, erwartetes Muster in Ausgabe, erwartete disable-Aufrufe (Anzahl)
    local name="$1" pattern="$2" calls="$3" out n
    : >"${tmp}/log"
    out="$(PATH="${tmp}/bin:${PATH}" STUB_STATE="${tmp}/state" STUB_LOG="${tmp}/log" \
        NETWORKD_CONF_DIRS="${tmp}/netdir" lxc_networkd="${LXC_MODE:-disable}" \
        bash -c '. "$1"; lxc_disable_networkd' _ "${tmp}/func.sh")"
    n="$(wc -l <"${tmp}/log")"
    if grep -q -- "${pattern}" <<<"${out}" && [[ "${n}" -eq "${calls}" ]]; then
        echo "OK    ${name}: ${out}"
    else
        echo "FAIL  ${name}: Ausgabe='${out}' disable-Aufrufe=${n} (erwartet ${calls}, Muster '${pattern}')"
        fail=1
    fi
}
reset_state() {
    printf '%s\n' systemd-networkd-wait-online.service systemd-networkd.socket systemd-networkd.service >"${tmp}/state"
    rm -f "${tmp}/netdir/"*
}

reset_state; STUB_VIRT=lxc run "LXC ohne .network -> disable" "abgeschaltet" 3
STUB_VIRT=lxc run "zweiter Lauf idempotent" "bereits abgeschaltet" 0
reset_state; touch "${tmp}/netdir/10-eth0.network"
STUB_VIRT=lxc run "LXC mit .network -> skip" "verwaltet das Netz" 0
reset_state; STUB_VIRT=lxc STUB_LINKS="2 eth0 ether routable configured" run "LXC mit configured-Link -> skip" "configured" 0
reset_state; STUB_VIRT=kvm run "VM -> skip" "kein LXC" 0
reset_state; STUB_VIRT="" run "Host (none) -> skip" "kein LXC" 0
reset_state; LXC_MODE=keep STUB_VIRT=lxc run "lxc-networkd=keep -> skip" "keep" 0

exit "${fail}"
