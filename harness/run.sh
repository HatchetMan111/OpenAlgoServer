#!/usr/bin/env bash
# =============================================================================
#  🧪 OpenAlgoServer – Mock-Harness
#  Testet install/openalgo.sh End-to-End gegen eine gemockte Proxmox-Umgebung:
#   - `unshare -rm` mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#   - pct/qm/pveam/pvesm/pvesh/curl auf dem Host sind Mocks
#   - Das In-Container-Setup (setup-inner.sh) läuft ECHT in einem Mock-Root
#     ($MK/opt, $MK/etc, …): apt-get/uv/git/nginx/systemctl/useradd/chown sind
#     Mocks, .env, systemd-Unit, nginx-Konfiguration, PORT/VERSION und Rechte
#     entstehen wirklich und werden geprüft.
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
INSTALLER="$REPO_ROOT/install/openalgo.sh"
[[ -f "$INSTALLER" ]] || { echo "✘ Installer fehlt: $INSTALLER"; exit 1; }

WORK_DIR="$(mktemp -d /tmp/openalgo-harness.XXXXXX)"
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
  if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $WORK_DIR)"; else rm -rf "$WORK_DIR"; fi
}
trap cleanup EXIT

STATE="$WORK_DIR/state"
HOSTBIN="$WORK_DIR/bin-host"
INNERBIN="$WORK_DIR/bin-inner"
MK="$WORK_DIR/mock"
FIXTURE="$WORK_DIR/fixture"
mkdir -p "$STATE" "$HOSTBIN" "$INNERBIN" "$MK" "$FIXTURE"
export MOCK_STATE_DIR="$STATE"

# ── Fixture: minimaler OpenAlgo-Checkout ─────────────────────────────────────
mkdir -p "$FIXTURE/frontend/dist" "$FIXTURE/install"
printf '"""mock openalgo app"""\n' > "$FIXTURE/app.py"
printf 'gunicorn>=25.0,<26\neventlet==0.41.2\n' > "$FIXTURE/requirements-nginx.txt"
printf '[project]\nname = "openalgoUI"\nversion = "2.0.4.4"\n' > "$FIXTURE/pyproject.toml"
printf '<!doctype html><html><head><title>OpenAlgo</title></head><body><div id="root"></div></body></html>\n' > "$FIXTURE/frontend/dist/index.html"
printf '#!/bin/bash\nexit 0\n' > "$FIXTURE/install/openalgo-gunicorn.sh"
cat > "$FIXTURE/.sample.env" <<'ENV'
# OpenAlgo sample env (fixture)
ENV_CONFIG_VERSION = '1.0.7'
BROKER_API_KEY = 'YOUR_BROKER_API_KEY'
BROKER_API_SECRET = 'YOUR_BROKER_API_SECRET'
BROKER_API_KEY_MARKET = 'YOUR_BROKER_MARKET_API_KEY'
BROKER_API_SECRET_MARKET = 'YOUR_BROKER_MARKET_API_SECRET'
REDIRECT_URL = 'http://127.0.0.1:5000/<broker>/callback'
VALID_BROKERS = 'zerodha,dhan,deltaexchange'
APP_KEY = 'OPENALGO_PLACEHOLDER_APP_KEY_REGENERATE_BEFORE_USE'
API_KEY_PEPPER = 'OPENALGO_PLACEHOLDER_API_KEY_PEPPER_REGENERATE_BEFORE_USE'
FERNET_SALT = 'OPENALGO_PLACEHOLDER_FERNET_SALT_REGENERATE_BEFORE_USE'
DATABASE_URL = 'sqlite:///db/openalgo.db'
HOST_SERVER = 'http://127.0.0.1:5000'
FLASK_HOST_IP='127.0.0.1'
FLASK_PORT='5000'
FLASK_DEBUG='False'
FLASK_ENV='development'
WEBSOCKET_HOST='127.0.0.1'
WEBSOCKET_PORT='8765'
WEBSOCKET_URL='ws://127.0.0.1:8765'
CORS_ENABLED = 'TRUE'
CORS_ALLOWED_ORIGINS = 'http://127.0.0.1:5000'
TRUST_PROXY_HEADERS = 'FALSE'
ENV

# ── Echte Binaries in die Fakebins verlinken ─────────────────────────────────
realbin() { env -i /bin/sh -c "command -v $1" || { echo "✘ real binary fehlt: $1" >&2; exit 1; }; }
link_real() {
  local dest="$1"; shift
  local b
  for b in "$@"; do ln -sf "$(realbin "$b")" "$dest/$b"; done
}
link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od mktemp tee openssl \
  seq cat mv cp rm mkdir chmod dirname basename sort uniq readlink date printf ls touch \
  stat id hostname sha256sum install wc python3 find
link_real "$INNERBIN" bash sh env awk sed grep cut head tail tr od seq cat mv cp rm \
  mkdir chmod dirname basename sort uniq printf ls touch readlink stat openssl wc ln \
  base64 sha256sum install mktemp tee find

# ── Mock: sleep ──────────────────────────────────────────────────────────────
cat > "$WORK_DIR/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$WORK_DIR/mock-sleep"
ln -sf "$WORK_DIR/mock-sleep" "$HOSTBIN/sleep"
ln -sf "$WORK_DIR/mock-sleep" "$INNERBIN/sleep"

