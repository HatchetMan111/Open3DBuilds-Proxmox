#!/usr/bin/env bash
# =============================================================================
#  🧊 Open3DBuilds – Proxmox VE One-Click-Installer (LXC, native Next.js)
#  Repo:     https://github.com/HatchetMan111/Open3DBuilds-Proxmox
#  Upstream: https://github.com/open3dbuilds/open3dbuilds (MIT)
#
#  Erstellt einen unprivilegierten Debian-13-LXC und installiert darin
#  open3dbuilds: eine quelloffene, modell-agnostische AI-CAD-Werkbank
#  (Next.js 15, React 19, Three.js, Replicad/OpenCASCADE + Manifold WASM,
#  MuJoCo-WASM-Physik, 28 FDM-Druckerprofile, Export 3MF/STL/STEP/Offline-Kit).
#  Die App ist komplett zustandslos: kein Login, keine DB, BYOK-API-Key bleibt
#  im Browser (localStorage). Node 22 + pnpm 10 werden im CT installiert, die
#  App wird aus dem Upstream-Release-Tag gebaut (WASM lokal statt jsDelivr)
#  und per systemd-Unit auf Port 8805 betrieben.
#
#  Aufruf (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh)"
#
#  Optionen (hinter dem schließenden Anführungszeichen bzw. mit --):
#    --id 150 --memory 4096 --disk 12 --version 1.0.0
#    --update | --status | --uninstall [--yes] | --debug | --non-interactive
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen in Kommentaren/Ausgaben sind Absicht
set -Eeuo pipefail

# ── Konstanten ──────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"
APP_NAME="open3dbuilds"
APP_SLUG="open3dbuilds"
UPSTREAM_URL="https://github.com/open3dbuilds/open3dbuilds"
RELEASES_URL="https://api.github.com/repos/open3dbuilds/open3dbuilds/releases/latest"
TAGS_URL="https://api.github.com/repos/open3dbuilds/open3dbuilds/tags"
REPO_URL="https://github.com/HatchetMan111/Open3DBuilds-Proxmox"
RAW_URL="https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh"
FALLBACK_VERSION="1.0.0"
APP_DIR="/opt/open3dbuilds"
SERVICE_NAME="open3dbuilds"
APP_USER="open3dbuilds"
APP_PORT=8805
HEALTH_PATH="/"
DEFAULT_OS="debian"
DEFAULT_OS_MAJOR="13"          # Fallback 12, falls 13 nicht verfügbar
DEFAULT_TEMPLATE_STORAGE="local"
ONE_LINER='bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh)"'

# ── Optionen (per Umgebungsvariable vorbelegbar, per Flag überschreibbar) ───
OPT_ID="${CTID:-}"
OPT_CORES="${CPU:-}"
OPT_MEMORY="${RAM:-${MEMORY:-}}"
OPT_DISK="${DISK:-}"
OPT_SWAP="${SWAP:-}"
OPT_BRIDGE="${BRIDGE:-}"
OPT_UNPRIV="${UNPRIV:-}"
OPT_STORAGE="${STORAGE:-}"
OPT_TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-}"
OPT_IP="${STATIC_IP:-}"
OPT_GATEWAY="${GATEWAY:-}"
OPT_CT_PASSWORD="${CT_PASSWORD:-}"
OPT_VERSION="${APP_VERSION:-}"

# ── Zustand ─────────────────────────────────────────────────────────────────
ACTION="install"
FORCE=0
ASSUME_YES=0
NON_INTERACTIVE=0
DEBUG=0
CURRENT_STAGE="Initialisierung"
LOG_FILE="${OPEN3DBUILDS_LOG_FILE:-/tmp/open3dbuilds-install-$(date +%Y%m%d-%H%M%S).log}"
TMP_DIR=""
TEMPLATE_VOLID=""
CT_IP=""
CTID=""
CPU=2
RAM=4096
DISK=8
SWAP=2048
BRIDGE="vmbr0"
UNPRIV=1
STATIC_IP=""
GATEWAY=""
CT_PASSWORD=""
STORAGE=""
TEMPLATE_STORAGE="local"
TARGET_VERSION=""
TARGET_TAG=""

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*"; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }
die()      { msg_err "$*"; exit 1; }

cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
on_error() {
  local ec=$1 line=$2 cmd=$3
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$ec"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CTID:-<noch nicht gesetzt>}"
    if [[ -n "${CTID:-}" ]] && ct_exists "$CTID"; then
      printf '\n--- systemctl status %s ---\n' "$SERVICE_NAME"
      pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l 2>&1 | tail -n 20 || true
      printf '\n--- journalctl -u %s (letzte 60) ---\n' "$SERVICE_NAME"
      pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 60 --no-pager 2>&1 | tail -n 60 || true
      printf '\n--- Ports im CT ---\n'
      pct exec "$CTID" -- ss -ltnp 2>&1 | tail -n 15 || true
    fi
    printf '================================================\n'
  } >&2
  printf 'Vollständiges Log: %s\n' "$LOG_FILE" >&2
  printf 'Für vollen bash-Trace erneut mit --debug starten.\n' >&2
}

