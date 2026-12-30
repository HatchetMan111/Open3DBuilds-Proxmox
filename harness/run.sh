#!/usr/bin/env bash
# =============================================================================
#  🧊 Open3DBuilds-Proxmox – Mock-Harness
#  Testet install/open3dbuilds.sh gegen eine gemockte Proxmox- und
#  Container-Umgebung (unshare -r, Fake-Binaries für Host + CT).
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/open3dbuilds.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

MK=$(mktemp -d /tmp/open3dbuilds-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
  if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi
}
trap cleanup EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
MOCKS="$MK/mocks-inner"
CASES="$MK/cases"
FIX="$MK/fixtures"
CT_IP="10.120.5.42"
VERBOSE="${HARNESS_VERBOSE:-0}"
mkdir -p "$HS/templates" "$HOSTBIN" "$MOCKS" "$CASES" "$FIX" "$MK/etc/apt/sources.list.d" \
         "$MK/etc/systemd/system" "$MK/opt" "$MK/var/log" "$MK/root" "$MK/tmp" \
         "$MK/usr/bin" "$MK/usr/local/bin"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; CASE_N=0
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }
t()    { CASE_N=$((CASE_N + 1)); CUR_NAME="$1"; CUR_DIR="$CASES/case.$(printf %02d "$CASE_N")"; mkdir -p "$CUR_DIR"; }

assert_exit() {
  local want="$1" got="$2"
  if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
  else fail "exit=$got, erwartet $want"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_nonzero() {
  local got="$1"
  if [[ "$got" != "0" ]]; then pass "exit=$got (≠0, erwartet)"
  else fail "exit=0, Fehler erwartet"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
  else fail "Ausgabe enthält NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_no_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
  else pass "Ausgabe enthält nicht: $1"; fi
}
assert_out_re() {
  if /bin/grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe matcht: $1"
  else fail "Ausgabe matcht NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_file() {
  if [[ -f "$1" ]]; then pass "Datei: ${1#"$MK"}"
  else fail "Datei fehlt: ${1#"$MK"}"; fi
}
assert_no_file() {
  if [[ ! -e "$1" ]]; then pass "Datei fehlt (korrekt): ${1#"$MK"}"
  else fail "Datei existiert (sollte nicht): ${1#"$MK"}"; fi
}
assert_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
  else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_no_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
  else pass "$(basename "$1") enthält nicht (korrekt): $2"; fi
}
assert_calls() {
  local want="$1" needle="$2" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
  else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_no_calls() {
  local needle="$1" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "$got" -eq 0 ]]; then pass "Calls 0: $needle"
  else fail "Calls >0 (unerwartet): $needle (ist $got)"; fi
}
assert_call_count() {
  local want="$1" needle="$2" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "$got" -eq "$want" ]]; then pass "Calls =$want: $needle"
  else fail "Calls =$got, erwartet $want: $needle"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
dump_case() {
  echo "---- out.log ($CUR_NAME) ----"; tail -n 120 "$CUR_DIR/out.log" 2>/dev/null
  echo "---- calls.log ----"; tail -n 80 "$HS/calls.log" 2>/dev/null
}

# ── Fixtures (Upstream-Dateien für gemockten Git-Clone) ─────────────────────
cat > "$FIX/package.json" <<'JSON'
{
  "name": "open3dbuilds",
  "version": "1.0.0",
  "private": true,
  "scripts": {
    "build": "node scripts/copy-wasm.mjs && next build",
    "start": "next start"
  }
}
JSON
cat > "$FIX/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
cat > "$FIX/overlap.worker.ts" <<'TS'
/// <reference lib="webworker" />
const WASM_CDN_URL = "https://cdn.jsdelivr.net/npm/manifold-3d@3.5.5/manifold.wasm";
const WASM_LOCAL_URL = "/wasm/manifold.wasm";

async function ensureOverlapManifold(): Promise<number> {
  const host = typeof self !== "undefined" && self.location ? self.location.hostname : "";
  const isLocal = host === "localhost" || host === "127.0.0.1" || host === "[::1]";
  const candidates = isLocal ? [WASM_LOCAL_URL] : [WASM_CDN_URL, WASM_LOCAL_URL];
  return candidates.length;
}
TS

# ── Host-Mocks ──────────────────────────────────────────────────────────────
cat > "$HOSTBIN/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$HOSTBIN/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
  printf '"%s"\n' "$(cat "$HS/nextid" 2>/dev/null || echo 150)"
  exit 0
fi
exit 0
EOF

cat > "$HOSTBIN/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
case "${1:-}" in
  list) printf '      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n'; cat "$HS/qm_list" 2>/dev/null; exit 0 ;;
  status) if /bin/grep -qE "^[[:space:]]*${2:-}[[:space:]]" "$HS/qm_list" 2>/dev/null; then exit 0; else exit 2; fi ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
cat "$HS/pvesm_rows"
EOF