# ── Mock: pct ────────────────────────────────────────────────────────────────
cat > "$WORK_DIR/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${MOCK_STATE_DIR:?}"
MKROCK="$(dirname "$HS")/mock"
MK="$MKROCK"
INNERBIN="$(dirname "$HS")/bin-inner"
printf 'pct %s\n' "$*" >> "$HS/calls.log"
cmd="${1:-}"; shift || true
id=""
if [[ "$cmd" != "list" && "$cmd" != "push" && $# -gt 0 ]]; then
  id="${1:-}"; shift || true
fi

rewrite() {
  local s="$1"
  # /tmp/ MUSS zuerst kommen: $MK selbst liegt unter /tmp/.
  s="${s//\/tmp\//$MK/tmp/}"
  s="${s//\/opt\//$MK/opt/}"
  s="${s//\/etc\//$MK/etc/}"
  s="${s//\/var\/log\//$MK/var/log/}"
  s="${s//\/var\/cache\//$MK/var/cache/}"
  s="${s//\/var\/lib\//$MK/var/lib/}"
  s="${s//\/usr\/local\/bin/$MK/usr/local/bin/}"
  s="${s//\/root\//$MK/root/}"
  printf '%s' "$s"
}

case "$cmd" in
  list)
    printf 'VMID       Status     Lock         Name\n'
    printf -- '--------------------------------------------\n'
    cat "$HS/ct_list" 2>/dev/null || true
    ;;
  status)
    if [[ -f "$HS/ct_${id}.status" ]]; then
      printf 'status: %s\n' "$(cat "$HS/ct_${id}.status")"
      exit 0
    fi
    exit 255 ;;
  config)
    if [[ ! -f "$HS/ct_${id}.create" ]]; then exit 255; fi
    hn="$(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo "ct-${id}")"
    args="$(sed -n 's/^ARGS=//p' "$HS/ct_${id}.create")"
    get_opt() {
      local key="$1" prev=""
      for a in $args; do
        if [[ "$prev" == "$key" ]]; then printf '%s' "$a"; return 0; fi
        prev="$a"
      done
    }
    rootfs="$(get_opt --rootfs)"; [[ -n "$rootfs" ]] || rootfs="local:12"
    echo "hostname: ${hn}"
    echo "cores: $(get_opt --cores)"
    echo "memory: $(get_opt --memory)"
    echo "swap: $(get_opt --swap)"
    echo "rootfs: ${rootfs%%:*}:vm-${id}-disk-0,size=${rootfs##*:}G"
    echo "net0: $(get_opt --net0)"
    echo "unprivileged: $(get_opt --unprivileged)"
    echo "features: $(get_opt --features)"
    echo "onboot: $(get_opt --onboot)"
    ;;
  create)
    tmpl="${1:-}"; shift || true
    printf 'TEMPLATE=%s\nARGS=%s\n' "$tmpl" "$*" > "$HS/ct_${id}.create"
    hostname=""; rootfs="local:12"
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
      case "${args[$i]}" in
        --hostname) hostname="${args[$((i + 1))]:-}" ;;
        --rootfs)   rootfs="${args[$((i + 1))]:-}" ;;
      esac
    done
    if [[ -f "$HS/create_fail" ]]; then
      echo "mock: pct create absichtlich fehlgeschlagen" >&2; exit 1
    fi
    if [[ -f "$HS/create_partial" ]]; then
      echo "$id stopped $hostname" >> "$HS/ct_list"
      echo "stopped" > "$HS/ct_${id}.status"
      echo "${rootfs%%:*}" > "$HS/ct_${id}.storage"
      echo "mock: create halb fertig (id belegt)" >&2; exit 1
    fi
    echo "$id running $hostname" >> "$HS/ct_list"
    echo "running" > "$HS/ct_${id}.status"
    echo "$hostname" > "$HS/ct_${id}.hostname"
    echo "${rootfs%%:*}" > "$HS/ct_${id}.storage"
    echo "${MOCK_IP:-10.120.5.77}" > "$HS/ct_${id}.ip"
    ;;
  start)
    if [[ ! -f "$HS/ct_${id}.status" ]]; then echo "mock: CT $id unbekannt" >&2; exit 255; fi
    echo "running" > "$HS/ct_${id}.status"
    hn="$(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
    sed -i "s|^$id .*|$id running $hn|" "$HS/ct_list" 2>/dev/null || true
    [[ -f "$HS/ct_${id}.ip" ]] || echo "${MOCK_IP:-10.120.5.77}" > "$HS/ct_${id}.ip"
    ;;
  stop)
    if [[ ! -f "$HS/ct_${id}.status" ]]; then echo "mock: CT $id unbekannt" >&2; exit 255; fi
    echo "stopped" > "$HS/ct_${id}.status"
    hn="$(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
    sed -i "s|^$id .*|$id stopped $hn|" "$HS/ct_list" 2>/dev/null || true
    ;;
  destroy)
    if [[ -f "$HS/destroy_fail" ]]; then exit 1; fi
    sed -i "/^$id /d" "$HS/ct_list" 2>/dev/null || true
    rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname \
          "$HS/ct_${id}".ip "$HS/ct_${id}".openalgo-active "$HS/ct_${id}".nginx-active
    ;;
  push)
    src="${2:-}"; dst="$(rewrite "${3:-}")"
    mkdir -p "$(dirname "$dst")"
    # /tmp/ nur an echten Pfadanfängen ersetzen (nicht in ${INSTALL_DIR}/tmp/…).
    sed -E -e "s#(^|[^A-Za-z0-9_}/])/tmp/#\\1$MK/tmp/#g" \
        -e "s|/opt/|$MK/opt/|g" \
        -e "s|/etc/|$MK/etc/|g" \
        -e "s|/var/log/|$MK/var/log/|g" \
        -e "s|/var/cache/|$MK/var/cache/|g" \
        -e "s|/var/lib/|$MK/var/lib/|g" \
        -e "s|/usr/local/bin|$MK/usr/local/bin|g" \
        -e "s|/root/|$MK/root/|g" "$src" > "$dst"
    ;;
  exec)
    [[ "${1:-}" == "--" ]] && shift
    envs=()
    if [[ "${1:-}" == "env" ]]; then
      shift
      while [[ $# -gt 0 && "${1:-}" == *=* ]]; do
        envs+=("$(rewrite "$1")"); shift
      done
    fi
    if [[ "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
      echo "mock: pct exec auf gestopptem/unbekanntem CT $id" >&2; exit 255
    fi
    newargs=()
    for a in "$@"; do newargs+=("$(rewrite "$a")"); done
    c0="${newargs[0]:-}"
    if [[ "$c0" == "env" ]]; then
      shift_one=1; newargs=("${newargs[@]:1}")
      while [[ ${#newargs[@]} -gt 0 && "${newargs[0]}" == *=* ]]; do
        envs+=("${newargs[0]}"); newargs=("${newargs[@]:1}")
      done
      c0="${newargs[0]:-}"
    fi
    case "$c0" in
      bash)
        script="${newargs[1]:-}"
        if [[ "$script" == *openalgo-setup-inner.sh* ]]; then
          if [[ ! -f "$script" ]]; then
            echo "mock: setup-inner wurde nicht gepusht ($script)" >&2; exit 1
          fi
          if [[ -f "$HS/setup_fail" ]]; then
            echo "mock: setup-inner.sh absichtlich fehlgeschlagen" >&2; exit 1
          fi
          printf 'pct exec %s inner MOCKRUN\n' "$id" >> "$HS/calls.log"
          set +e
          env -i PATH="$INNERBIN:$MK/usr/local/bin" HARNESS_STATE="$HS" MKROOT="$MK" \
            HARNESS_CT_ID="$id" HOME="$MK/root" TERM=dumb LANG=C.UTF-8 \
            ${envs[@]+"${envs[@]}"} /bin/bash "$script"
          rc=$?
          set -e
          printf 'pct exec %s inner RC=%s\n' "$id" "$rc" >> "$HS/calls.log"
          exit "$rc"
        fi
        exit 0 ;;
      cat)
        exec /bin/cat "${newargs[@]:1}" ;;
      systemctl)
        sub=""; svc=""; quiet=0
        for a in "${newargs[@]:1}"; do
          case "$a" in
            is-active|status) sub="$a" ;;
            --quiet|-q) quiet=1 ;;
            openalgo|openalgo.service) svc="openalgo" ;;
            nginx|nginx.service) svc="nginx" ;;
          esac
        done
        if [[ "$(printf '%s\n' "${newargs[@]}")" == *"is-active"* ]]; then
          if [[ -f "$HS/ct_${id}.${svc}-active" && ! -f "$HS/service_fail" ]]; then
            [[ "$quiet" == "0" ]] && echo "active"
            exit 0
          fi
          [[ "$quiet" == "0" ]] && echo "inactive"
          exit 3
        fi
        echo "● mock ${svc:-service} – ok"
        exit 0 ;;
      curl)
        url=""; fmt=""; out=""
        prev=""
        for a in "${newargs[@]:1}"; do
          case "$prev" in -o) out="$a" ;; -w) fmt="$a" ;; esac
          case "$a" in http://*|https://*) url="$a" ;; esac
          prev="$a"
        done
        if [[ -f "$HS/pct_curl_once_fail" && ! -f "$HS/pct_curl_failed_once" ]]; then
          touch "$HS/pct_curl_failed_once"
          if [[ "$fmt" == *"%{http_code}"* ]]; then printf '000'; fi
          exit 7
        fi
        if [[ -f "$HS/inner_curl_fail" ]]; then
          if [[ "$fmt" == *"%{http_code}"* ]]; then printf '000'; fi
          exit 7
        fi
        if [[ "$url" == *"/auth/check-setup"* ]]; then
          if [[ "$fmt" == *"%{http_code}"* ]]; then printf '200'; else echo '{"status":"success","needs_setup":true}'; fi
        else
          if [[ "$fmt" == *"%{http_code}"* ]]; then printf '200'; else echo '<html><title>OpenAlgo</title><div id="root"></div></html>'; fi
        fi
        exit 0 ;;
      hostname)
        cat "$HS/ct_${id}.ip" 2>/dev/null || echo "${MOCK_IP:-10.120.5.77}" ;;
      getent)
        [[ -f "$HS/dns_fail" && ! -f "$HS/dns_fixed" ]] && exit 2
        exit 0 ;;
      sh)
        if [[ "${newargs[*]}" == *nameserver* && "${newargs[*]}" == *resolv.conf* ]]; then
          touch "$HS/dns_fixed"; exit 0
        fi
        exit 0 ;;
      ip) echo "mock ip addr"; exit 0 ;;
      journalctl|tail) exit 0 ;;
      nginx) exit 0 ;;
      *) echo "mock pct exec($id): ${newargs[*]}"; exit 0 ;;
    esac
    ;;
  *) echo "mock pct: $cmd $*" ;;
esac
exit 0
EOF
chmod +x "$WORK_DIR/mock-pct"
ln -sf "$WORK_DIR/mock-pct" "$HOSTBIN/pct"

cat > "$WORK_DIR/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${MOCK_STATE_DIR:?}"
printf 'qm %s\n' "$*" >> "$HS/calls.log"
case "${1:-}" in
  status)
    id="${2:-}"
    awk -v id="$id" '$1==id {found=1} END {exit !found}' "$HS/qm-list.txt" 2>/dev/null || exit 255
    echo "status: stopped"; exit 0 ;;
  list)
    echo "      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID"
    cat "$HS/qm-list.txt" 2>/dev/null || true ;;
esac
exit 0
EOF
chmod +x "$WORK_DIR/mock-qm"
ln -sf "$WORK_DIR/mock-qm" "$HOSTBIN/qm"

cat > "$WORK_DIR/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${MOCK_STATE_DIR:?}"
printf 'pveam %s\n' "$*" >> "$HS/calls.log"
case "${1:-}" in
  list)
    cat "$HS/templates.list" 2>/dev/null || true ;;
  available)
    if [[ -f "$HS/templates.avail" ]]; then
      while IFS= read -r tpl; do [[ -n "$tpl" ]] && printf 'system  %s\n' "$tpl"; done < "$HS/templates.avail"
    fi ;;
  update) exit 0 ;;
  download)
    storage="${2:-local}"; tpl="${3:-}"
    if [[ -n "$tpl" ]]; then echo "${storage}:vztmpl/${tpl} 123.45MB" >> "$HS/templates.list"; fi ;;