usage() {
  cat <<EOF
${APP_NAME}-Installer für Proxmox VE (LXC + native Next.js-App)

Aufruf:
  bash -c "\$(wget --no-cache --no-cookies -qLO - ${RAW_URL})"
  ... gefolgt von Optionen (mit -- davor), z. B.:
  ... " -- --non-interactive --id 150

Aktionen:
  --update             Upstream auf letztes Release-Tag aktualisieren (neu bauen), Konfiguration erhalten
  --status             CT, Dienst, HTTP-Health, Version anzeigen
  --uninstall          Container inkl. App entfernen (mit --yes ohne Rückfrage)
  --force              bestehenden eigenen CT löschen und neu installieren (braucht --yes bzw. Rückfrage)
  --yes, -y            Rückfragen automatisch mit ja beantworten
  --debug, -x          Bash-Trace (set -x)
  --non-interactive    keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  -h, --help           diese Hilfe

Ressourcen / Container:
  --id ID              Container-ID (Default: nächste freie ID)
  --cores N            vCPUs (Default: 2)
  --memory MB          RAM in MB (Default: 4096)
  --disk GB            Root-Disk in GB (Default: 8)
  --swap MB            Swap in MB (Default: 2048)
  --storage NAME       Storage für rootfs (Default: automatisch, Thin-Pool mit Reserve zuerst)
  --template-storage S Template-Storage (Default: local)
  --bridge BR          Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR            statische IP statt DHCP (z. B. 192.168.1.50/24)
  --gateway IP         Gateway (bei statischer IP)
  --ct-password PW     Root-Passwort des Containers (leer = generieren)
  --privileged         privilegierten Container statt unprivileged (nicht empfohlen)

App:
  --version TAG        Upstream-Release-Tag (Default: letztes GitHub-Release, sonst höchster Tag, Fallback ${FALLBACK_VERSION})

Umgebungsvariablen: CTID CPU RAM MEMORY DISK SWAP STORAGE TEMPLATE_STORAGE BRIDGE UNPRIV
  STATIC_IP GATEWAY CT_PASSWORD APP_VERSION

Ablauf nach dem Paste: Storage-/Template-Wahl → unprivilegierter Debian-13-LXC
(nesting=1,keyctl=1,onboot=1) → Node.js 22 LTS (NodeSource) + pnpm 10 →
Upstream-Tag ${UPSTREAM_URL} nach ${APP_DIR} → Build mit lokalem WASM
(NEXT_PUBLIC_WASM_CDN=local) → systemd-Unit ${SERVICE_NAME} (User ${APP_USER},
Port ${APP_PORT}) → Verifikation (HTTP /, /wasm/*, Bridge nur localhost).

Hinweis: open3dbuilds hat KEIN Login und keine Datenbank. Der KI-API-Key (BYOK)
wird nur im Browser (localStorage) gespeichert und pro Anfrage an den gewählten
Anbieter weitergeleitet. Nur im LAN betreiben, nicht ins Internet stellen.

Beispiele:
  ${ONE_LINER} -- --non-interactive --id 150
  ${ONE_LINER} -- --update --id 150
  ${ONE_LINER} -- --status --id 150
  ${ONE_LINER} -- --uninstall --id 150 --yes
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
parse_args() {
  # Wird das Script per `bash -c "$(…)" -- --id 150` aufgerufen, landet das erste
  # Argument in $0. Deshalb $0 wie ein Argument behandeln, wenn es mit "-" beginnt.
  if [[ "$0" == -* && "$0" != "--" ]]; then
    set -- "$0" "$@"
  fi
  local arg val
  while (( $# > 0 )); do
    arg="$1"; shift
    case "$arg" in
      ""|"--"|"\""|"'") continue ;;
      --update) ACTION="update" ;;
      --status) ACTION="status" ;;
      --uninstall) ACTION="uninstall" ;;
      --force) FORCE=1 ;;
      --yes|-y) ASSUME_YES=1 ;;
      --debug|-x) DEBUG=1 ;;
      --non-interactive) NON_INTERACTIVE=1 ;;
      --privileged) OPT_UNPRIV="0" ;;
      -h|--help) usage; exit 0 ;;
      --id|--cores|--cpu|--memory|--disk|--swap|--storage|--template-storage|--bridge|--ip|--gateway|--ct-password|--password|--version)
        if (( $# < 1 )); then
          msg_err "Option $arg braucht einen Wert."; usage; exit 1
        fi
        val="$1"; shift
        case "$arg" in
          --id) OPT_ID="$val" ;;
          --cores|--cpu) OPT_CORES="$val" ;;
          --memory) OPT_MEMORY="$val" ;;
          --disk) OPT_DISK="$val" ;;
          --swap) OPT_SWAP="$val" ;;
          --storage) OPT_STORAGE="$val" ;;
          --template-storage) OPT_TEMPLATE_STORAGE="$val" ;;
          --bridge) OPT_BRIDGE="$val" ;;
          --ip) OPT_IP="$val" ;;
          --gateway) OPT_GATEWAY="$val" ;;
          --ct-password|--password) OPT_CT_PASSWORD="$val" ;;
          --version) OPT_VERSION="${val#v}" ;;
        esac
        ;;
      *)
        msg_err "Unbekannte Option: $arg"
        usage
        exit 1
        ;;
    esac
  done
}

# ── Prüfungen ───────────────────────────────────────────────────────────────
require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
}
require_pve() {
  local c
  for c in pct qm pvesh pvesm pveam; do
    command -v "$c" >/dev/null 2>&1 || die "$c nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
  done
}

validate_id_format() {
  local id=$1
  [[ "$id" =~ ^[1-9][0-9]*$ ]] || { msg_err "Ungültige Container-ID: '$id' (numerisch erwartet)."; return 1; }
  (( id >= 100 && id <= 999999999 )) || { msg_err "Ungültige Container-ID: $id (100–999999999)."; return 1; }
  return 0
}

validate_ipv4_cidr() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
  local ip=${1%/*} o
  local IFS=.
  # shellcheck disable=SC2086
  for o in $ip; do
    (( 10#$o <= 255 )) || return 1
  done
  return 0
}
validate_ipv4() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local o
  local IFS=.
  # shellcheck disable=SC2086
  for o in $1; do
    (( 10#$o <= 255 )) || return 1
  done
  return 0
}

validate_options() {
  local mode=$1
  if [[ -n "$OPT_ID" ]]; then
    validate_id_format "$OPT_ID" || return 1
  fi

  if [[ "$mode" == "install" ]]; then
    [[ -z "$OPT_CORES" || "$OPT_CORES" =~ ^[0-9]+$ ]] || { msg_err "Ungültige CPU-Anzahl: $OPT_CORES"; return 1; }
    [[ -z "$OPT_CORES" ]] || { (( OPT_CORES >= 1 && OPT_CORES <= 64 )); } || { msg_err "Ungültige CPU-Anzahl: $OPT_CORES (1–64)"; return 1; }
    [[ -z "$OPT_MEMORY" || "$OPT_MEMORY" =~ ^[0-9]+$ ]] || { msg_err "Ungültige RAM-Größe: $OPT_MEMORY"; return 1; }
    [[ -z "$OPT_MEMORY" ]] || { (( OPT_MEMORY >= 512 && OPT_MEMORY <= 131072 )); } || { msg_err "Ungültige RAM-Größe: $OPT_MEMORY (512–131072 MB)"; return 1; }
    [[ -z "$OPT_DISK" || "$OPT_DISK" =~ ^[0-9]+$ ]] || { msg_err "Ungültige Disk-Größe: $OPT_DISK"; return 1; }
    [[ -z "$OPT_DISK" ]] || { (( OPT_DISK >= 4 && OPT_DISK <= 1024 )); } || { msg_err "Ungültige Disk-Größe: $OPT_DISK (4–1024 GB)"; return 1; }
    [[ -z "$OPT_SWAP" || "$OPT_SWAP" =~ ^[0-9]+$ ]] || { msg_err "Ungültige Swap-Größe: $OPT_SWAP"; return 1; }
    [[ -z "$OPT_SWAP" ]] || { (( OPT_SWAP >= 0 && OPT_SWAP <= 65536 )); } || { msg_err "Ungültige Swap-Größe: $OPT_SWAP (0–65536 MB)"; return 1; }
    if [[ -n "$OPT_BRIDGE" ]]; then
      [[ "$OPT_BRIDGE" =~ ^[A-Za-z0-9_.-]{1,32}$ ]] || { msg_err "Ungültige Bridge: $OPT_BRIDGE"; return 1; }
    fi
    if [[ -n "$OPT_UNPRIV" ]]; then
      [[ "$OPT_UNPRIV" == "0" || "$OPT_UNPRIV" == "1" ]] || { msg_err "UNPRIV muss 0 oder 1 sein."; return 1; }
    fi
    if [[ -n "$OPT_IP" ]]; then
      validate_ipv4_cidr "$OPT_IP" || { msg_err "Ungültige statische IP (CIDR erwartet, z. B. 192.168.1.50/24): $OPT_IP"; return 1; }
      if [[ -n "$OPT_GATEWAY" ]]; then
        validate_ipv4 "$OPT_GATEWAY" || { msg_err "Ungültiges Gateway: $OPT_GATEWAY"; return 1; }
      fi
    elif [[ -n "$OPT_GATEWAY" ]]; then
      msg_err "--gateway braucht --ip."; return 1
    fi
    if [[ -n "$OPT_STORAGE" ]]; then
      [[ "$OPT_STORAGE" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || { msg_err "Ungültiger Storage-Name: $OPT_STORAGE"; return 1; }
    fi
    if [[ -n "$OPT_TEMPLATE_STORAGE" ]]; then
      [[ "$OPT_TEMPLATE_STORAGE" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || { msg_err "Ungültiger Template-Storage: $OPT_TEMPLATE_STORAGE"; return 1; }
    fi
  fi

  if [[ -n "$OPT_VERSION" ]]; then
    [[ "$OPT_VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { msg_err "Ungültige App-Version: $OPT_VERSION"; return 1; }
  fi
  return 0
}

apply_runtime_defaults() {
  CTID="${OPT_ID:-}"
  CPU="${OPT_CORES:-2}"
  RAM="${OPT_MEMORY:-4096}"
  DISK="${OPT_DISK:-8}"
  SWAP="${OPT_SWAP:-2048}"
  BRIDGE="${OPT_BRIDGE:-vmbr0}"
  UNPRIV="${OPT_UNPRIV:-1}"
  STORAGE="${OPT_STORAGE:-}"
  TEMPLATE_STORAGE="${OPT_TEMPLATE_STORAGE:-$DEFAULT_TEMPLATE_STORAGE}"
  STATIC_IP="${OPT_IP:-}"
  GATEWAY="${OPT_GATEWAY:-}"
  CT_PASSWORD="${OPT_CT_PASSWORD:-}"
  TARGET_VERSION="${OPT_VERSION:-}"
}

gen_secret() { # $1 = Länge (alnum)
  openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-"$1"
}

# ── Proxmox-Helfer ──────────────────────────────────────────────────────────
ct_exists() { pct status "$1" &>/dev/null; }
qm_exists() { qm status "$1" &>/dev/null; }
container_running() {
  local st
  st=$(pct status "$CTID" 2>/dev/null) || return 1
  [[ "$st" == *running* ]]
}
pct_hostname() {
  pct config "$1" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname:/ {print $2; exit}' || true
}
find_ct_by_hostname() {
  pct list 2>/dev/null | LC_ALL=C awk -v n="$APP_SLUG" '
    NR > 1 && $NF == n { print $1 }' | sed -n '1p' || true
}
next_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  [[ "$id" =~ ^[1-9][0-9]*$ ]] || id=100
  while ct_exists "$id" || qm_exists "$id"; do
    id=$((id + 1))
  done
  printf '%s\n' "$id"
}
get_ct_ip() {
  pct exec "$1" -- ip -4 -o addr show dev eth0 2>/dev/null \
    | LC_ALL=C awk '$2 == "eth0" && $3 == "inet" && !found { split($4, a, "/"); print a[1]; found = 1 }' || true
}
wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i
  for (( i = 1; i <= 60; i++ )); do
    container_running && break
    sleep 1
  done
  if ! container_running; then
    msg_err "Container ${CTID} läuft nach 60 s nicht."
    pct status "$CTID" || true
    exit 1
  fi
  CT_IP=""
  for (( i = 1; i <= 90; i++ )); do
    CT_IP=$(get_ct_ip "$CTID")
    [[ -n "$CT_IP" ]] && break
    sleep 1
  done
  if [[ -z "$CT_IP" ]]; then
    msg_err "Container ${CTID} hat keine IPv4-Adresse erhalten."
    pct exec "$CTID" -- ip addr || true
    exit 1
  fi
  msg_ok "Container-IP: ${CT_IP}"
}

# Führt ein Skript (von stdin) im Container aus; Argumente als $1…$n.
ct_run() {
  local script
  script=$(cat)
  pct exec "$CTID" -- bash -c "$script" -- "$@"
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
pvesm_rows() {
  pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR == 1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4; avail = $(NF - 1)
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }'
}
select_storage() {
  CURRENT_STAGE="Storage-Wahl"
  local rows name type total avail reserve fits row
  if [[ -n "$STORAGE" ]]; then
    rows=$(pvesm_rows)
    row=$(printf '%s\n' "$rows" | LC_ALL=C awk -v n="$STORAGE" '$1 == n { print; exit }')
    [[ -n "$row" ]] || {
      msg_err "Storage '${STORAGE}' existiert nicht, ist inaktiv oder unterstützt kein rootdir."
      exit 1
    }
    read -r name type total avail <<< "$row"
    fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
    (( fits )) || {
      msg_err "Storage '${name}' hat nur ${avail} GB frei, ${DISK} GB sind nötig."
      exit 1
    }
    reserve=$(LC_ALL=C awk -v t="$total" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
    fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
    if (( ! fits )); then
      msg_warn "Storage '${name}' explizit vorgegeben – Reserve-Regel (${reserve} GB) nicht erfüllt: nach ${DISK} GB bleiben nur $(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { printf "%.1f", a - d }') GB frei."
    fi
    msg_info "Storage explizit gewählt: ${STORAGE} (${avail} GB frei)"
    return 0
  fi

  rows=$(pvesm_rows)
  local strict_thin="" strict_thin_avail="" relaxed_thin="" relaxed_thin_avail=""
  local other_pick="" other_pick_avail="" rem
  while IFS= read -r row; do
    [[ -n "$row" ]] || continue
    read -r name type total avail <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        # Stufe 1: Thin-Pool mit voller Reserve (25 % der Pool-Größe, min. 5 GB).
        reserve=$(LC_ALL=C awk -v t="$total" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        if (( fits )) && [[ -z "$strict_thin" ]]; then
          strict_thin="$name"; strict_thin_avail="$avail"
        fi
        # Stufe 2: Thin-Pool mit absoluter Mindest-Reserve (5 GB) – vor Host-Root
        # (local dir), wenn der Pool knapp ist (z. B. ProxSmartHome > 90 % belegt).
        fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a - d >= 5) ? "1" : "0" }')
        if (( fits )) && [[ -z "$relaxed_thin" ]]; then
          relaxed_thin="$name"; relaxed_thin_avail="$avail"
        fi
        ;;
      dir|lvm)
        fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
        if (( fits )) && [[ -z "$other_pick" ]]; then
          other_pick="$name"; other_pick_avail="$avail"
        fi
        ;;
    esac
  done <<< "$rows"

  if [[ -n "$strict_thin" ]]; then
    STORAGE="$strict_thin"
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${strict_thin_avail} GB frei, 25 %-Reserve eingehalten)"
  elif [[ -n "$relaxed_thin" ]]; then
    STORAGE="$relaxed_thin"
    rem=$(LC_ALL=C awk -v a="$relaxed_thin_avail" -v d="$DISK" 'BEGIN { printf "%.1f", a - d }')
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${relaxed_thin_avail} GB frei)"
    msg_warn "Thin-Pool-Reserve von 25 % ist nicht mehr verfügbar – nach ${DISK} GB bleiben ${rem} GB frei (mind. 5 GB). Host-Root-Storage (dir) wird vermieden."
  elif [[ -n "$other_pick" ]]; then
    STORAGE="$other_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (${other_pick_avail} GB frei)"
    msg_info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${STORAGE}."
  else
    msg_err "Kein Storage hat genug freien Platz für ${DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    msg_info "pvesm status prüfen, aufräumen, kleineres --disk wählen oder --storage explizit setzen."
    exit 1
  fi
}

select_template() {
  CURRENT_STAGE="Template"
  msg_info "Aktualisiere Template-Liste (pveam update)"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Liste"

  local arch tpl="" ver
  arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  for ver in "$DEFAULT_OS_MAJOR" 12; do
    tpl=$(pveam available --section system 2>/dev/null \
      | LC_ALL=C awk -v p="^${DEFAULT_OS}-${ver}-standard_" -v a="_${arch}.tar" \
          '$2 ~ p && index($2, a) { print $2 }' | sort -V | tail -n1)
    [[ -n "$tpl" ]] && break
  done
  [[ -n "$tpl" ]] || { msg_err "Kein Template ${DEFAULT_OS}-${DEFAULT_OS_MAJOR}/12-standard (${arch}) verfügbar."; exit 1; }

  local tpl_storage="$TEMPLATE_STORAGE"
  msg_info "Lade Template ${tpl} nach ${tpl_storage}"
  pveam download "$tpl_storage" "$tpl" >/dev/null 2>&1 || true

  TEMPLATE_VOLID=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
    {
      line = $0
      sub(/^.*\//, "", line)
      sub(/[[:space:]].*$/, "", line)
      if (line == b) { print $1; exit }
    }') || true
  [[ -n "$TEMPLATE_VOLID" ]] || {
    msg_err "Template ${tpl} wurde nicht in '${tpl_storage}' gefunden (pveam list ${tpl_storage})."
    exit 1
  }
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE}"
  if [[ -n "$STATIC_IP" ]]; then
    net+=",ip=${STATIC_IP}"
    [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CTID" "$TEMPLATE_VOLID"
    --hostname "$APP_SLUG"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$SWAP"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged "$UNPRIV"
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 0
    --description "${APP_SLUG} - ${REPO_URL}"
  )
  [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

  msg_info "Erstelle Container ${CTID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Disk, ${STORAGE}"
  pct create "${args[@]}"
  pct set "$CTID" --onboot 1 >/dev/null
  pct start "$CTID"
  local onboot_val
  onboot_val=$(pct config "$CTID" 2>/dev/null | LC_ALL=C awk -F': ' '/^onboot:/ { print $2; exit }' || true)
  if [[ "$onboot_val" != "1" ]]; then
    msg_warn "onboot steht nicht auf 1 – setze erneut."
    pct set "$CTID" --onboot 1 >/dev/null
  fi
  msg_ok "Container ${CTID} erstellt und gestartet"
}

# ── Upstream-Version ermitteln ──────────────────────────────────────────────
resolve_target_version() {
  if [[ -n "$OPT_VERSION" ]]; then
    printf '%s' "$OPT_VERSION"
    return 0
  fi
  local json tag=""
  # 1) offizielles Release (aktuell existiert nur ein Git-Tag, kein Release-Objekt)
  json=$(curl -fsSL --max-time 20 "$RELEASES_URL" 2>/dev/null || true)
  tag=$(printf '%s' "$json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n '1p')
  # 2) Fallback: höchster Tag über die Tags-API
  if [[ -z "$tag" ]]; then
    json=$(curl -fsSL --max-time 20 "$TAGS_URL" 2>/dev/null || true)
    tag=$(printf '%s' "$json" | grep -o '"name"[[:space:]]*:[[:space:]]*"[^"]*"' \
      | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n '1p' || true)
  fi
  tag="${tag#v}"
  if [[ "$tag" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?(-[A-Za-z0-9.]+)?$ ]]; then
    printf '%s' "$tag"
  else
    printf '%s' "$FALLBACK_VERSION"
  fi
}

# ── In-Container-Setup: Node, pnpm, Upstream, Build ─────────────────────────
install_inner() {
  CURRENT_STAGE="App-Installation"
  msg_info "Installiere Node 22, pnpm, Upstream ${TARGET_TAG} und baue die App (kann einige Minuten dauern)"
  ct_run "$APP_DIR" "$TARGET_VERSION" "$TARGET_TAG" "$INSTALLER_VERSION" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive
export HOME=/root
export NEXT_TELEMETRY_DISABLED=1
APP_DIR="$1"; VERSION="$2"; TAG="$3"; INSTALLER_VERSION="$4"
UPSTREAM_GIT="https://github.com/open3dbuilds/open3dbuilds.git"

apt_retry() {
  local n
  for n in 1 2 3 4 5; do
    if apt-get -o Acquire::Retries=3 "$@"; then return 0; fi
    echo "apt-get $* fehlgeschlagen (Versuch ${n}/5, evtl. apt-Lock) – warte 10 s" >&2
    sleep 10
  done
  return 1
}

echo ">>> Paketliste aktualisieren"
apt_retry update -qq
apt_retry install -y -qq ca-certificates curl gnupg git

# Node 22 LTS über NodeSource (CI des Upstream nutzt ebenfalls Node 22)
if ! command -v node >/dev/null 2>&1 || ! node -v 2>/dev/null | grep -q '^v22\.'; then
  echo ">>> Node.js 22 LTS (NodeSource) installieren"
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL --retry 3 --retry-delay 2 https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
    | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  chmod a+r /etc/apt/keyrings/nodesource.gpg
  echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" \
    > /etc/apt/sources.list.d/nodesource.list
  apt_retry update -qq
  apt_retry install -y -qq nodejs
fi
dpkg -s nodejs >/dev/null 2>&1 || { echo "nodejs ist nach der Installation nicht registriert." >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node-Binary fehlt nach der Installation." >&2; exit 1; }
echo ">>> Node: $(node -v)"

if ! command -v pnpm >/dev/null 2>&1; then
  echo ">>> pnpm 10.33.2 installieren"
  npm install -g --no-audit --no-fund pnpm@10.33.2
fi
command -v pnpm >/dev/null 2>&1 || { echo "pnpm-Binary fehlt nach der Installation." >&2; exit 1; }
echo ">>> pnpm: $(pnpm --version)"

if ! id -u open3dbuilds >/dev/null 2>&1; then
  useradd --system --home-dir "$APP_DIR" --no-create-home --shell /usr/sbin/nologin open3dbuilds
fi
id -u open3dbuilds >/dev/null 2>&1 || { echo "Dienstuser open3dbuilds fehlt." >&2; exit 1; }

if [ ! -d "$APP_DIR/.git" ]; then
  rm -rf "$APP_DIR"
  echo ">>> Upstream ${TAG} klonen"
  git clone --depth 1 --branch "$TAG" "$UPSTREAM_GIT" "$APP_DIR"
fi
# /opt/open3dbuilds gehört dem Dienstuser; als root braucht Git sonst safe.directory.
if ! git config --global --get-all safe.directory 2>/dev/null | grep -qxF "$APP_DIR"; then
  git config --global --add safe.directory "$APP_DIR"
fi
cd "$APP_DIR"

# Selbsthosting-Patch: Der Overlap-Worker lädt Manifold sonst vom jsDelivr-CDN
# (Fallback /wasm). Mit NEXT_PUBLIC_WASM_CDN=local nutzt er ausschließlich /wasm.
if ! grep -q 'const forceLocal = process.env.NEXT_PUBLIC_WASM_CDN' src/workers/overlap.worker.ts; then
  perl -0pi -e 's/const candidates = isLocal \? \[WASM_LOCAL_URL\] : \[WASM_CDN_URL, WASM_LOCAL_URL\];/const forceLocal = process.env.NEXT_PUBLIC_WASM_CDN === "local";\n      const candidates = (isLocal || forceLocal) ? [WASM_LOCAL_URL] : [WASM_CDN_URL, WASM_LOCAL_URL];/' src/workers/overlap.worker.ts
fi
grep -q 'const forceLocal = process.env.NEXT_PUBLIC_WASM_CDN' src/workers/overlap.worker.ts \
  || { echo "WASM-Local-Patch in src/workers/overlap.worker.ts fehlgeschlagen." >&2; exit 1; }

echo ">>> Abhängigkeiten installieren (pnpm install --frozen-lockfile)"
pnpm install --frozen-lockfile

echo ">>> Produktions-Build (WASM lokal, kein jsDelivr)"
rm -rf .next
NEXT_PUBLIC_WASM_CDN=local NODE_OPTIONS="--max-old-space-size=3072" pnpm build
test -f .next/BUILD_ID || { echo ".next/BUILD_ID fehlt nach dem Build." >&2; exit 1; }
test -f public/wasm/manifold.wasm || { echo "public/wasm/manifold.wasm fehlt (copy-wasm)." >&2; exit 1; }
test -f public/wasm/replicad_single.wasm || { echo "public/wasm/replicad_single.wasm fehlt (copy-wasm)." >&2; exit 1; }
mkdir -p .next/cache

printf 'OPEN3DBUILDS_VERSION=%s\nINFRA_INSTALLER_VERSION=%s\n' "$VERSION" "$INSTALLER_VERSION" \
  > "$APP_DIR/.open3dbuilds-installer-version"

chown -R open3dbuilds:open3dbuilds "$APP_DIR"
echo ">>> Build fertig: $(du -sh "$APP_DIR" | cut -f1) in $APP_DIR"
SCRIPT
  msg_ok "App ${TARGET_VERSION} gebaut und bereit"
}

# ── systemd-Unit ────────────────────────────────────────────────────────────
setup_systemd_inner() {
  CURRENT_STAGE="systemd-Unit"
  ct_run "$APP_DIR" "$APP_PORT" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
APP_DIR="$1"; APP_PORT="$2"
mkdir -p /etc/systemd/system
cat > /etc/systemd/system/open3dbuilds.service <<UNIT
[Unit]
Description=open3dbuilds - AI parametric CAD workbench (Next.js)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=open3dbuilds
Group=open3dbuilds
WorkingDirectory=${APP_DIR}
Environment=NODE_ENV=production
Environment=NEXT_TELEMETRY_DISABLED=1
Environment=NEXT_PUBLIC_WASM_CDN=local
ExecStart=/usr/bin/node ${APP_DIR}/node_modules/next/dist/bin/next start -p ${APP_PORT} -H 0.0.0.0
Restart=always
RestartSec=3
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=${APP_DIR}/.next/cache
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX

[Install]
WantedBy=multi-user.target
UNIT
chmod 644 /etc/systemd/system/open3dbuilds.service
systemctl daemon-reload
systemctl enable open3dbuilds >/dev/null 2>&1 || true
systemctl restart open3dbuilds
SCRIPT
  msg_ok "systemd-Unit open3dbuilds aktiviert"
}

# ── Verifikation ────────────────────────────────────────────────────────────
verify() {
  CURRENT_STAGE="Verifikation"
  local i active=0 health=0 code="000" wm="000" wr="000" bridge="000" payload ok=1
  for (( i = 1; i <= 45; i++ )); do
    if pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
      active=1; break
    fi
    sleep 2
  done
  if (( active )); then
    msg_ok "Service ${SERVICE_NAME} ist aktiv"
  else
    msg_err "Service ${SERVICE_NAME} ist NICHT aktiv"
    ok=0
  fi

  for (( i = 1; i <= 90; i++ )); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
    [[ "$code" == "200" ]] && { health=1; break; }
    sleep 2
  done
  if (( health )); then
    msg_ok "Health-Check: http://${CT_IP}:${APP_PORT}/ → HTTP 200"
  else
    msg_err "Health-Check antwortet nach 180 s nicht (letzter HTTP-Code: ${code:-000})."
    ok=0
  fi

  if (( health )); then
    wm=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}/wasm/manifold.wasm" 2>/dev/null || true)
    wr=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}/wasm/replicad_single.wasm" 2>/dev/null || true)
    if [[ "$wm" == "200" && "$wr" == "200" ]]; then
      msg_ok "WASM-Kernel lokal erreichbar (/wasm/manifold.wasm ${wm}, /wasm/replicad_single.wasm ${wr})"
    else
      msg_err "WASM-Kernel nicht erreichbar (manifold=${wm}, replicad=${wr})."
      ok=0
    fi
    # Agent-Bridge darf von außen (nicht-localhost) NICHT erreichbar sein.
    payload='{}'
    bridge=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST \
      -H 'Content-Type: application/json' --data-binary "$payload" \
      "http://${CT_IP}:${APP_PORT}/api/bridge/session" 2>/dev/null || true)
    if [[ "$bridge" == "403" ]]; then
      msg_ok "Agent-Bridge von LAN-IP gesperrt (HTTP 403, nur localhost)"
    else
      msg_err "Agent-Bridge antwortet von LAN-IP mit HTTP ${bridge:-000} statt 403 – OPEN3DBUILDS_ALLOW_PUBLIC_BRIDGE prüfen."
      ok=0
    fi
  fi

  if (( ! ok )); then
    msg_info "---- Diagnose ----"
    pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l || true
    pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 100 --no-pager || true
    pct exec "$CTID" -- bash -c 'ss -ltnp 2>/dev/null | head -20' || true
    msg_err "Installation unvollständig – siehe Ausgabe oben."
    exit 1
  fi
}

# ── Summary ─────────────────────────────────────────────────────────────────
summary() {
  local cfg cores mem rootfs size st
  cfg=$(pct config "$CTID" 2>/dev/null || true)
  cores=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^cores:/ { print $2; exit }')
  mem=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^memory:/ { print $2; exit }')
  rootfs=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^rootfs:/ { print $2; exit }')
  size=$(printf '%s' "$rootfs" | sed -n 's/.*size=\([^,]*\).*/\1/p')
  st=${rootfs%%:*}

  printf '\n'
  msg_ok "${APP_NAME} wurde erfolgreich installiert."
  printf '  URL       : %shttp://%s:%s/%s\n' "$GN" "$CT_IP" "$APP_PORT" "$CL"
  printf '  Version   : %s (Upstream-Tag %s, %s)\n' "$TARGET_VERSION" "$TARGET_TAG" "$UPSTREAM_URL"
  printf '  Hostname  : %s\n' "$APP_SLUG"
  printf '  CTID      : %s\n' "$CTID"
  printf '  Ressourcen: %s vCPU, %s MB RAM, %s Disk' "${cores:-$CPU}" "${mem:-$RAM}" "${size:-${DISK}G}"
  [[ -n "$st" ]] && printf ' (%s)' "$st"
  printf '\n'
  printf '  Login     : keins – open3dbuilds ist zustandslos (BYOK-Key nur im Browser)\n'
  if [[ -n "$CT_PASSWORD" ]]; then
    printf '  Root-PW   : %s (wird im Klartext angezeigt – danach ändern!)\n' "$CT_PASSWORD"
  fi
  printf '  Update    : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --update --id %s\n' "$RAW_URL" "$CTID"
  printf '  Status    : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --status --id %s\n' "$RAW_URL" "$CTID"
  printf '  Entfernen : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --uninstall --id %s --yes\n' "$RAW_URL" "$CTID"
  printf '  Konsole   : pct enter %s\n' "$CTID"
  printf '\n'
  printf '%sHinweis:%s Kein Login/keine Rechteverwaltung – nur im LAN betreiben, nicht ins Internet stellen.\n' "$YW" "$CL"
  printf '  KI-Key (BYOK) wird erst in der Web-UI unter „API Key" gesetzt (localStorage, 18 Anbieter + Ollama).\n'
  printf '  Ohne Key: Beispiele, Slider, Replicad-Editor, Physik, Druckprüfung, Import/Export funktionieren trotzdem.\n'
}

# ── Update ──────────────────────────────────────────────────────────────────
resolve_existing_ctid() {
  [[ -n "$CTID" ]] && return 0
  local id
  id=$(find_ct_by_hostname)
  if [[ -n "$id" ]]; then
    CTID="$id"
    msg_info "Container ${CTID} (${APP_SLUG}) automatisch gefunden"
    return 0
  fi
  if (( NON_INTERACTIVE )); then
    die "Kein Container für '${APP_SLUG}' gefunden – --id <CTID> setzen."
  fi
  local input=""
  printf 'Container-ID der bestehenden Installation: '
  read -r input || true
  [[ -n "$input" ]] || die "Keine Container-ID angegeben."
  CTID="$input"
}

install_update_inner() {
  CURRENT_STAGE="Update-Build"
  ct_run "$APP_DIR" "$TARGET_VERSION" "$TARGET_TAG" "$INSTALLER_VERSION" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive
export HOME=/root
export NEXT_TELEMETRY_DISABLED=1
APP_DIR="$1"; VERSION="$2"; TAG="$3"; INSTALLER_VERSION="$4"
cd "$APP_DIR"

# Der Build-Ordner gehört dem Dienstuser open3dbuilds; als root verweigert Git
# sonst den Zugriff (detected dubious ownership, Exit 128).
if ! git config --global --get-all safe.directory 2>/dev/null | grep -qxF "$APP_DIR"; then
  git config --global --add safe.directory "$APP_DIR"
fi

echo ">>> Wechsle auf ${TAG}"
git fetch --depth 1 origin "+refs/tags/${TAG}:refs/tags/${TAG}"
git -c advice.detachedHead=false checkout -f "$TAG"

if ! grep -q 'const forceLocal = process.env.NEXT_PUBLIC_WASM_CDN' src/workers/overlap.worker.ts; then
  perl -0pi -e 's/const candidates = isLocal \? \[WASM_LOCAL_URL\] : \[WASM_CDN_URL, WASM_LOCAL_URL\];/const forceLocal = process.env.NEXT_PUBLIC_WASM_CDN === "local";\n      const candidates = (isLocal || forceLocal) ? [WASM_LOCAL_URL] : [WASM_CDN_URL, WASM_LOCAL_URL];/' src/workers/overlap.worker.ts
fi
grep -q 'const forceLocal = process.env.NEXT_PUBLIC_WASM_CDN' src/workers/overlap.worker.ts \
  || { echo "WASM-Local-Patch in src/workers/overlap.worker.ts fehlgeschlagen." >&2; exit 1; }

echo ">>> Abhängigkeiten installieren (pnpm install --frozen-lockfile)"
pnpm install --frozen-lockfile

echo ">>> Produktions-Build (WASM lokal)"
rm -rf .next
NEXT_PUBLIC_WASM_CDN=local NODE_OPTIONS="--max-old-space-size=3072" pnpm build
test -f .next/BUILD_ID || { echo ".next/BUILD_ID fehlt nach dem Build." >&2; exit 1; }
mkdir -p .next/cache

printf 'OPEN3DBUILDS_VERSION=%s\nINFRA_INSTALLER_VERSION=%s\n' "$VERSION" "$INSTALLER_VERSION" \
  > "$APP_DIR/.open3dbuilds-installer-version"
chown -R open3dbuilds:open3dbuilds "$APP_DIR"
echo ">>> Update-Build fertig"
SCRIPT
}

update_script() {
  CURRENT_STAGE="Update"
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  if ! container_running; then
    msg_info "Starte gestoppten Container ${CTID}"
    pct start "$CTID"
  fi
  wait_for_container

  local ver_raw current_ver
  ver_raw=$(pct exec "$CTID" -- cat "$APP_DIR/.open3dbuilds-installer-version" 2>/dev/null || true)
  [[ -n "$ver_raw" ]] || die "Keine open3dbuilds-Installation in CT ${CTID} (${APP_DIR}/.open3dbuilds-installer-version fehlt)."
  current_ver=$(printf '%s\n' "$ver_raw" | LC_ALL=C awk -F= '/^OPEN3DBUILDS_VERSION=/ { print $2; exit }')
  current_ver="${current_ver:-unbekannt}"

  TARGET_VERSION=$(resolve_target_version)
  [[ -n "$TARGET_VERSION" ]] || TARGET_VERSION="$FALLBACK_VERSION"
  TARGET_TAG="v${TARGET_VERSION}"
  msg_info "Version: ${current_ver} → ${TARGET_VERSION}"

  if [[ "$current_ver" == "$TARGET_VERSION" ]] && pct exec "$CTID" -- test -f "$APP_DIR/.next/BUILD_ID" 2>/dev/null; then
    msg_ok "Bereits auf Version ${TARGET_VERSION} – kein Neubau nötig."
    setup_systemd_inner
    verify
    summary
    msg_ok "Update abgeschlossen (keine Änderung)."
    return 0
  fi

  local old_env_hash="" new_env_hash=""
  if pct exec "$CTID" -- test -f "$APP_DIR/.env" 2>/dev/null; then
    old_env_hash=$(pct exec "$CTID" -- sha256sum "$APP_DIR/.env" 2>/dev/null | LC_ALL=C awk '{print $1}')
  fi

  install_update_inner

  if [[ -n "$old_env_hash" ]]; then
    new_env_hash=$(pct exec "$CTID" -- sha256sum "$APP_DIR/.env" 2>/dev/null | LC_ALL=C awk '{print $1}')
    if [[ "$new_env_hash" == "$old_env_hash" ]]; then
      msg_ok "Konfiguration/Daten unverändert erhalten (.env-Hash gleich)"
    else
      msg_err "Konfiguration/Daten haben sich geändert (.env-Hash unterschiedlich) – bitte prüfen."
      exit 1
    fi
  else
    msg_info "Serverseitig keine Konfiguration/Daten vorhanden (BYOK/Projekte liegen im Browser)."
  fi

  setup_systemd_inner
  verify
  summary
  msg_ok "Update abgeschlossen."
}

# ── Status ──────────────────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  resolve_existing_ctid
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  local state="stopped" svc="inactive" code="000" ver="unbekannt" ip="" ver_raw=""
  container_running && state="running"
  if [[ "$state" == "running" ]]; then
    pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null && svc="active" || true
    ip=$(get_ct_ip "$CTID")
    if [[ -n "$ip" ]]; then
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${ip}:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
      [[ -n "$code" ]] || code="000"
    fi
    ver_raw=$(pct exec "$CTID" -- cat "$APP_DIR/.open3dbuilds-installer-version" 2>/dev/null || true)
    if [[ -n "$ver_raw" ]]; then
      ver=$(printf '%s\n' "$ver_raw" | LC_ALL=C awk -F= '/^OPEN3DBUILDS_VERSION=/ { print $2; exit }')
      [[ -n "$ver" ]] || ver="unbekannt"
    fi
  fi

  printf '  Container : %s (%s)\n' "$CTID" "$APP_SLUG"
  printf '  Zustand   : %s\n' "$state"
  printf '  Service   : %s (%s)\n' "$svc" "$SERVICE_NAME"
  printf '  IP        : %s\n' "${ip:-<keine>}"
  printf '  HTTP      : %s → http://%s:%s/\n' "$code" "${ip:-<ip>}" "$APP_PORT"
  printf '  Version   : %s\n' "$ver"
  [[ "$state" == "running" && "$svc" == "active" && "$code" == "200" ]] || exit 1
}