cat > "$HOSTBIN/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
  update) exit 0 ;;
  available) cat "$HS/pveam_available"; exit 0 ;;
  list)
    for f in "$HS/templates"/*; do
      [[ -e "$f" ]] || continue
      printf 'local:vztmpl/%s  123.93MB\n' "$(basename "$f")"
    done
    exit 0 ;;
  download)
    [[ -f "$HS/download_fail" ]] && exit 1
    touch "$HS/templates/$(basename "${*: -1}")"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
if [[ "${1:-}" == "--print-architecture" ]]; then
  cat "$HARNESS_STATE/arch" 2>/dev/null || echo amd64
fi
exit 0
EOF

cat > "$HOSTBIN/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
shift || true; shift || true

case "$cmd" in
  list)
    printf 'VMID       Status     Lock Name\n'
    cat "$HS/ct_list" 2>/dev/null
    exit 0 ;;
  status)
    f="$HS/ct_${id}.status"
    [[ -f "$f" ]] || exit 2
    echo "status: $(cat "$f")"; exit 0 ;;
  config)
    [[ -f "$HS/ct_${id}.status" ]] || exit 2
    echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
    echo "cores: $(cat "$HS/ct_${id}.cores" 2>/dev/null || echo 2)"
    echo "memory: $(cat "$HS/ct_${id}.memory" 2>/dev/null || echo 4096)"
    echo "swap: $(cat "$HS/ct_${id}.swap" 2>/dev/null || echo 2048)"
    echo "onboot: $(cat "$HS/ct_${id}.onboot" 2>/dev/null || echo 0)"
    echo "unprivileged: $(cat "$HS/ct_${id}.unpriv" 2>/dev/null || echo 1)"
    echo "features: $(cat "$HS/ct_${id}.features" 2>/dev/null || echo nesting=1,keyctl=1)"
    echo "rootfs: $(cat "$HS/ct_${id}.rootfs" 2>/dev/null || echo local-lvm:vm-$id-disk-0,size=12G)"
    echo "description: $(cat "$HS/ct_${id}.description" 2>/dev/null || echo open3dbuilds)"
    exit 0 ;;
  set)
    prev=""
    for a in "$@"; do
      case "$a" in
        --onboot) prev="onboot" ;;
        --memory) prev="memory" ;;
        --cores) prev="cores" ;;
        --delete) prev="delete" ;;
        *)
          case "$prev" in
            onboot) echo "$a" > "$HS/ct_${id}.onboot" ;;
            memory) echo "$a" > "$HS/ct_${id}.memory" ;;
            cores) echo "$a" > "$HS/ct_${id}.cores" ;;
          esac
          prev=""
          ;;
      esac
    done
    exit 0 ;;
  create)
    if [[ -f "$HS/create_fail" ]]; then echo "mock: pct create fehlgeschlagen" >&2; exit 255; fi
    tmpl="$1"; shift
    tmpl_base="${tmpl##*/}"
    if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
      echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
    fi
    hostname="ct-$id"; rootfs="local-lvm:vm-$id-disk-0,size=12G"; cores=2; memory=4096
    swap=2048; net0=""; unpriv=1; features=""; desc=""; startflag=0; password=""
    prev=""
    for a in "$@"; do
      case "$prev" in
        --hostname) hostname="$a" ;;
        --cores) cores="$a" ;;
        --memory) memory="$a" ;;
        --swap) swap="$a" ;;
        --rootfs) st="${a%%:*}"; sz="${a##*:}"; rootfs="${st}:vm-${id}-disk-0,size=${sz}G" ;;
        --net0) net0="$a" ;;
        --unprivileged) unpriv="$a" ;;
        --features) features="$a" ;;
        --description) desc="$a" ;;
        --start) startflag="$a" ;;
        --password) password="$a" ;;
      esac
      prev="$a"
    done
    { echo "TEMPLATE=$tmpl"; printf 'ARGS=%s\n' "$*"; } > "$HS/ct_${id}.create"
    echo "$hostname" > "$HS/ct_${id}.hostname"
    echo "$cores" > "$HS/ct_${id}.cores"
    echo "$memory" > "$HS/ct_${id}.memory"
    echo "$swap" > "$HS/ct_${id}.swap"
    echo "$rootfs" > "$HS/ct_${id}.rootfs"
    echo "$net0" > "$HS/ct_${id}.net0"
    echo "$unpriv" > "$HS/ct_${id}.unpriv"
    echo "$features" > "$HS/ct_${id}.features"
    echo "$desc" > "$HS/ct_${id}.description"
    echo "$password" > "$HS/ct_${id}.password"
    echo "0" > "$HS/ct_${id}.onboot"
    if [[ "$startflag" == "1" ]]; then
      echo "running" > "$HS/ct_${id}.status"
      echo "$id running $hostname" >> "$HS/ct_list"
    else
      echo "stopped" > "$HS/ct_${id}.status"
      echo "$id stopped $hostname" >> "$HS/ct_list"
    fi
    if [[ "$net0" =~ ip=([0-9.]+)/([0-9]+) ]]; then
      echo "${BASH_REMATCH[1]}" > "$HS/ct_ip"
    fi
    c=$(cat "$HS/create_count" 2>/dev/null || echo 0); echo $((c + 1)) > "$HS/create_count"
    exit 0 ;;
  start)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo "running" > "$HS/ct_${id}.status"
    /bin/sed -i "s|^$id .*|$id running $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
    exit 0 ;;
  stop)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    # PVE 9 kennt kein --timeout bei `pct stop` – echte CLI lehnt das mit Exit 255 ab.
    if (( $# > 0 )); then echo "mock: Unknown option: $1 / 400 unable to parse option" >&2; exit 255; fi
    echo "stopped" > "$HS/ct_${id}.status"
    /bin/sed -i "s|^$id .*|$id stopped $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
    rm -f "$HS/svc_open3dbuilds.active" "$HS/app_running"
    exit 0 ;;
  destroy)
    /bin/sed -i "/^$id /d" "$HS/ct_list"
    rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname \
          "$HS/ct_${id}".onboot "$HS/ct_${id}".cores "$HS/ct_${id}".memory \
          "$HS/ct_${id}".swap "$HS/ct_${id}".rootfs "$HS/ct_${id}".net0 \
          "$HS/ct_${id}".unpriv "$HS/ct_${id}".features "$HS/ct_${id}".description \
          "$HS/ct_${id}".password
    rm -f "$HS/svc_open3dbuilds.active" "$HS/app_running"
    exit 0 ;;
  exec)
    [[ "${1:-}" == "--" ]] && shift
    if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
      echo "mock: CT $id läuft nicht" >&2
      echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
      exit 255
    fi
    if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwingt Fehler" >&2; exit 255; fi
    rewrite_path() {
      local a="$1"
      case "$a" in "$MK"/*|"$MK") printf '%s' "$a"; return ;; esac
      a="${a//\/tmp\//$MK/tmp/}"
      a="${a//\/var\/log\//$MK/var/log/}"
      a="${a//\/etc\//$MK/etc/}"
      a="${a//\/root\//$MK/root/}"
      a="${a//\/usr\/local\//$MK/usr/local/}"
      a="${a//\/usr\/bin\//$MK/usr/bin/}"
      a="${a//\/opt\/open3dbuilds/$MK/opt/open3dbuilds}"
      printf '%s' "$a"
    }
    newargs=()
    for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
    exec env -i PATH="$MK/mocks-inner:$MK/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" MKROOT="$MK" HOME=/root TERM=dumb LANG=C.UTF-8 "${newargs[@]}"
    ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
orig="$*"
outfile=""; writefmt=""; data=""; url=""
while (( $# > 0 )); do
  case "$1" in
    -o|--output) outfile="${2:-}"; shift 2 ;;
    -w|--write-out) writefmt="${2:-}"; shift 2 ;;
    --max-time|-m|--connect-timeout|--retry|--retry-delay|-H|--header)
      shift 2 ;;
    --data-binary|--data|--data-raw|-d) data="${2:-}"; shift 2 ;;
    -X|--request) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "curl $orig" >> "$HS/calls.log" 2>/dev/null || true
emit_body() {
  if [[ -n "$outfile" ]]; then
    [[ "$outfile" != "/dev/null" ]] && printf '%s' "$1" > "$outfile"
  else
    printf '%s' "$1"
  fi
}
emit_code() { if [[ "$writefmt" == *http_code* ]]; then printf '%s' "$1"; fi; }

case "$url" in
  https://api.github.com/repos/open3dbuilds/open3dbuilds/releases/latest)
    if [[ -f "$HS/release_fail" ]]; then emit_code 404; exit 22; fi
    tag=$(cat "$HS/latest_tag" 2>/dev/null || echo 1.0.0)
    emit_body "{\"tag_name\":\"v${tag}\"}"
    emit_code 200
    exit 0 ;;
  https://api.github.com/repos/open3dbuilds/open3dbuilds/tags)
    if [[ -f "$HS/tags_fail" ]]; then emit_code 000; exit 22; fi
    if [[ -f "$HS/tags_json" ]]; then cat "$HS/tags_json"; else printf '[{"name":"v%s"}]' "$(cat "$HS/latest_tag" 2>/dev/null || echo 1.0.0)"; fi
    exit 0 ;;
esac
if [[ "$url" =~ ^http://[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:8805/?$ ]]; then
  if [[ -f "$HS/health_fail" || ! -f "$HS/app_running" ]]; then emit_code 000; exit 7; fi
  emit_body '<!doctype html><html><head><title>open3dbuilds</title></head><body></body></html>'
  emit_code 200; exit 0
fi
if [[ "$url" =~ ^http://[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:8805/wasm/manifold\.wasm$ ]]; then
  if [[ -f "$HS/wasm_fail" || ! -f "$HS/app_running" ]]; then emit_code 404; exit 0; fi
  emit_body 'wasm-manifold'; emit_code 200; exit 0
fi
if [[ "$url" =~ ^http://[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:8805/wasm/replicad_single\.wasm$ ]]; then
  if [[ -f "$HS/wasm_fail" || ! -f "$HS/app_running" ]]; then emit_code 404; exit 0; fi
  emit_body 'wasm-replicad'; emit_code 200; exit 0
fi
if [[ "$url" =~ ^http://[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:8805/api/bridge/session$ ]]; then
  if [[ -f "$HS/bridge_open" ]]; then emit_code 200; exit 0; fi
  emit_code 403; exit 0
fi
echo "curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

# ── Inner-Container-Mocks ───────────────────────────────────────────────────
cat > "$MOCKS/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MOCKS/apt-get" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "apt-get $*" >> "$HS/calls.log"
args=()
while (( $# > 0 )); do
  case "$1" in
    -o) shift 2 ;;
    -y|-qq|-q) shift ;;
    *) args+=("$1"); shift ;;
  esac
done
sub="${args[0]:-}"
if [[ "$sub" == "update" ]]; then
  [[ -f "$HS/apt_update_fail" ]] && exit 100
  exit 0
fi
if [[ "$sub" == "install" ]]; then
  [[ -f "$HS/apt_install_fail" ]] && exit 100
  for a in "${args[@]:1}"; do
    echo "$a" >> "$HS/installed_pkgs"
    case "$a" in
      nodejs)
        echo "v22.20.0" > "$HS/node_version"
        touch "$HS/node_pkg_installed" ;;
    esac
  done
  exit 0
fi
exit 0
EOF

cat > "$MOCKS/dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "--print-architecture" ]]; then
  echo amd64
  exit 0
fi
if [[ "${1:-}" == "-s" ]]; then
  if [[ "${2:-}" == "nodejs" && -f "$HS/node_pkg_installed" ]]; then exit 0; fi
  exit 1
fi
exit 0
EOF

cat > "$MOCKS/curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "inner-curl $*" >> "$HS/calls.log"
outfile=""; url=""
while (( $# > 0 )); do
  case "$1" in
    -o|--output) outfile="${2:-}"; shift 2 ;;
    --retry|--retry-delay|--max-time|-m|-H|--header) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
case "$url" in
  https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key)
    body="-----BEGIN PGP PUBLIC KEY BLOCK-----
MOCK
-----END PGP PUBLIC KEY BLOCK-----"
    if [[ -n "$outfile" ]]; then printf '%s\n' "$body" > "$outfile"; else printf '%s\n' "$body"; fi
    exit 0 ;;
esac
echo "inner-curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

cat > "$MOCKS/gpg" <<'EOF'
#!/usr/bin/env bash
set -u
out=""
while (( $# > 0 )); do
  case "$1" in
    -o|--output) out="${2:-}"; shift 2 ;;
    *) shift ;;
  esac
done
if [[ -n "$out" ]]; then cat > "$out"; else cat > /dev/null; fi
exit 0
EOF

cat > "$MOCKS/id" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-u" && "${2:-}" == "open3dbuilds" ]]; then
  if [[ -f "$HS/user_exists" ]]; then echo "999"; exit 0; fi
  exit 1
fi
exit 0
EOF

cat > "$MOCKS/useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
touch "$HS/user_exists"
exit 0
EOF

cat > "$MOCKS/chown" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log"
exit 0
EOF

cat > "$MOCKS/node" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-v" || "${1:-}" == "--version" ]]; then
  cat "$HS/node_version" 2>/dev/null || echo "v22.20.0"
  exit 0
fi
exit 0
EOF

cat > "$MOCKS/npm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"; MK="$(dirname "$HS")"
echo "npm $*" >> "$HS/calls.log"
case "${1:-}" in
  install)
    ln -sf "$MK/mock-pnpm" "$MK/mocks-inner/pnpm"
    touch "$HS/pnpm_installed"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MK/mock-pnpm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pnpm $*" >> "$HS/calls.log"
sub="${1:-}"
case "$sub" in
  --version|-v) echo "10.33.2"; exit 0 ;;
  install)
    [[ -f "$HS/pnpm_install_fail" ]] && { echo "mock: pnpm install fehlgeschlagen" >&2; exit 1; }
    d="$PWD"
    mkdir -p "$d/node_modules/next/dist/bin" "$d/public/wasm"
    : > "$d/node_modules/next/dist/bin/next"
    printf 'wasm-manifold' > "$d/public/wasm/manifold.wasm"
    printf 'wasm-replicad' > "$d/public/wasm/replicad_single.wasm"
    exit 0 ;;
  build)
    [[ -f "$HS/pnpm_build_fail" ]] && { echo "mock: pnpm build fehlgeschlagen" >&2; exit 1; }
    d="$PWD"
    mkdir -p "$d/.next"
    echo "build-mock" > "$d/.next/BUILD_ID"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MOCKS/git" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"; MK="$(dirname "$HS")"
echo "git $*" >> "$HS/calls.log"
dir="$PWD"
while [[ "${1:-}" == "-C" ]]; do dir="$2"; shift 2; done
while [[ "${1:-}" == "-c" ]]; do shift 2; done
sub="${1:-}"; shift || true
case "$sub" in
  clone)
    branch=""
    while (( $# > 0 )); do
      case "$1" in
        --depth) shift 2 ;;
        --branch) branch="$2"; shift 2 ;;
        -*) shift ;;
        *) break ;;
      esac
    done
    dest="${2:-}"
    mkdir -p "$dest/src/workers" "$dest/.git"
    cp "$MK/fixtures/package.json" "$dest/package.json"
    cp "$MK/fixtures/pnpm-lock.yaml" "$dest/pnpm-lock.yaml"
    cp "$MK/fixtures/overlap.worker.ts" "$dest/src/workers/overlap.worker.ts"
    echo "$branch" > "$dest/.git_tag"
    exit 0 ;;
  describe)
    if [[ -f "$dir/.git_tag" ]]; then cat "$dir/.git_tag"; else echo "v0.0.0"; fi
    exit 0 ;;
  fetch)
    [[ -f "$HS/git_fetch_fail" ]] && { echo "mock: git fetch fehlgeschlagen" >&2; exit 128; }
    exit 0 ;;
  checkout)
    tag="${*: -1}"
    echo "$tag" > "$dir/.git_tag"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MOCKS/systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "systemctl $*" >> "$HS/calls.log"
sub="${1:-}"; shift || true
quiet=0; svc=""
for a in "$@"; do
  case "$a" in
    --quiet|-q|--now|--no-pager|-l) [[ "$a" == "--quiet" || "$a" == "-q" ]] && quiet=1 ;;
    -*) ;;
    *) [[ -z "$svc" ]] && svc="$a" ;;
  esac
done
svc="${svc%.service}"
start_unit() {
  [[ -n "$svc" ]] || return 0
  if [[ "$svc" == "open3dbuilds" ]]; then
    if [[ -f "$HS/systemctl_fail" ]]; then echo "mock: systemctl start open3dbuilds fehlgeschlagen" >&2; return 1; fi
    touch "$HS/app_running"
  fi
  touch "$HS/svc_${svc}.active"
}
stop_unit() {
  [[ -n "$svc" ]] || return 0
  rm -f "$HS/svc_${svc}.active"
  if [[ "$svc" == "open3dbuilds" ]]; then rm -f "$HS/app_running"; fi
}
case "$sub" in
  daemon-reload) exit 0 ;;
  enable) echo "$svc" >> "$HS/enabled_units"; exit 0 ;;
  start) start_unit; exit $? ;;
  stop) stop_unit; exit 0 ;;
  restart) stop_unit; start_unit; echo "restart $svc" >> "$HS/restarts.log"; exit $? ;;
  is-active)
    if [[ -f "$HS/svc_${svc}.active" ]]; then (( quiet )) || echo "active"; exit 0; fi
    (( quiet )) || echo "inactive"; exit 3 ;;
  is-enabled) exit 0 ;;
  status) echo "mock: ${svc:-unknown} active (mock)"; exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MOCKS/ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
ipaddr=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
if [[ "${1:-}" == "-4" ]]; then
  echo "2: eth0    inet ${ipaddr}/24 brd 10.120.5.255 scope global eth0"
  exit 0
fi
echo "1: lo: <LOOPBACK,UP> inet 127.0.0.1/8"
echo "2: eth0: <BROADCAST,MULTICAST,UP> inet ${ipaddr}/24"
EOF

cat > "$MOCKS/hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-I" ]]; then cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42; else echo open3dbuilds; fi
exit 0
EOF

cat > "$MOCKS/timedatectl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MOCKS/journalctl" <<'EOF'
#!/usr/bin/env bash
echo "-- mock journalctl --"
exit 0
EOF

cat > "$MOCKS/ss" <<'EOF'
#!/usr/bin/env bash
echo "LISTEN 0 511 0.0.0.0:8805 0.0.0.0:*"
exit 0
EOF

chmod +x "$HOSTBIN"/mock-* "$MOCKS"/* "$MK/mock-pnpm"
ln -sf "$HOSTBIN/mock-curl"  "$HOSTBIN/curl"
ln -sf "$HOSTBIN/mock-pct"   "$HOSTBIN/pct"
ln -sf "$HOSTBIN/mock-qm"    "$HOSTBIN/qm"
ln -sf "$HOSTBIN/mock-pvesh" "$HOSTBIN/pvesh"
ln -sf "$HOSTBIN/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$HOSTBIN/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$HOSTBIN/mock-dpkg"  "$HOSTBIN/dpkg"
ln -sf "$HOSTBIN/mock-sleep" "$HOSTBIN/sleep"

# ── State-Reset ─────────────────────────────────────────────────────────────
reset_state() {
  rm -rf "$HS" "${MK:?}/opt" "${MK:?}/etc/systemd/system" "${MK:?}/etc/apt" \
         "${MK:?}/var/log" "${MK:?}/root" "${MK:?}/tmp" "${MK:?}/usr/bin" "${MK:?}/usr/local"
  mkdir -p "$HS/templates" "$MK/opt" "$MK/etc/systemd/system" "$MK/etc/apt/sources.list.d" \
           "$MK/var/log" "$MK/root" "$MK/tmp" "$MK/usr/bin" "$MK/usr/local/bin"
  rm -f "$MOCKS/pnpm"
  echo "$CT_IP" > "$HS/ct_ip"
  echo "150" > "$HS/nextid"
  echo "1.0.0" > "$HS/latest_tag"
  echo "amd64" > "$HS/arch"
  echo "v22.20.0" > "$HS/node_version"
  touch "$HS/node_pkg_installed"
  : > "$HS/ct_list"
  : > "$HS/qm_list"
  : > "$HS/calls.log"
  : > "$HS/installed_pkgs"
  touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
  touch "$HS/templates/debian-12-standard_12.12-1_amd64.tar.zst"
  cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        47526168        23600000   66.80%
local-lvm     lvmthin     active       165195776        20000000       145195776   12.11%
ROWS
  cat > "$HS/pveam_available" <<'AVAIL'
system          debian-13-standard_13.6-1_amd64.tar.zst
system          debian-13-standard_13.6-1_arm64.tar.zst
system          debian-12-standard_12.12-1_amd64.tar.zst
AVAIL
}

run_installer() {
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPEN3DBUILDS_LOG_FILE="$CUR_DIR/installer.log" \
      bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15
  echo "$ec"
}
run_installer_bash_c() {
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPEN3DBUILDS_LOG_FILE="$CUR_DIR/installer.log" \
      bash -c "$(cat "$SCRIPT")" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15
  echo "$ec"
}

run_installer_interactive() {
  local input="$1" ec
  printf '%b' "$input" | ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPEN3DBUILDS_LOG_FILE="$CUR_DIR/installer.log" \
      bash "$SCRIPT" < /dev/stdin > "$CUR_DIR/out.log" 2>&1 )
  ec=$?
  /bin/sleep 0.15
  echo "$ec"
}

APP_MOCK="$MK/opt/open3dbuilds"
UNIT_MOCK="$MK/etc/systemd/system/open3dbuilds.service"
VER_MOCK="$APP_MOCK/.open3dbuilds-installer-version"

exec > >(tee "$MK/harness.log") 2>&1
echo "════════════════════════════════════════════════════════════"
echo " 🧊 Open3DBuilds-Proxmox Harness – $(date +%H:%M:%S)"
echo "════════════════════════════════════════════════════════════"

# ════════════════ A. Argumente & Validierung ════════════════
t "--help"
reset_state
ec=$(run_installer --help); assert_exit 0 "$ec"
assert_out "--update"; assert_out "--status"; assert_out "--uninstall"; assert_out "--version"
assert_out "--non-interactive"; assert_out "8805"; assert_out "BYOK"

t "unbekannte Option"
reset_state
ec=$(run_installer --bogus); assert_exit 1 "$ec"; assert_out "Unbekannte Option"

t "--id ungültig / belegt (CT)"
reset_state
ec=$(run_installer --id abc --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Container-ID"
reset_state
ec=$(run_installer --id 50 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Container-ID"
reset_state
echo "150 stopped admidio" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_150.status"; echo "admidio" > "$HS/ct_150.hostname"
ec=$(run_installer --id 150 --non-interactive); assert_exit 1 "$ec"; assert_out "bereits belegt"

t "--id belegt (VM)"
reset_state
echo "150 VerkaufBareInstanz stopped 4096 32.00 0" >> "$HS/qm_list"
ec=$(run_installer --id 150 --non-interactive); assert_exit 1 "$ec"; assert_out "bereits belegt"

t "--cores / --memory / --disk ungültig"
reset_state
ec=$(run_installer --cores abc --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige CPU-Anzahl"
reset_state
ec=$(run_installer --memory 256 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige RAM-Größe"
reset_state
ec=$(run_installer --disk 2 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Disk-Größe"

t "--ip / --gateway ungültig"
reset_state
ec=$(run_installer --ip 10.0.0.5 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige statische IP"
reset_state
ec=$(run_installer --gateway 10.0.0.1 --non-interactive); assert_exit 1 "$ec"; assert_out "braucht --ip"
reset_state
ec=$(run_installer --ip 10.0.0.5/24 --gateway nope --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültiges Gateway"

t "--version ungültig"
reset_state
ec=$(run_installer --version 'bad/tag' --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige App-Version"

t "--debug zeigt bash-Trace"
reset_state
ec=$(run_installer --debug --disk 2 --non-interactive); assert_exit 1 "$ec"
assert_out_re '^\+ msg_err'

t "One-Liner-Form: \$0=--non-interactive (ohne führendes --)"
reset_state
ec=$(run_installer_bash_c --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "erfolgreich installiert"

t "One-Liner-Form: führendes -- und Copy-Paste-Anführungszeichen"
reset_state
ec=$(run_installer_bash_c '"' '--' '--non-interactive' '--id' '150' '"'); assert_exit 0 "$ec"
assert_out "erfolgreich installiert"

# ════════════════ B. Frische Installation (Defaults) ════════════════
t "Standard-Installation (non-interactive, Defaults)"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "erfolgreich installiert"
assert_out "http://10.120.5.42:8805/"
assert_out "CTID      : 150"
assert_out "Version   : 1.0.0 (Upstream-Tag v1.0.0"
assert_out "2 vCPU, 4096 MB RAM, 8 GB Disk"
assert_out "local-lvm (Thin-Pool"
assert_out "Login     : keins"
assert_out "Root-PW   : "
assert_out "-- --update --id 150"
assert_out "-- --status --id 150"
assert_out "-- --uninstall --id 150 --yes"
assert_out "update --id 150"
assert_out "https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh"
assert_out "Update    : bash -c"
assert_out "Agent-Bridge von LAN-IP gesperrt (HTTP 403"
assert_out "WASM-Kernel lokal erreichbar"
assert_fcontains "$HS/ct_150.create" "--hostname open3dbuilds"
assert_fcontains "$HS/ct_150.create" "--unprivileged 1"
assert_fcontains "$HS/ct_150.create" "--features nesting=1,keyctl=1"
assert_fcontains "$HS/ct_150.create" "--rootfs local-lvm:8"
assert_fcontains "$HS/ct_150.create" "--memory 4096"
assert_fcontains "$HS/ct_150.create" "--cores 2"
assert_fcontains "$HS/ct_150.create" "--swap 2048"
assert_fcontains "$HS/ct_150.create" "--start 0"
assert_fcontains "$HS/ct_150.create" "--password "
assert_fcontains "$HS/ct_150.create" "debian-13-standard_13.6-1_amd64.tar.zst"
assert_fcontains "$HS/ct_150.create" "ip=dhcp"
if [[ "$(cat "$HS/ct_150.onboot" 2>/dev/null)" == "1" ]]; then pass "onboot=1 nach pct set"; else fail "onboot nicht 1"; fi
if [[ -f "$HS/ct_150.password" && -n "$(cat "$HS/ct_150.password")" ]]; then pass "Root-Passwort generiert und an pct create übergeben"; else fail "Root-Passwort fehlt"; fi
assert_file "$UNIT_MOCK"
assert_fcontains "$UNIT_MOCK" "User=open3dbuilds"
assert_fcontains "$UNIT_MOCK" "ExecStart=${MK}/usr/bin/node ${APP_MOCK}/node_modules/next/dist/bin/next start -p 8805 -H 0.0.0.0"
assert_fcontains "$UNIT_MOCK" "Restart=always"
assert_fcontains "$UNIT_MOCK" "ProtectSystem=strict"
assert_fcontains "$UNIT_MOCK" "ReadWritePaths=${APP_MOCK}/.next/cache"
assert_fcontains "$UNIT_MOCK" "WorkingDirectory=${APP_MOCK}"
if [[ -d "$APP_MOCK/.git" ]]; then pass "Verzeichnis: .git"; else fail "Verzeichnis fehlt: .git"; fi
assert_file "$APP_MOCK/.next/BUILD_ID"
assert_file "$APP_MOCK/public/wasm/manifold.wasm"
assert_file "$APP_MOCK/public/wasm/replicad_single.wasm"
assert_fcontains "$APP_MOCK/src/workers/overlap.worker.ts" "const forceLocal = process.env.NEXT_PUBLIC_WASM_CDN"
assert_fcontains "$VER_MOCK" "OPEN3DBUILDS_VERSION=1.0.0"
assert_fcontains "$VER_MOCK" "INFRA_INSTALLER_VERSION=1.0.0"
if [[ -f "$APP_MOCK/.git_tag" && "$(cat "$APP_MOCK/.git_tag")" == "v1.0.0" ]]; then pass "Upstream-Tag v1.0.0 geklont"; else fail "Upstream-Tag nicht v1.0.0"; fi
assert_calls 1 "pnpm install --frozen-lockfile"
assert_calls 1 "pnpm build"
assert_calls 1 "git clone --depth 1 --branch v1.0.0"
assert_calls 1 "install -y -qq ca-certificates curl gnupg git"
assert_calls 1 "npm install -g --no-audit --no-fund pnpm@10.33.2"
assert_calls 1 "useradd --system --home-dir"
assert_calls 1 "chown -R open3dbuilds:open3dbuilds"
assert_calls 1 "systemctl restart open3dbuilds"
assert_no_calls "pct destroy 150"

t "Interaktiver Default-Durchlauf (Enter für alle Vorgaben)"
reset_state
ec=$(run_installer_interactive '\n\n\n\n\n\n\n'); assert_exit 0 "$ec"
assert_out "erfolgreich installiert"
assert_out "2 vCPU, 4096 MB RAM, 8 GB Disk"
assert_fcontains "$HS/ct_150.create" "--hostname open3dbuilds"
assert_fcontains "$HS/ct_150.create" "--unprivileged 1"
assert_fcontains "$HS/ct_150.create" "--rootfs local-lvm:8"
assert_out "Root-PW   : "
assert_file "$UNIT_MOCK"
assert_file "$APP_MOCK/.next/BUILD_ID"

t "NodeSource-Zweig (Node 20 vorhanden → Node 22 installieren)"
reset_state
echo "v20.11.0" > "$HS/node_version"
rm -f "$HS/node_pkg_installed"
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_calls 1 "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key"
assert_calls 1 "install -y -qq nodejs"
assert_fcontains "$MK/etc/apt/sources.list.d/nodesource.list" "node_22.x nodistro main"
assert_file "$MK/etc/apt/keyrings/nodesource.gpg"

t "Statische IP + Gateway + Passwort + Ressourcen + Version"
reset_state
ec=$(run_installer --non-interactive --id 150 --ip 10.0.0.50/24 --gateway 10.0.0.1 \
  --ct-password Geheim123456 --version 2.5.0 --cores 4 --memory 8192 --disk 20); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.create" "ip=10.0.0.50/24,gw=10.0.0.1"
assert_fcontains "$HS/ct_150.create" "--password Geheim123456"
assert_fcontains "$HS/ct_150.create" "--cores 4"
assert_fcontains "$HS/ct_150.create" "--memory 8192"
assert_fcontains "$HS/ct_150.create" "--rootfs local-lvm:20"
assert_out "Root-PW   : Geheim123456"
assert_calls 1 "git clone --depth 1 --branch v2.5.0"
assert_fcontains "$VER_MOCK" "OPEN3DBUILDS_VERSION=2.5.0"
assert_out "Version   : 2.5.0 (Upstream-Tag v2.5.0"

t "Versions-Auflösung: Release-API zuerst"
reset_state
echo "1.4.2" > "$HS/latest_tag"
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_calls 1 "git clone --depth 1 --branch v1.4.2"
assert_fcontains "$VER_MOCK" "OPEN3DBUILDS_VERSION=1.4.2"

t "Versions-Auflösung: Release 404 → Tags-API"
reset_state
touch "$HS/release_fail"
printf '[{"name":"v1.3.0"},{"name":"v1.2.0"}]' > "$HS/tags_json"
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_calls 1 "git clone --depth 1 --branch v1.3.0"

t "Versions-Auflösung: beide APIs weg → Fallback 1.0.0"
reset_state
touch "$HS/release_fail" "$HS/tags_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Version   : 1.0.0 (Upstream-Tag v1.0.0"
assert_calls 1 "git clone --depth 1 --branch v1.0.0"

# ════════════════ C. Storage & Template ════════════════
t "Storage: Thin-Pool zu klein → dir-Storage"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        47526168        23600000   66.80%
local-lvm     lvmthin     active       165195776       158195776         7000000    4.23%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local"
assert_fcontains "$HS/ct_150.create" "--rootfs local:8"

t "Knapper Host: Thin ohne 25%-Reserve, aber ≥5 GB frei → Thin-Pool statt Host-Root"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        58526168        12600000   82.30%
local-lvm     lvmthin     active       165195776       150995776        14200000   91.40%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local-lvm"
assert_out "Reserve von 25 % ist nicht mehr verfügbar"
assert_fcontains "$HS/ct_150.create" "--rootfs local-lvm:8"

t "Thin auch mit 5-GB-Minimum zu voll → dir-Storage"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        58526168        12600000   82.30%
local-lvm     lvmthin     active       165195776       154995776        10200000   93.80%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local"
assert_fcontains "$HS/ct_150.create" "--rootfs local:8"

t "Storage: nirgends genug Platz → Abbruch"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        10000000         9000000         1000000    9.00%
local-lvm     lvmthin     active       100000000        98000000         2000000    2.00%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "Kein Storage hat genug freien Platz"

t "Storage: explizit zu klein → Abbruch"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        10000000         9000000         1000000    9.00%
ROWS
ec=$(run_installer --non-interactive --id 150 --storage local); assert_nonzero "$ec"
assert_out "hat nur"

t "Template: arm64-only wird nicht verwendet → Abbruch"
reset_state
rm -f "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst" "$HS/templates/debian-12-standard_12.12-1_amd64.tar.zst"
cat > "$HS/pveam_available" <<'AVAIL'
system          debian-13-standard_13.6-1_arm64.tar.zst
AVAIL
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "Kein Template"

t "Template: Fallback Debian 12, keine vztmpl-Doppelung"
reset_state
rm -f "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
cat > "$HS/pveam_available" <<'AVAIL'
system          debian-12-standard_12.12-1_amd64.tar.zst
AVAIL
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.create" "TEMPLATE=local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
assert_no_fcontains "$HS/ct_150.create" "vztmpl:vztmpl"

# ════════════════ D. Idempotenz & Update ════════════════
t "Bestehender eigener CT → Update-Flow, gleiche Version = kein Neubau"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
build_before=$(/bin/grep -cF "pnpm build" "$HS/calls.log" 2>/dev/null || true)
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
build_after=$(/bin/grep -cF "pnpm build" "$HS/calls.log" 2>/dev/null || true)
if [[ "$build_before" == "$build_after" ]]; then pass "kein Neubau bei gleicher Version ($build_after Build-Aufrufe)"; else fail "Build erneut gelaufen ($build_before→$build_after)"; fi
assert_out "Bereits auf Version 1.0.0"
assert_out "Update abgeschlossen (keine Änderung)"

t "Update auf neue Version (1.1.0)"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "1.1.0" > "$HS/latest_tag"
ec=$(run_installer --update --id 150 --non-interactive); assert_exit 0 "$ec"
assert_out "Version: 1.0.0 → 1.1.0"
assert_calls 1 "git config --global --add safe.directory"
assert_calls 1 "git fetch --depth 1 origin +refs/tags/v1.1.0:refs/tags/v1.1.0"
assert_calls 1 "git -c advice.detachedHead=false checkout -f v1.1.0"
assert_fcontains "$VER_MOCK" "OPEN3DBUILDS_VERSION=1.1.0"
if [[ "$(cat "$APP_MOCK/.git_tag")" == "v1.1.0" ]]; then pass "git_tag v1.1.0"; else fail "git_tag nicht v1.1.0"; fi
assert_calls 1 "systemctl restart open3dbuilds"
assert_out "Update abgeschlossen."

t "Update erhält Konfiguration/Daten (.env-Hash gleich)"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
printf 'OPEN3DBUILDS_ALLOW_PUBLIC_BRIDGE=0\n# eigene Anpassung\n' > "$APP_MOCK/.env"
before=$(sha256sum "$APP_MOCK/.env" | awk '{print $1}')
echo "1.1.0" > "$HS/latest_tag"
ec=$(run_installer --update --id 150 --non-interactive); assert_exit 0 "$ec"
after=$(sha256sum "$APP_MOCK/.env" | awk '{print $1}')
assert_out ".env-Hash gleich"
if [[ "$before" == "$after" ]]; then pass ".env unverändert"; else fail ".env verändert"; fi

t "Update startet gestoppten CT"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "stopped" > "$HS/ct_150.status"
/bin/sed -i 's|^150 .*|150 stopped open3dbuilds|' "$HS/ct_list"
rm -f "$HS/svc_open3dbuilds.active" "$HS/app_running"
echo "1.1.0" > "$HS/latest_tag"
ec=$(run_installer --update --id 150 --non-interactive); assert_exit 0 "$ec"
assert_calls 2 "pct start 150"
if [[ "$(cat "$HS/ct_150.status")" == "running" ]]; then pass "CT läuft nach Update"; else fail "CT nicht gestartet"; fi

t "--force löscht eigenen CT und installiert neu"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --force --yes --id 150 --non-interactive); assert_exit 0 "$ec"
assert_calls 1 "pct destroy 150 --purge"
if [[ "$(cat "$HS/create_count" 2>/dev/null)" == "2" ]]; then pass "pct create 2× (neu erstellt)"; else fail "create_count != 2"; fi
assert_out "Alter Container 150 entfernt"

t "--force ohne --yes im non-interactive Modus → Abbruch"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --force --id 150 --non-interactive); assert_nonzero "$ec"
assert_out "--force im non-interactive Modus benötigt --yes"

# ════════════════ E. Status & Uninstall ════════════════
t "--status (laufend, gesund)"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --status --id 150); assert_exit 0 "$ec"
assert_out "Zustand   : running"
assert_out "Service   : active (open3dbuilds)"
assert_out "HTTP      : 200 → http://10.120.5.42:8805/"
assert_out "Version   : 1.0.0"

t "--status findet CT per Hostname (ohne --id)"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "Container 150 (open3dbuilds) automatisch gefunden"

t "--status bei kaputtem Health → Exit 1"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
touch "$HS/health_fail"
ec=$(run_installer --status --id 150); assert_exit 1 "$ec"
assert_out "HTTP      : 000"
assert_out "Zustand   : running"

t "--uninstall ohne --yes im non-interactive Modus → Abbruch"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --uninstall --id 150 --non-interactive); assert_nonzero "$ec"
assert_out "benötigt --yes"
assert_call_count 0 "pct destroy 150 --purge"

t "--uninstall --yes entfernt Container"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --uninstall --id 150 --yes); assert_exit 0 "$ec"
assert_calls 1 "pct stop 150"
assert_calls 1 "pct destroy 150 --purge"
assert_no_file "$HS/ct_150.status"
assert_out "entfernt."

# ════════════════ F. Fehlerkette ════════════════
t "pct create schlägt fehl → ERR-Trap mit Phase/Zeile/Exit-Code"
reset_state
touch "$HS/create_fail"
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "FEHLER"
assert_out "Phase     : Container-Erstellung"
assert_out "CTID      : 150"
assert_out "Exit-Code :"
assert_out "Befehl    :"
assert_out "Vollständiges Log:"

t "pnpm build schlägt fehl → Fehlerkette in App-Installation"
reset_state
touch "$HS/pnpm_build_fail"
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "FEHLER"
assert_out "Phase     : App-Installation"
assert_out "mock: pnpm build fehlgeschlagen"

t "apt install schlägt fehl → Fehlerkette"
reset_state
touch "$HS/apt_install_fail"
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "FEHLER"
assert_out "Phase     : App-Installation"

t "Health-Check schlägt fehl → Verifikation bricht ab"
reset_state
touch "$HS/health_fail"
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "Health-Check antwortet"
assert_out "Installation unvollständig"

t "Offene Agent-Bridge (HTTP 200 von LAN-IP) → Verifikation bricht ab"
reset_state
touch "$HS/bridge_open"
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "Agent-Bridge antwortet von LAN-IP mit HTTP 200"
assert_out "Installation unvollständig"

t "WASM fehlt → Verifikation bricht ab"
reset_state
touch "$HS/wasm_fail"
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "WASM-Kernel nicht erreichbar"

t "git fetch schlägt beim Update fehl → Fehlerkette"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "1.1.0" > "$HS/latest_tag"
touch "$HS/git_fetch_fail"
ec=$(run_installer --update --id 150 --non-interactive); assert_nonzero "$ec"
assert_out "FEHLER"
assert_out "Phase     : Update-Build"

# ════════════════ G. Innere Skripte syntaktisch prüfen ════════════════
t "Innere Heredoc-Skripte bestehen bash -n"
n=0
# Robusteres Extrahieren ohne awk-pipe-Trick:
python3 - "$SCRIPT" "$MK" <<'PY'
import re, sys, pathlib
src = pathlib.Path(sys.argv[1]).read_text()
out = pathlib.Path(sys.argv[2])
blocks = re.findall(r"<<'SCRIPT'\n(.*?)\nSCRIPT\n", src, re.S)
for i, b in enumerate(blocks, 1):
    (out / f"inner-{i:02d}.sh").write_text(b + "\n")
print(len(blocks))
PY
for f in "$MK"/inner-*.sh; do
  [[ -f "$f" ]] || continue
  n=$((n + 1))
  if bash -n "$f" 2>"$CUR_DIR/syntax.err"; then pass "bash -n $(basename "$f")"
  else fail "bash -n $(basename "$f")"; cat "$CUR_DIR/syntax.err"; fi
done
if [[ "$n" -ge 3 ]]; then pass "$n innere Skripte extrahiert"; else fail "nur $n innere Skripte extrahiert"; fi

# ── Ergebnis ────────────────────────────────────────────────────────────────
echo "════════════════════════════════════════════════════════════"
echo " Ergebnis: $PASSED bestanden, $FAILED fehlgeschlagen ($CASE_N Cases)"
echo "════════════════════════════════════════════════════════════"
[[ "$FAILED" -eq 0 ]]