esac
exit 0
EOF
chmod +x "$WORK_DIR/mock-pveam"
ln -sf "$WORK_DIR/mock-pveam" "$HOSTBIN/pveam"

cat > "$WORK_DIR/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${MOCK_STATE_DIR:?}"
printf 'pvesm %s\n' "$*" >> "$HS/calls.log"
content="rootdir"; prev=""
for a in "$@"; do
  if [[ "$prev" == "--content" ]]; then content="$a"; fi
  prev="$a"
done
if [[ "${1:-}" == "status" ]]; then
  if [[ "$content" == "vztmpl" ]]; then
    if [[ -f "$HS/storage_vztmpl.txt" ]]; then cat "$HS/storage_vztmpl.txt"; else
      echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
      echo "local             dir     active        71126168        56000856        11466560   78.73%"
    fi
  else
    if [[ -f "$HS/storage_rootdir.txt" ]]; then cat "$HS/storage_rootdir.txt"; else
      mode=$(cat "$HS/pvesm_mode" 2>/dev/null || echo tight)
      echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
      case "$mode" in
        tight)
          echo "local             dir     active        71126168        47050560        20416856   66.15%"
          echo "local-lvm     lvmthin     active       165195776       127861530        37334245   77.40%" ;;
        default)
          echo "local             dir     active        71126168        47050560        20416856   66.15%"
          echo "local-lvm     lvmthin     active       265195776        40000000       225195776   15.08%" ;;
        none)
          echo "local             dir     active        71126168        69120000         2097152   97.00%"
          echo "local-lvm     lvmthin     active       165195776       127861530        37334245   77.40%" ;;
        nothin)
          echo "local             dir     active        71126168        47050560        20416856   66.15%" ;;
        empty) : ;;
      esac
    fi
  fi
fi
exit 0
EOF
chmod +x "$WORK_DIR/mock-pvesm"
ln -sf "$WORK_DIR/mock-pvesm" "$HOSTBIN/pvesm"

cat > "$WORK_DIR/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${MOCK_STATE_DIR:?}"
printf 'pvesh %s\n' "$*" >> "$HS/calls.log"
if [[ "$*" == *"nextid"* ]]; then printf '"%s"\n' "$(cat "$HS/nextid" 2>/dev/null || echo 200)"; fi
exit 0
EOF
chmod +x "$WORK_DIR/mock-pvesh"
ln -sf "$WORK_DIR/mock-pvesh" "$HOSTBIN/pvesh"

cat > "$WORK_DIR/mock-curl-host" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${MOCK_STATE_DIR:?}"
printf 'curl %s\n' "$*" >> "$HS/calls.log"
url=""; fmt=""; out=""; prev=""
for a in "$@"; do
  case "$prev" in -o) out="$a" ;; -w) fmt="$a" ;; esac
  case "$a" in http://*|https://*) url="$a" ;; esac
  prev="$a"
done
if [[ -f "$HS/host_curl_fail" || -f "$HS/health_fail" ]]; then
  if [[ "$fmt" == *"%{http_code}"* ]]; then printf '000'; else exit 7; fi
  exit 0
fi
if [[ "$url" == *"/auth/check-setup"* ]]; then
  if [[ -n "$out" && "$out" != "/dev/null" ]]; then printf '{"status":"success","needs_setup":true}\n' > "$out"; fi
  if [[ "$fmt" == *"%{http_code}"* ]]; then printf '200'; else echo '{"status":"success","needs_setup":true}'; fi
else
  if [[ -n "$out" && "$out" != "/dev/null" ]]; then
    if [[ -f "$HS/no_page" ]]; then echo '<html>leer</html>' > "$out"
    else echo '<!doctype html><html><head><title>OpenAlgo</title></head><body><div id="root"></div></body></html>' > "$out"; fi
  fi
  if [[ "$fmt" == *"%{http_code}"* ]]; then printf '200'; else echo '<html><title>OpenAlgo</title></html>'; fi
fi
exit 0
EOF
chmod +x "$WORK_DIR/mock-curl-host"
ln -sf "$WORK_DIR/mock-curl-host" "$HOSTBIN/curl"

# ── Inner-Mocks (laufen im Mock-Root) ────────────────────────────────────────
cat > "$WORK_DIR/mock-aptget" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "apt-get $*" >> "$HS/calls.log"
exit 0
EOF
chmod +x "$WORK_DIR/mock-aptget"
ln -sf "$WORK_DIR/mock-aptget" "$INNERBIN/apt-get"

cat > "$WORK_DIR/mock-systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "systemctl $*" >> "$HS/calls.log"
sub="${1:-}"; shift || true
svc=""
for a in "$@"; do
  case "$a" in
    openalgo|openalgo.service) svc="openalgo" ;;
    nginx|nginx.service) svc="nginx" ;;
  esac
done
case "$sub" in
  daemon-reload|enable) exit 0 ;;
  restart|start)
    cid="${HARNESS_CT_ID:-}"
    if [[ -n "$cid" && -n "$svc" && ! -f "$HS/service_fail" ]]; then
      touch "$HS/ct_${cid}.${svc}-active"
    fi
    exit 0 ;;
  stop)
    cid="${HARNESS_CT_ID:-}"
    [[ -n "$cid" && -n "$svc" ]] && rm -f "$HS/ct_${cid}.${svc}-active"
    exit 0 ;;
  is-active)
    svc="${svc:-openalgo}"
    cid="${HARNESS_CT_ID:-}"
    if [[ -n "$cid" && -f "$HS/ct_${cid}.${svc}-active" && ! -f "$HS/service_fail" ]]; then
      echo active; exit 0
    fi
    echo inactive; exit 3 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$WORK_DIR/mock-systemctl"
ln -sf "$WORK_DIR/mock-systemctl" "$INNERBIN/systemctl"

cat > "$WORK_DIR/mock-nginx" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "nginx $*" >> "$HS/calls.log"
if [[ "${1:-}" == "-t" && -f "$HS/nginx_t_fail" ]]; then
  echo "nginx: configuration file test failed (mock)" >&2; exit 1
fi
exit 0
EOF
chmod +x "$WORK_DIR/mock-nginx"
ln -sf "$WORK_DIR/mock-nginx" "$INNERBIN/nginx"

cat > "$WORK_DIR/mock-journalctl" <<'EOF'
#!/usr/bin/env bash
set -u
echo "journalctl $*" >> "${HARNESS_STATE:?}/calls.log"
echo "-- mock journal --"
exit 0
EOF
chmod +x "$WORK_DIR/mock-journalctl"
ln -sf "$WORK_DIR/mock-journalctl" "$INNERBIN/journalctl"

cat > "$WORK_DIR/mock-ip" <<'EOF'
#!/usr/bin/env bash
echo "mock ip $*"
exit 0
EOF
chmod +x "$WORK_DIR/mock-ip"
ln -sf "$WORK_DIR/mock-ip" "$INNERBIN/ip"

cat > "$WORK_DIR/mock-id" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-u" ]]; then
  if [[ -f "$HS/user_exists" ]]; then echo 999; exit 0; fi
  exit 1
fi
exec /bin/id "$@"
EOF
chmod +x "$WORK_DIR/mock-id"
ln -sf "$WORK_DIR/mock-id" "$INNERBIN/id"

cat > "$WORK_DIR/mock-useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
touch "$HS/user_exists"
exit 0
EOF
chmod +x "$WORK_DIR/mock-useradd"
ln -sf "$WORK_DIR/mock-useradd" "$INNERBIN/useradd"

cat > "$WORK_DIR/mock-groupadd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "groupadd $*" >> "$HS/calls.log"
touch "$HS/group_exists"
exit 0
EOF
chmod +x "$WORK_DIR/mock-groupadd"
ln -sf "$WORK_DIR/mock-groupadd" "$INNERBIN/groupadd"

cat > "$WORK_DIR/mock-getent" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "group" ]]; then
  [[ -f "$HS/group_exists" ]] && exit 0 || exit 2
fi
exit 0
EOF
chmod +x "$WORK_DIR/mock-getent"
ln -sf "$WORK_DIR/mock-getent" "$INNERBIN/getent"

cat > "$WORK_DIR/mock-chown" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log"
exit 0
EOF
chmod +x "$WORK_DIR/mock-chown"
ln -sf "$WORK_DIR/mock-chown" "$INNERBIN/chown"