# ── Uninstall ───────────────────────────────────────────────────────────────
uninstall_script() {
  CURRENT_STAGE="Uninstall"
  resolve_existing_ctid
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  if (( ! ASSUME_YES )); then
    if (( NON_INTERACTIVE )); then
      die "Uninstall im non-interactive Modus benötigt --yes."
    fi
    local answer=""
    printf 'Container %s (%s) inkl. App wirklich löschen? [j/N]: ' "$CTID" "$APP_NAME"
    read -r answer || true
    [[ "$answer" =~ ^[jJyY]$ ]] || { msg_info "Abgebrochen."; exit 0; }
  fi
  if container_running; then
    # PVE 9 kennt bei `pct stop` kein --timeout (nur `pct shutdown`); stop beendet sofort.
    pct stop "$CTID" || true
    local wait_i=0
    while container_running && (( wait_i < 15 )); do
      sleep 1
      wait_i=$((wait_i + 1))
    done
  fi
  pct destroy "$CTID" --purge
  msg_ok "Container ${CTID} (${APP_NAME}) entfernt."
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <Prompt> <Default> <Zielvariable>
  local prompt=$1 default=$2 __var=$3 answer=""
  if (( NON_INTERACTIVE )); then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer || true
  else
    read -erp "${prompt}: " answer || true
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}
ask_yes_no() { # <Prompt> <Default y|n>
  local prompt=$1 default=${2:-n} answer=""
  if (( NON_INTERACTIVE )); then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} [j/N]: " answer || true
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}