cat > "$WORK_DIR/mock-git" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")/mock"
FIXTURE="$(dirname "$HS")/fixture"
printf 'git %s\n' "$*" >> "$HS/calls.log"
if [[ "${1:-}" == "config" ]]; then
  if [[ "$*" == *"--get-all"* ]]; then exit 1; fi
  exit 0
fi
dir=""; prev=""
for a in "$@"; do
  if [[ "$prev" == "-C" ]]; then dir="$a"; fi
  prev="$a"
done
case " $* " in
  *" clone "*)
    target="${*: -1}"
    if [[ -f "$HS/clone_fail" ]]; then echo "mock: clone fehlgeschlagen" >&2; exit 128; fi
    rm -rf "$target"
    mkdir -p "$target/.git"
    cp -r "$FIXTURE/." "$target/"
    exit 0 ;;
  *" fetch "*)
    exit 0 ;;
  *" reset "*)
    exit 0 ;;
  *" rev-parse "*)
    cat "$HS/commit" 2>/dev/null || echo "abc1234"
    exit 0 ;;
  *" remote "*)
    exit 0 ;;
esac
exit 0
EOF
chmod +x "$WORK_DIR/mock-git"
ln -sf "$WORK_DIR/mock-git" "$INNERBIN/git"

cat > "$WORK_DIR/mock-uv" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
printf 'uv %s\n' "$*" >> "$HS/calls.log"
case "${1:-}" in
  venv)
    target="${*: -1}"
    mkdir -p "$target/bin"
    printf '#!/bin/bash\necho Python 3.12.0\n' > "$target/bin/python"
    chmod +x "$target/bin/python"
    exit 0 ;;
  pip)
    [[ -f "$HS/uv_fail" ]] && { echo "mock: uv pip install fehlgeschlagen" >&2; exit 1; }
    py=""; prev=""
    for a in "$@"; do
      if [[ "$prev" == "--python" ]]; then py="$a"; fi
      prev="$a"
    done
    if [[ -n "$py" ]]; then
      vdir="$(dirname "$(dirname "$py")")"
      mkdir -p "$vdir/bin"
      printf '#!/bin/bash\nexit 0\n' > "$vdir/bin/gunicorn"
      chmod +x "$vdir/bin/gunicorn"
    fi
    exit 0 ;;
  --version)
    echo "uv 0.9.0"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$WORK_DIR/mock-uv"
ln -sf "$WORK_DIR/mock-uv" "$INNERBIN/uv" 2>/dev/null || true
# Hinweis: uv soll erst nach dem Mock-Installer in $MK/usr/local/bin liegen,
# daher wird der INNERBIN-Link in reset_state entfernt.
rm -f "$INNERBIN/uv"

cat > "$WORK_DIR/mock-curl-inner" <<EOF
#!/usr/bin/env bash
set -u
HS="\${HARNESS_STATE:?}"
MK="\${MKROOT:?}"
echo "curl \$*" >> "\$HS/calls.log"
url=""; fmt=""; out=""; prev=""
for a in "\$@"; do
  case "\$prev" in -o) out="\$a" ;; -w) fmt="\$a" ;; esac
  case "\$a" in http://*|https://*) url="\$a" ;; esac
  prev="\$a"
done
if [[ "\$url" == *"astral.sh/uv/install.sh"* ]]; then
  cat > "\$out" <<INS
#!/bin/sh
mkdir -p "\\\${UV_INSTALL_DIR:-/usr/local/bin}"
ln -sf "$WORK_DIR/mock-uv" "\\\${UV_INSTALL_DIR:-/usr/local/bin}/uv"
INS
  chmod +x "\$out"
  exit 0
fi
if [[ -f "\$HS/service_fail" || -f "\$HS/ready_fail" ]]; then
  if [[ "\$fmt" == *"%{http_code}"* ]]; then printf '000'; fi
  exit 0
fi
if [[ "\$url" == *"/auth/check-setup"* ]]; then
  if [[ -n "\$out" && "\$out" != "/dev/null" ]]; then echo '{"status":"success","needs_setup":true}' > "\$out"; fi
  if [[ "\$fmt" == *"%{http_code}"* ]]; then printf '200'; else echo '{"status":"success","needs_setup":true}'; fi
  exit 0
fi
if [[ -n "\$out" && "\$out" != "/dev/null" ]]; then
  if [[ -f "\$HS/no_page" ]]; then echo "<html>leer</html>" > "\$out"
  else echo "<html><title>OpenAlgo</title><div id=\"root\"></div></html>" > "\$out"; fi
  [[ "\$fmt" == *"%{http_code}"* ]] && printf '200'
  exit 0
fi
if [[ -f "\$HS/no_page" ]]; then echo "<html>leer</html>"; else echo "<html><title>OpenAlgo</title><div id=\"root\"></div></html>"; fi
exit 0
EOF
chmod +x "$WORK_DIR/mock-curl-inner"
ln -sf "$WORK_DIR/mock-curl-inner" "$INNERBIN/curl"

# ── Zustand ──────────────────────────────────────────────────────────────────
reset_state() {
  rm -rf "$STATE" "$MK"
  mkdir -p "$STATE" "$MK/etc/nginx/sites-available" "$MK/etc/nginx/sites-enabled" \
    "$MK/etc/systemd/system" "$MK/var/log/nginx" "$MK/var/cache/uv" \
    "$MK/usr/local/bin" "$MK/var/lib" "$MK/root" "$MK/tmp" "$MK/opt"
  : > "$STATE/calls.log"
  : > "$STATE/ct_list"
  : > "$STATE/qm-list.txt"
  echo "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst 123.93MB" > "$STATE/templates.list"
  printf 'debian-13-standard_13.6-1_amd64.tar.zst\ndebian-12-standard_12.12-1_amd64.tar.zst\ndebian-13-standard_13.6-1_arm64.tar.zst\ndebian-12-standard_12.12-1_arm64.tar.zst\n' > "$STATE/templates.avail"
  echo "tight" > "$STATE/pvesm_mode"
  echo "200" > "$STATE/nextid"
  echo "abc1234" > "$STATE/commit"
  : > "$MK/etc/nginx/sites-enabled/default"
  echo "10.120.5.77" > "$STATE/ct_ip"
}

seed_ct() { # <id> <state> <name> [ip] [port]
  local id="$1" st="$2" name="$3" ip="${4:-10.120.5.77}" port="${5:-8080}"
  echo "$id $st $name" >> "$STATE/ct_list"
  echo "$st" > "$STATE/ct_${id}.status"
  echo "$name" > "$STATE/ct_${id}.hostname"
  echo "$ip" > "$STATE/ct_${id}.ip"
  cat > "$STATE/ct_${id}.create" <<EOF
TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst
ARGS=--hostname $name --cores 2 --memory 2048 --swap 2048 --rootfs local:12 --net0 name=eth0,bridge=vmbr0,ip=dhcp --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1 --start 1
EOF
  if [[ "$st" == "running" ]]; then
    touch "$STATE/ct_${id}.openalgo-active" "$STATE/ct_${id}.nginx-active"
  fi
  if [[ "$name" == "openalgo" ]]; then
    seed_install "$id" "$ip" "$port"
  fi
}

seed_install() { # bestehende OpenAlgo-Installation im Mock-Root anlegen
  local id="$1" ip="$2" port="${3:-8080}"
  rm -rf "$MK/opt/openalgo"
  mkdir -p "$MK/opt/openalgo"
  cp -r "$FIXTURE/." "$MK/opt/openalgo/"
  mkdir -p "$MK/opt/openalgo/.git" "$MK/opt/openalgo/db" "$MK/opt/openalgo/strategies/scripts" \
    "$MK/opt/openalgo/keys" "$MK/opt/openalgo/log" "$MK/opt/openalgo/tmp"
  cat > "$MK/opt/openalgo/.env" <<EOF
ENV_CONFIG_VERSION = '1.0.7'
BROKER_API_KEY = 'mein-broker-key'
BROKER_API_SECRET = 'mein-broker-secret'
BROKER_API_KEY_MARKET = ''
BROKER_API_SECRET_MARKET = ''
REDIRECT_URL = ''
APP_KEY = 'seed-app-key-seed-app-key-seed-app-key-seed-app-key-seed-app-key-1234'
API_KEY_PEPPER = 'seed-pepper-seed-pepper-seed-pepper-seed-pepper-seed-pepper-1234'
FERNET_SALT = 'seed-salt-seed-salt-seed-salt-seed-salt-seed-salt-seed-salt-1234'
DATABASE_URL = 'sqlite:///db/openalgo.db'
HOST_SERVER = 'http://10.120.9.9:8080'
FLASK_HOST_IP='127.0.0.1'
FLASK_PORT='5000'
FLASK_DEBUG='False'
FLASK_ENV='production'
WEBSOCKET_HOST='127.0.0.1'
WEBSOCKET_PORT='8765'
WEBSOCKET_URL='ws://10.120.9.9:8080/ws'
CORS_ALLOWED_ORIGINS = 'http://10.120.9.9:8080'
TRUST_PROXY_HEADERS = 'TRUE'
EOF
  chmod 600 "$MK/opt/openalgo/.env"
  printf 'db-inhalt\n' > "$MK/opt/openalgo/db/openalgo.db"
  chmod 600 "$MK/opt/openalgo/db/openalgo.db"
  printf '# meine Strategie\n' > "$MK/opt/openalgo/strategies/scripts/meine.py"
  printf 'key\n' > "$MK/opt/openalgo/keys/key.pem"
  chmod 700 "$MK/opt/openalgo/keys"
  printf '%s\n' "$port" > "$MK/opt/openalgo/PORT"
  cat > "$MK/opt/openalgo/VERSION" <<EOF
app=OpenAlgo
installer=1.0.0
upstream=marketcalls/openalgo
branch=main
version=2.0.4.4
commit=abc1234
mode=install
updated_at=2026-12-22T00:00:00Z
EOF
  cp "$REPO_ROOT/deploy/openalgo.service" "$MK/etc/systemd/system/openalgo.service"
  cp "$REPO_ROOT/deploy/nginx-openalgo.conf" "$MK/etc/nginx/sites-available/openalgo.conf"
  ln -sf "$MK/etc/nginx/sites-available/openalgo.conf" "$MK/etc/nginx/sites-enabled/openalgo.conf"
  echo "$ip" > "$STATE/ct_${id}.ip"
  ln -sf "$WORK_DIR/mock-uv" "$MK/usr/local/bin/uv"
}

# ── Runner ───────────────────────────────────────────────────────────────────
PASS=0; FAIL=0; CUR=""; OUT=""; RC=0

pass() { PASS=$((PASS + 1)); echo "  ✔ $CUR – $1"; return 0; }
fail() { FAIL=$((FAIL + 1)); echo "  ✘ $CUR – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; return 0; }
t() { CUR="$1"; OUT="$WORK_DIR/out-$(date +%s%N).log"; echo "→ $CUR"; }

run() {
  set +e
  ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
      MOCK_STATE_DIR="$STATE" HOME=/root TERM=dumb LANG=C.UTF-8 \
      bash "$INSTALLER" "$@" >"$OUT" 2>&1 </dev/null )
  RC=$?
  set -e
}

run_bashc_direct() { # bash -c "$(cat installer)" --help  → $0 = --help
  set +e
  ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
      MOCK_STATE_DIR="$STATE" HOME=/root TERM=dumb LANG=C.UTF-8 \
      bash -c "$(cat "$INSTALLER")" "$@" >"$OUT" 2>&1 </dev/null )
  RC=$?
  set -e
}

run_oneliner() { # bash -c "$(cat installer)" -- <args>
  set +e
  ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
      MOCK_STATE_DIR="$STATE" HOME=/root TERM=dumb LANG=C.UTF-8 \
      bash -c "$(cat "$INSTALLER")" -- "$@" >"$OUT" 2>&1 </dev/null )
  RC=$?
  set -e
}