interactive_prompts() {
  (( NON_INTERACTIVE )) && return 0
  local input
  while true; do
    ask "Container-ID" "$CTID" input
    if ! validate_id_format "$input"; then continue; fi
    if ct_exists "$input" || qm_exists "$input"; then
      msg_err "ID $input ist bereits belegt."
      continue
    fi
    CTID="$input"
    break
  done
  ask "CPU-Kerne" "$CPU" CPU
  ask "RAM in MB" "$RAM" RAM
  ask "Disk in GB" "$DISK" DISK
  if ask_yes_no "Unprivileged Container (empfohlen)?" y; then UNPRIV=1; else UNPRIV=0; msg_warn "Privileged Container – mehr Host-Angriffsfläche."; fi
  ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
  if [[ -n "$STATIC_IP" ]]; then ask "Gateway" "$GATEWAY" GATEWAY; fi
  ask "Root-Passwort für den Container (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_secret 18)
  # Validierung der interaktiv geänderten Werte über OPT_*-Variablen
  OPT_ID="$CTID"; OPT_CORES="$CPU"; OPT_MEMORY="$RAM"; OPT_DISK="$DISK"
  OPT_UNPRIV="$UNPRIV"; OPT_IP="$STATIC_IP"; OPT_GATEWAY="$GATEWAY"
  OPT_CT_PASSWORD="$CT_PASSWORD"
  CTID=""
  apply_runtime_defaults
  validate_options install || exit 1
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  parse_args "$@"
  require_root
  require_pve
  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
  exec > >(tee "$LOG_FILE") 2>&1
  if (( DEBUG )); then set -x; fi
  TMP_DIR=$(mktemp -d)
  trap cleanup EXIT
  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  apply_runtime_defaults
  msg_info "${APP_NAME}-Installer ${INSTALLER_VERSION} (Log: ${LOG_FILE})"

  case "$ACTION" in
    status)
      validate_options update || exit 1
      status_script
      exit 0
      ;;
    uninstall)
      validate_options update || exit 1
      uninstall_script
      exit 0
      ;;
    update)
      validate_options update || exit 1
      resolve_existing_ctid
      validate_id_format "$CTID" || exit 1
      update_script
      exit 0
      ;;
  esac

  # Installations-Pfad: bestehenden eigenen CT finden oder neue ID wählen
  if [[ -n "$CTID" ]]; then
    validate_id_format "$CTID" || exit 1
    if ct_exists "$CTID" || qm_exists "$CTID"; then
      if ct_exists "$CTID" && [[ "$(pct_hostname "$CTID")" == "$APP_SLUG" ]]; then
        : # eigener CT → unten behandelt
      else
        die "ID ${CTID} ist bereits belegt (CT/VM) – bitte andere --id wählen."
      fi
    fi
  else
    local existing
    existing=$(find_ct_by_hostname)
    if [[ -n "$existing" ]]; then
      CTID="$existing"
      msg_info "Bestehende Installations-Container ${CTID} (${APP_SLUG}) gefunden"
    else
      CTID=$(next_free_id)
    fi
  fi

  if ct_exists "$CTID"; then
    if (( FORCE )); then
      if (( ! ASSUME_YES )) && (( ! NON_INTERACTIVE )); then
        ask_yes_no "Container ${CTID} inkl. Daten löschen und neu installieren?" n || { msg_info "Abgebrochen."; exit 0; }
      elif (( NON_INTERACTIVE && ! ASSUME_YES )); then
        die "--force im non-interactive Modus benötigt --yes."
      fi
      local forced_id="$CTID"
      pct stop "$CTID" 2>/dev/null || true
      local wait_i=0
      while container_running && (( wait_i < 15 )); do
        sleep 1
        wait_i=$((wait_i + 1))
      done
      pct destroy "$CTID" --purge
      msg_ok "Alter Container ${forced_id} entfernt – Neuinstallation folgt."
      CTID="$forced_id"
    else
      msg_warn "Container ${CTID} existiert bereits."
      if (( NON_INTERACTIVE )) || ask_yes_no "Update von ${APP_NAME} in ${CTID} durchführen?" y; then
        validate_options update || exit 1
        update_script
        exit 0
      fi
      msg_info "Kein Update gewünscht – beende."
      exit 0
    fi
  fi

  interactive_prompts
  validate_options install || exit 1
  CT_PASSWORD="${CT_PASSWORD:-$(gen_secret 18)}"
  TARGET_VERSION=$(resolve_target_version)
  [[ -n "$TARGET_VERSION" ]] || TARGET_VERSION="$FALLBACK_VERSION"
  TARGET_TAG="v${TARGET_VERSION}"
  msg_info "Upstream-Version: ${TARGET_VERSION} (Tag ${TARGET_TAG})"

  select_storage
  select_template
  create_container
  wait_for_container

  install_inner
  setup_systemd_inner
  verify
  summary
}

main "$@"