run_env() { # KEY=VAL … -- args
  local -a envs=()
  while (($#)) && [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
  [[ "${1:-}" == "--" ]] && shift
  set +e
  ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
      MOCK_STATE_DIR="$STATE" HOME=/root TERM=dumb LANG=C.UTF-8 \
      ${envs[@]+"${envs[@]}"} bash "$INSTALLER" "$@" >"$OUT" 2>&1 </dev/null )
  RC=$?
  set -e
}

assert_exit() {
  if [[ "$RC" == "$1" ]]; then pass "exit=$RC"; else fail "exit=$RC (erwartet $1)"; tail -12 "$OUT" | sed 's/^/        /'; fi
}
assert_nonzero() { if [[ "$RC" != "0" ]]; then pass "exit=$RC (≠0)"; else fail "exit=0 (Fehler erwartet)"; fi; }
assert_out() { if /bin/grep -qF -- "$1" "$OUT" 2>/dev/null; then pass "Ausgabe enthält: $1"; else fail "Ausgabe enthält NICHT: $1"; fi; }
assert_no_out() { if /bin/grep -qF -- "$1" "$OUT" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"; else pass "Ausgabe enthält nicht: $1"; fi; }
assert_oregex() { if /bin/grep -qE -- "$1" "$OUT" 2>/dev/null; then pass "Ausgabe matcht: $1"; else fail "Ausgabe matcht NICHT: $1"; fi; }
assert_calls() { # ≥count needle
  local want="$1" needle="$2" got=0
  got=$(/bin/grep -cF -- "$needle" "$STATE/calls.log" 2>/dev/null || true)
  if (( got >= want )); then pass "Calls ≥${want}: ${needle} (ist ${got})"; else fail "Calls <${want}: ${needle} (ist ${got})"; fi
}
assert_calls_eq() {
  local want="$1" needle="$2" got=0
  got=$(/bin/grep -cF -- "$needle" "$STATE/calls.log" 2>/dev/null || true)
  if (( got == want )); then pass "Calls =${want}: ${needle}"; else fail "Calls=${got}, erwartet ${want}: ${needle}"; fi
}
assert_no_calls() {
  local needle="$1" got=0
  got=$(/bin/grep -cF -- "$needle" "$STATE/calls.log" 2>/dev/null || true)
  if (( got == 0 )); then pass "keine Calls: ${needle}"; else fail "Calls vorhanden (sollte 0): ${needle} (ist ${got})"; fi
}
assert_state() { # <file> <needle>
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"; else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_state_regex() {
  if [[ -f "$1" ]] && /bin/grep -qE -- "$2" "$1"; then pass "$(basename "$1") matcht: $2"; else fail "$(basename "$1") matcht NICHT: $2"; fi
}
assert_file() { if [[ -f "$1" ]]; then pass "Datei: ${1#"$WORK_DIR"/}"; else fail "Datei fehlt: ${1#"$WORK_DIR"/}"; fi; }
assert_no_file() { if [[ -e "$1" || -L "$1" ]]; then fail "Datei existiert (sollte nicht): ${1#"$WORK_DIR"/}"; else pass "Datei existiert nicht: ${1#"$WORK_DIR"/}"; fi; }
assert_perm() { local got; got=$(stat -c '%a' "$1" 2>/dev/null || true); if [[ "$got" == "$2" ]]; then pass "Rechte ${2}: ${1#"$WORK_DIR"/}"; else fail "Rechte ${got:-?}, erwartet ${2}: ${1#"$WORK_DIR"/}"; fi; }

ENV_FILE="$MK/opt/openalgo/.env"
UNIT_PATH="$MK/etc/systemd/system/openalgo.service"
NGINX_PATH="$MK/etc/nginx/sites-available/openalgo.conf"
PORT_FILE="$MK/opt/openalgo/PORT"
VERSION_FILE="$MK/opt/openalgo/VERSION"

echo "════════════════════════════════════════════════════════════"
echo " 🧪 OpenAlgoServer Mock-Harness – $(date +%H:%M:%S)"
echo "════════════════════════════════════════════════════════════"

# ══════════════════════════ A. Hilfe & Validierung ══════════════════════════
t "A1 --help"
reset_state
run --help
assert_exit 0
assert_out "OpenAlgo – Proxmox-VE-Installer"
assert_out "--update"
assert_out "--non-interactive"
assert_out "--status"
assert_out "--uninstall"
assert_out "1024–65535"

t "A2 ungültiger Port"
reset_state
run --port 80 --non-interactive
assert_nonzero
assert_out "Ungültiger Port"

t "A3 reservierter Port 5000"
reset_state
run --port 5000 --non-interactive
assert_nonzero
assert_out "intern reserviert"

t "A4 reservierter Port 8765"
reset_state
run --port 8765 --non-interactive
assert_nonzero
assert_out "intern reserviert"

t "A5 ungültige CT-ID"
reset_state
run --id abc --non-interactive
assert_nonzero
assert_out "muss numerisch"

t "A6 ungültige statische IP"
reset_state
run --ip 192.168.1.50 --non-interactive
assert_nonzero
assert_out "Ungültige statische IP"

t "A7 Gateway ohne IP"
reset_state
run --gateway 192.168.1.1 --non-interactive
assert_nonzero
assert_out "erfordert eine statische IP"

t "A8 unbekannte Option"
reset_state
run --gibtsnicht --non-interactive
assert_nonzero
assert_out "Unbekannte Option"

t "A9 Disk zu klein"
reset_state
run --rootfs 4 --non-interactive
assert_nonzero
assert_out "mindestens 8 GB"

t "A10 RAM zu klein"
reset_state
run --memory 512 --non-interactive
assert_nonzero
assert_out "mindestens 1024 MB"

t "A11 innerer Script-Syntaxcheck"
reset_state
awk "/setup-inner.sh\" <<'INNEREOF'/{f=1;next} /^INNEREOF\$/{f=0} f" "$INSTALLER" > "$WORK_DIR/inner.sh"
if [[ -s "$WORK_DIR/inner.sh" ]] && bash -n "$WORK_DIR/inner.sh" 2>"$WORK_DIR/inner.err"; then
  pass "inner bash -n OK ($(wc -l < "$WORK_DIR/inner.sh") Zeilen)"
else
  fail "inner bash -n fehlgeschlagen" "$(cat "$WORK_DIR/inner.err" 2>/dev/null || echo 'Extraktion leer')"
fi

t "A12 bash -c \$0-Muster (Option direkt hinter Script-String)"
reset_state
run_bashc_direct --help
assert_exit 0
assert_out "OpenAlgo – Proxmox-VE-Installer"

t "A13 One-Liner-Muster (bash -c … -- --help)"
reset_state
run_oneliner --help
assert_exit 0
assert_out "OpenAlgo – Proxmox-VE-Installer"

# ══════════════════════════ B. Installation (Host) ══════════════════════════
t "B1 Standard-Install (ID 250, DHCP, Port 8080)"
reset_state
run --non-interactive --id 250
assert_exit 0
assert_out "Storage automatisch gewählt: local ("
assert_out "Template (vorhanden): local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_out "systemctl is-active openalgo → active"
assert_out "systemctl is-active nginx → active"
assert_out "Web-UI im Container: HTTP 200"
assert_out "Health-Check vom Host: /auth/check-setup → HTTP 200"
assert_out "http://10.120.5.77:8080/"
assert_out "Erster Start: http://10.120.5.77:8080/setup"
assert_out "Root-PW"
assert_out "--update"
assert_calls 1 "pct create 250 local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_calls 1 "--hostname openalgo"
assert_calls 1 "--cores 2"
assert_calls 1 "--memory 2048"
assert_calls 1 "--swap 2048"
assert_calls 1 "--rootfs local:12"
assert_calls 1 "--unprivileged 1"
assert_calls 1 "--features nesting=1,keyctl=1"
assert_calls 1 "--onboot 1"
assert_calls 1 "--start 1"
assert_calls 1 "name=eth0,bridge=vmbr0,ip=dhcp"
assert_calls 1 "--nameserver 1.1.1.1 8.8.8.8"
assert_calls 1 "pct push 250"
assert_calls 1 "MODE=install PORT=8080"
assert_calls 1 "MODE=install"
assert_state "$STATE/ct_250.create" "--hostname openalgo"
assert_file "$STATE/ct_250.openalgo-active"
assert_file "$STATE/ct_250.nginx-active"
assert_no_calls "pveam download"

t "B2 nächste freie ID via pvesh nextid"
reset_state
run --non-interactive
assert_exit 0
assert_out "Nächste freie CT-ID: 200"
assert_calls 1 "pct create 200 "
assert_state "$STATE/ct_200.create" "--hostname openalgo"

t "B3 belegte Fremd-ID wird nicht angefasst"
reset_state
seed_ct 250 running fremd
run --non-interactive --id 250
assert_nonzero
assert_out "bereits belegt"
assert_no_calls "pct create"
assert_no_calls "pct destroy"

t "B4 belegte ID durch VM (qm) → find_free_id überspringt"
reset_state
echo "200  somevm  -  stopped  16G  -" >> "$STATE/qm-list.txt"
sed -i 's/^200  somevm.*/200 vmhalt - stopped 16G -/' "$STATE/qm-list.txt"
run --non-interactive
assert_exit 0
assert_out "Nächste freie CT-ID: 201"
assert_calls 1 "pct create 201 "

t "B5 existierender OpenAlgo-CT → automatisch Update"
reset_state
seed_ct 205 running openalgo
run --non-interactive
assert_exit 0
assert_out "existiert bereits – führe Update aus."
assert_no_calls "pct create"
assert_calls 1 "MODE=update PORT=8080"
assert_calls 1 "pct exec 205 inner MOCKRUN"

t "B6 fremder Container mit Hostname openalgo und expliziter anderer ID → Fehler"
reset_state
seed_ct 205 running openalgo
run --non-interactive --id 250
assert_nonzero
assert_out "trägt bereits den Hostnamen 'openalgo'"
assert_no_calls "pct create"

t "B7 vorhandenes Template: arm64-Datei wird ignoriert"
reset_state
echo "local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst 120.0MB" >> "$STATE/templates.list"
run --non-interactive --id 250
assert_exit 0
assert_out "debian-13-standard_13.6-1_amd64.tar.zst"
assert_no_out "debian-13-standard_13.6-1_arm64.tar.zst 123"
assert_calls 1 "pct create 250 local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"

t "B8 Template fehlt → Download wählt amd64 (nicht arm64)"
reset_state
: > "$STATE/templates.list"
printf 'debian-13-standard_13.7-1_arm64.tar.zst\ndebian-13-standard_13.6-1_amd64.tar.zst\n' > "$STATE/templates.avail"
run --non-interactive --id 250
assert_exit 0
assert_out "Lade Template debian-13-standard_13.6-1_amd64.tar.zst"
assert_calls 1 "pveam download local debian-13-standard_13.6-1_amd64.tar.zst"
assert_no_calls "pveam download local debian-13-standard_13.7-1_arm64.tar.zst"

t "B9 Thin-Pool mit genug Reserve wird bevorzugt"
reset_state
echo "default" > "$STATE/pvesm_mode"
run --non-interactive --id 250
assert_exit 0
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool"
assert_calls 1 "--rootfs local-lvm:12"

t "B10 Thin-Pool ohne Reserve → dir-Storage (25-%-Regel)"
reset_state
run --non-interactive --id 250
assert_exit 0
assert_out "Storage automatisch gewählt: local ("
assert_out "Kein Thin-Pool mit genug Platz/Reserve"
assert_no_calls "--rootfs local-lvm"

t "B11 PVE-8-GiB-mit-%-Format wird korrekt geparst"
reset_state
cat > "$STATE/storage_rootdir.txt" <<'TXT'
Name             Type     Status           Total            Used       Available        %
local             dir     active          120.00 GiB       20.00 GiB    100.00 GiB    16.67%
local-lvm     lvmthin     active          500.00 GiB      100.00 GiB    400.00 GiB    20.00%
TXT
run --non-interactive --id 250
assert_exit 0
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool"
assert_calls 1 "--rootfs local-lvm:12"

t "B12 kein Storage hat genug Platz → Abbruch vor pct create"
reset_state
echo "none" > "$STATE/pvesm_mode"
run --non-interactive --id 250
assert_nonzero
assert_out "Kein Storage hat genug freien Platz"
assert_no_calls "pct create"
assert_no_calls "pct destroy"

t "B13 Storage explizit: gültig / ungültig"
reset_state
run --non-interactive --id 250 --storage local --port 8090
assert_exit 0
assert_calls 1 "--rootfs local:12"
reset_state
run --non-interactive --id 250 --storage gibtsnicht
assert_nonzero
assert_out "existiert nicht oder unterstützt kein rootdir"
assert_no_calls "pct create"

t "B14 statische IP, Gateway, Passwort, Custom-Port 8090"
reset_state
run --non-interactive --id 250 --ip 192.168.1.50/24 --gateway 192.168.1.1 --password Geheim123 --port 8090
assert_exit 0
assert_calls 1 "name=eth0,bridge=vmbr0,ip=192.168.1.50/24,gw=192.168.1.1"
assert_calls 1 "--password Geheim123"
assert_out "Root-PW   : Geheim123"
assert_out "http://192.168.1.50:8090/"
assert_calls 1 "PUBLIC_HOST=192.168.1.50"
assert_calls 1 "PORT=8090"
assert_state "$PORT_FILE" "8090"
assert_state "$ENV_FILE" "HOST_SERVER = 'http://192.168.1.50:8090'"
assert_state "$NGINX_PATH" "listen 8090;"

t "B15 Auto-generiertes Root-Passwort wird angezeigt"
reset_state
run --non-interactive --id 250
assert_exit 0
assert_oregex "Root-PW   : [A-Za-z0-9-]{8,}"

t "B16 pct create schlägt fehl → Aufräumen + Fehlerkette"
reset_state
touch "$STATE/create_fail"
run --non-interactive --id 250
assert_nonzero
assert_out "pct create 250 fehlgeschlagen"
assert_out "FEHLER"
assert_out "Phase     : Container-Erstellung"

t "B17 pct create halb fertig (ID belegt) → destroy --purge"
reset_state
touch "$STATE/create_partial"
run --non-interactive --id 250
assert_nonzero
assert_calls 1 "pct destroy 250 --purge"

t "B18 setup-inner schlägt fehl → Fehlerkette + Container bleibt"
reset_state
touch "$STATE/setup_fail"
run --non-interactive --id 250
assert_nonzero
assert_out "FEHLER"
assert_out "Phase     : App-Installation im Container"
assert_out "Container bleibt zur Inspektion bestehen"
assert_no_calls "pct destroy 250"

t "B19 Service-Readiness schlägt fehl (innerer Health-Check)"
reset_state
touch "$STATE/service_fail"
run --non-interactive --id 250
assert_nonzero
assert_out "FEHLER"
assert_out "OpenAlgo antwortet nicht auf /auth/check-setup"

t "B20 Host-Health-Check schlägt fehl"
reset_state
touch "$STATE/host_curl_fail"
run --non-interactive --id 250
assert_nonzero
assert_out "Health-Check vom Host nicht erreichbar"
assert_no_calls "pct destroy 250"

t "B20b transientes 000 im Container-Check → Retry gelingt"
reset_state
touch "$STATE/pct_curl_once_fail"
run --non-interactive --id 250
assert_exit 0
assert_out "Web-UI im Container: HTTP 200"
assert_file "$STATE/pct_curl_failed_once"

t "B21 falsche Startseite → Fehler"
reset_state
touch "$STATE/no_page"
run --non-interactive --id 250
assert_nonzero
assert_out "enthält nicht 'OpenAlgo'"

t "B22 nginx -t schlägt fehl → Abbruch"
reset_state
touch "$STATE/nginx_t_fail"
run --non-interactive --id 250
assert_nonzero
assert_out "nginx-Konfiguration ungültig"

t "B23 keine Template-Architektur für Host → Fehler"
reset_state
: > "$STATE/templates.list"
printf 'debian-13-standard_13.6-1_arm64.tar.zst\n' > "$STATE/templates.avail"
run --non-interactive --id 250
assert_nonzero
assert_out "Kein Debian-13/12-Template für Architektur 'amd64'"
assert_no_calls "pveam download"
assert_no_calls "pct create"

# ══════════════════════════ C. Inner-Script (echt) ══════════════════════════
t "C1 frischer Install: .env, Rechte, Unit, nginx, PORT/VERSION"
reset_state
run --non-interactive --id 250
assert_exit 0
assert_file "$MK/opt/openalgo/app.py"
if [[ -d "$MK/opt/openalgo/.git" ]]; then pass "Git-Checkout (.git) vorhanden"; else fail ".git-Verzeichnis fehlt"; fi
assert_file "$MK/opt/openalgo/.env"
assert_perm "$ENV_FILE" 600
assert_file "$MK/opt/openalgo/install/openalgo-gunicorn.sh"
assert_file "$PORT_FILE"
assert_file "$VERSION_FILE"
assert_state "$PORT_FILE" "8080"
assert_state "$VERSION_FILE" "version=2.0.4.4"
assert_state "$VERSION_FILE" "mode=install"
assert_state "$VERSION_FILE" "commit=abc1234"
assert_state "$VERSION_FILE" "upstream=marketcalls/openalgo"

assert_state "$ENV_FILE" "HOST_SERVER = 'http://10.120.5.77:8080'"
assert_state "$ENV_FILE" "WEBSOCKET_URL = 'ws://10.120.5.77:8080/ws'"
assert_state "$ENV_FILE" "CORS_ALLOWED_ORIGINS = 'http://10.120.5.77:8080'"
assert_state "$ENV_FILE" "TRUST_PROXY_HEADERS = 'TRUE'"
assert_state "$ENV_FILE" "FLASK_HOST_IP = '127.0.0.1'"
assert_state "$ENV_FILE" "FLASK_PORT = '5000'"
assert_state "$ENV_FILE" "FLASK_DEBUG = 'False'"
assert_state "$ENV_FILE" "FLASK_ENV = 'production'"
assert_state "$ENV_FILE" "WEBSOCKET_HOST = '127.0.0.1'"
assert_state "$ENV_FILE" "WEBSOCKET_PORT = '8765'"
assert_state "$ENV_FILE" "BROKER_API_KEY = ''"
assert_state "$ENV_FILE" "BROKER_API_SECRET = ''"
assert_state "$ENV_FILE" "BROKER_API_KEY_MARKET = ''"
assert_state "$ENV_FILE" "BROKER_API_SECRET_MARKET = ''"
assert_state "$ENV_FILE" "REDIRECT_URL = ''"
if /bin/grep -qF "PLACEHOLDER" "$ENV_FILE"; then
  fail ".env enthält noch PLATZHALTER"
else
  pass ".env enthält keine Platzhalter mehr"
fi
k1=$(sed -n "s/^APP_KEY = '\(.*\)'/\1/p" "$ENV_FILE")
p1=$(sed -n "s/^API_KEY_PEPPER = '\(.*\)'/\1/p" "$ENV_FILE")
f1=$(sed -n "s/^FERNET_SALT = '\(.*\)'/\1/p" "$ENV_FILE")
if [[ "$k1" =~ ^[0-9a-f]{64}$ && "$p1" =~ ^[0-9a-f]{64}$ && "$f1" =~ ^[0-9a-f]{64}$ && "$k1" != "$p1" && "$p1" != "$f1" ]]; then
  pass "APP_KEY / API_KEY_PEPPER / FERNET_SALT: je 64 hex, verschieden"
else
  fail "Secrets ungültig" "APP_KEY=$k1 PEPPER=$p1 SALT=$f1"
fi

assert_state "$UNIT_PATH" "User=openalgo"
assert_state "$UNIT_PATH" "Group=openalgo"
assert_state "$UNIT_PATH" "After=network-online.target"
assert_state "$UNIT_PATH" "ExecStart=/bin/bash $MK/opt/openalgo/install/openalgo-gunicorn.sh --venv $MK/opt/openalgo/.venv --bind 127.0.0.1:5000 --log-level info"
assert_state "$UNIT_PATH" "Restart=always"
assert_state "$UNIT_PATH" "WantedBy=multi-user.target"
if /bin/grep -qE '^User=root' "$UNIT_PATH"; then fail "Unit läuft als root"; else pass "Unit läuft nicht als root"; fi
assert_state "$UNIT_PATH" "NUMBA_CACHE_DIR=$MK/opt/openalgo/tmp/numba_cache"
assert_state "$UNIT_PATH" "LLVMLITE_TMPDIR=$MK/opt/openalgo/tmp"
assert_state "$UNIT_PATH" "MPLCONFIGDIR=$MK/opt/openalgo/tmp/matplotlib"

assert_state "$NGINX_PATH" "listen 8080;"
assert_state "$NGINX_PATH" "proxy_pass http://127.0.0.1:8765;"
assert_state "$NGINX_PATH" "proxy_pass http://127.0.0.1:8765/;"
assert_state "$NGINX_PATH" "proxy_pass http://127.0.0.1:5000;"
assert_state "$NGINX_PATH" "location = /ws"
assert_state "$NGINX_PATH" "location /socket.io/"
assert_state "$NGINX_PATH" "client_max_body_size 100m;"
assert_state "$NGINX_PATH" "location = /__openalgo_mobile.css"
assert_state "$NGINX_PATH" "alias $MK/opt/openalgo-mobile.css;"
assert_state "$NGINX_PATH" "sub_filter '</head>' '<link rel=\"stylesheet\" href=\"/__openalgo_mobile.css\">\\n</head>';"
assert_state "$NGINX_PATH" "sub_filter_once on;"
assert_state "$NGINX_PATH" "proxy_set_header Accept-Encoding \"\";"
assert_file "$MK/opt/openalgo-mobile.css"
assert_perm "$MK/opt/openalgo-mobile.css" 644
assert_state "$MK/opt/openalgo-mobile.css" "overflow-x: clip; overscroll-behavior-x: none;"
assert_state "$MK/opt/openalgo-mobile.css" "min-height: 40px;"
assert_state "$NGINX_PATH" "proxy_set_header Upgrade \$http_upgrade;"
assert_state "$NGINX_PATH" "proxy_set_header Connection \"\";"
assert_state "$NGINX_PATH" "X-Real-IP \$remote_addr;"
if [[ -L "$MK/etc/nginx/sites-enabled/openalgo.conf" ]]; then pass "nginx-Site aktiviert (Symlink)"; else fail "nginx-Site-Symlink fehlt"; fi
assert_no_file "$MK/etc/nginx/sites-enabled/default"

for d in db log tmp/numba_cache tmp/matplotlib strategies/scripts strategies/examples keys; do
  if [[ -d "$MK/opt/openalgo/$d" ]]; then pass "Verzeichnis vorhanden: $d"; else fail "Verzeichnis fehlt: $d"; fi
done
assert_perm "$MK/opt/openalgo/keys" 700
assert_perm "$MK/opt/openalgo/.env" 600

assert_calls 1 "apt-get install -y -qq --no-install-recommends ca-certificates curl git nginx openssl"
assert_calls 1 "git clone --depth 1 --branch main https://github.com/marketcalls/openalgo.git"
assert_calls 1 "uv venv --python 3.12"
assert_calls 1 "uv pip install --python $MK/opt/openalgo/.venv/bin/python -r $MK/opt/openalgo/requirements-nginx.txt"
assert_calls 1 "nginx -t"
assert_calls 1 "systemctl enable openalgo.service nginx.service"
assert_calls 1 "systemctl restart openalgo.service"
assert_calls 1 "systemctl restart nginx.service"
assert_calls 1 "chown -R openalgo:openalgo $MK/opt/openalgo"
assert_calls 1 "curl -LsSf --retry 3 --connect-timeout 15 https://astral.sh/uv/install.sh"
assert_file "$MK/var/log/openalgo-setup.log"
assert_state "$MK/var/log/openalgo-setup.log" "OK: OpenAlgo install abgeschlossen"

t "C2 Update: git fetch/reset, User-Daten + Secrets bleiben, URL aktualisiert"
reset_state
seed_ct 205 running openalgo 10.120.9.9 8080
echo "10.120.5.77" > "$STATE/ct_205.ip"
echo "def5678" > "$STATE/commit"
run --non-interactive --id 205
assert_exit 0
assert_out "Code aktualisiert (abc1234 → def5678)"
assert_calls 1 "git -C $MK/opt/openalgo fetch --depth 1 origin main"
assert_calls 1 "git -C $MK/opt/openalgo reset --hard FETCH_HEAD"
assert_no_calls "git clone"
assert_state "$ENV_FILE" "APP_KEY = 'seed-app-key-seed-app-key-seed-app-key-seed-app-key-seed-app-key-1234'"
assert_state "$ENV_FILE" "API_KEY_PEPPER = 'seed-pepper-seed-pepper-seed-pepper-seed-pepper-seed-pepper-1234'"
assert_state "$ENV_FILE" "BROKER_API_KEY = 'mein-broker-key'"
assert_state "$ENV_FILE" "HOST_SERVER = 'http://10.120.5.77:8080'"
assert_state "$ENV_FILE" "WEBSOCKET_URL = 'ws://10.120.5.77:8080/ws'"
assert_state "$ENV_FILE" "CORS_ALLOWED_ORIGINS = 'http://10.120.5.77:8080'"
assert_state "$MK/opt/openalgo/db/openalgo.db" "db-inhalt"
assert_state "$MK/opt/openalgo/strategies/scripts/meine.py" "meine Strategie"
assert_state "$VERSION_FILE" "mode=update"
assert_state "$VERSION_FILE" "commit=def5678"
assert_perm "$ENV_FILE" 600
assert_perm "$MK/opt/openalgo/db/openalgo.db" 600
assert_perm "$MK/opt/openalgo/keys" 700
assert_calls 1 "uv pip install --python $MK/opt/openalgo/.venv/bin/python -r $MK/opt/openalgo/requirements-nginx.txt"
assert_no_calls "curl -LsSf --retry 3 --connect-timeout 15 https://astral.sh/uv/install.sh"

t "C3 Update: gespeicherter Custom-Port wird erkannt, --port überschreibt"
reset_state
seed_ct 205 running openalgo 10.120.9.9 8090
echo "10.120.5.77" > "$STATE/ct_205.ip"
echo "def5678" > "$STATE/commit"
run --non-interactive --id 205
assert_exit 0
assert_out "http://10.120.5.77:8090/"
assert_state "$NGINX_PATH" "listen 8090;"
assert_state "$ENV_FILE" "HOST_SERVER = 'http://10.120.5.77:8090'"
reset_state
seed_ct 205 running openalgo 10.120.9.9 8090
echo "10.120.5.77" > "$STATE/ct_205.ip"
run --non-interactive --id 205 --port 8095
assert_exit 0
assert_state "$PORT_FILE" "8095"
assert_state "$NGINX_PATH" "listen 8095;"
assert_state "$ENV_FILE" "HOST_SERVER = 'http://10.120.5.77:8095'"
assert_state "$ENV_FILE" "WEBSOCKET_URL = 'ws://10.120.5.77:8095/ws'"

t "C4 Update: CT gestoppt → wird gestartet, Update läuft"
reset_state
seed_ct 205 stopped openalgo 10.120.9.9 8080
rm -f "$STATE/ct_205.openalgo-active" "$STATE/ct_205.nginx-active"
run --non-interactive --id 205
assert_exit 0
assert_out "läuft nicht (Status: stopped) – starte ihn"
assert_calls 1 "pct start 205"
assert_calls 1 "pct exec 205 inner MOCKRUN"

t "C5 Update: fehlende TRUST_PROXY_HEADERS-Zeile wird ergänzt"
reset_state
seed_ct 205 running openalgo 10.120.9.9 8080
sed -i '/^TRUST_PROXY_HEADERS/d' "$ENV_FILE"
run --non-interactive --id 205
assert_exit 0
assert_state "$ENV_FILE" "TRUST_PROXY_HEADERS = 'TRUE'"

t "C6 Update: uv/pip-Fehler bricht mit Diagnose ab"
reset_state
seed_ct 205 running openalgo 10.120.9.9 8080
touch "$STATE/uv_fail"
run --non-interactive --id 205
assert_nonzero
assert_out "mock: uv pip install fehlgeschlagen"
assert_out "FEHLER"

# ══════════════════════════ D. Status & Uninstall ═══════════════════════════
t "D1 Status: laufende Installation"
reset_state
seed_ct 205 running openalgo 10.120.9.9 8080
run --status --id 205
assert_exit 0
assert_out "Container : 205 (openalgo) – running"
assert_out "Service   : openalgo aktiv"
assert_out "nginx     : aktiv"
assert_out "Web-UI    : http://10.120.9.9:8080/ (HTTP 200)"
assert_out "version=2.0.4.4"

t "D2 Status: findet CT über Hostname (ohne --id)"
reset_state
seed_ct 207 running openalgo 10.120.9.9 8080
run --status
assert_exit 0
assert_out "Container : 207 (openalgo) – running"
assert_out "Web-UI    : http://10.120.9.9:8080/ (HTTP 200)"

t "D3 Status: gestoppter CT"
reset_state
seed_ct 205 stopped openalgo 10.120.9.9 8080
run --status --id 205
assert_exit 0
assert_out "läuft nicht – Service/Web-UI ohne Start nicht prüfbar"

t "D4 Status: kein Container vorhanden"
reset_state
run --status
assert_exit 0
assert_out "Kein Container mit Hostname 'openalgo' gefunden"

t "D5 Status: Service inaktiv wird gemeldet"
reset_state
seed_ct 205 running openalgo 10.120.9.9 8080
rm -f "$STATE/ct_205.openalgo-active"
run --status --id 205
assert_exit 0
assert_out "Service   : openalgo NICHT aktiv"
assert_out "nginx     : aktiv"

t "D6 Uninstall ohne --yes (nicht-interaktiv) → Abbruch"
reset_state
seed_ct 205 running openalgo
set +e
( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
    MOCK_STATE_DIR="$STATE" HOME=/root TERM=dumb LANG=C.UTF-8 \
    bash "$INSTALLER" --uninstall --id 205 </dev/null >"$OUT" 2>&1 )
RC=$?
set -e
assert_nonzero
assert_out "Keine Bestätigung erhalten"
assert_no_calls "pct destroy"

t "D7 Uninstall --yes → stop + destroy --purge"
reset_state
seed_ct 205 running openalgo
run --uninstall --id 205 --yes
assert_exit 0
assert_calls 1 "pct stop 205"
assert_calls 1 "pct destroy 205 --purge"
assert_out "Container 205 gelöscht."

t "D8 Uninstall: kein Container → nichts zu tun"
reset_state
run --uninstall --yes
assert_exit 0
assert_out "Kein Container mit Hostname 'openalgo' gefunden – nichts zu tun."
assert_no_calls "pct destroy"

t "D9 Update: unbekannte CT-ID → Fehler"
reset_state
run --update --id 999 --non-interactive
assert_nonzero
assert_out "Container 999 existiert nicht."

t "D10 Update: kein Container vorhanden → Fehler"
reset_state
run --update --non-interactive
assert_nonzero
assert_out "Kein Container mit Hostname 'openalgo' gefunden"

echo
echo "════════════════════════════════════════════════════════════"
echo " Ergebnis: $PASS PASS, $FAIL FAIL"
echo "════════════════════════════════════════════════════════════"
if (( FAIL > 0 )); then exit 1; fi
exit 0
