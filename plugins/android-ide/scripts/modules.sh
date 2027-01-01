#!/bin/sh
# Optional modular toolchains & unified updater for Android IDE + Pi-Agent (Ubuntu 26.04, ARM64/x86_64).
# Reuses the single Ubuntu rootfs, OpenJDK, Node.js 22, Python 3, code-server & pi-bansos.
set -e

export DEBIAN_FRONTEND=noninteractive
export HOME=/root
if [ -f /etc/profile.d/android-ide.sh ]; then . /etc/profile.d/android-ide.sh || true; fi

MOD_PROFILE=/etc/profile.d/android-ide-modules.sh
RAW_BASE="${OM_PI_EXT:-https://raw.githubusercontent.com/JINROO1/JinPluginsOPM/main/plugins/android-ide/pi-extension}"
RAW_ROOT="${RAW_BASE%/*}"

ARCH=$(uname -m)
case "$ARCH" in
  aarch64|arm64) GO_ARCH=arm64; BIN_ARCH=arm64; NODE_ARCH=arm64 ;;
  x86_64|amd64)  GO_ARCH=amd64; BIN_ARCH=amd64; NODE_ARCH=x64 ;;
  *) echo "Unsupported arch: $ARCH"; exit 1 ;;
esac

GO_VER=go1.27.5
CADDY_VER=2.11.9
CF_VER=2026.12.2
JADX_VER=1.5.7
APKTOOL_VER=3.0.3

write_profile() {
  cat > "$MOD_PROFILE" <<'EOF'
export GOPATH=/root/go
export CARGO_HOME=/root/.cargo
export RUSTUP_HOME=/root/.rustup
export BLOOD_HOME=/root/.blood
if [ -d /root/.cargo/bin ]; then PATH="/root/.cargo/bin:$PATH"; fi
if [ -d /opt/go/bin ]; then PATH="/opt/go/bin:$PATH"; fi
if [ -d /root/go/bin ]; then PATH="/root/go/bin:$PATH"; fi
if [ -d /root/.local/bin ]; then PATH="/root/.local/bin:$PATH"; fi
if [ -d /opt/jadx/bin ]; then PATH="/opt/jadx/bin:$PATH"; fi
if [ -d /root/.blood/bin ]; then PATH="/root/.blood/bin:$PATH"; fi
export PATH
EOF
  . "$MOD_PROFILE" || true
}

cs_ext() {
  if [ -x /opt/code-server/bin/code-server ]; then
    /opt/code-server/bin/code-server --install-extension "$1" >/dev/null 2>&1 || true
  fi
}

gh_latest_tag() {
  curl -fsSL --max-time 15 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null \
    | python3 -c 'import json,sys; print((json.load(sys.stdin).get("tag_name") or "").strip())' 2>/dev/null \
    || true
}

latest_node22() {
  curl -fsSL --max-time 15 "https://nodejs.org/dist/latest-v22.x/SHASUMS256.txt" 2>/dev/null \
    | python3 -c 'import re,sys; m=re.search(r"node-(v22\.[0-9]+\.[0-9]+)-",sys.stdin.read()); print(m.group(1) if m else "")' 2>/dev/null \
    || true
}

latest_gradle8() {
  curl -fsSL --max-time 15 "https://services.gradle.org/versions/all" 2>/dev/null \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next((x["version"] for x in d if x.get("version","").startswith("8.") and not x.get("snapshot") and not x.get("milestoneFor") and not x.get("rcFor") and not x.get("broken")), ""))' 2>/dev/null \
    || true
}

latest_go() {
  curl -fsSL --max-time 15 "https://go.dev/VERSION?m=text" 2>/dev/null | head -n 1 | tr -d '\r\n' || true
}

npm_latest() {
  command -v npm >/dev/null 2>&1 || return 0
  npm view "$1" version 2>/dev/null | tr -d '\r\n' || true
}

ver_norm() {
  printf '%s' "${1:-}" | sed 's/^v//' | tr -d '\r\n '
}

cmp_line() {
  label="$1"; cur="$2"; lat="$3"
  cn=$(ver_norm "$cur"); ln=$(ver_norm "$lat")
  if [ -z "$ln" ]; then
    printf "[??] %-12s %s (unable to fetch latest)\n" "$label" "${cur:-installed}"
  elif [ "$cn" = "$ln" ] || printf '%s' "$cn" | grep -Fq "$ln"; then
    printf "[OK] %-12s %s\n" "$label" "$cur"
  else
    printf "[UP] %-12s %s -> %s\n" "$label" "${cur:-unknown}" "$lat"
  fi
}

inst_rust() {
  if [ -x /root/.cargo/bin/rustc ]; then
    echo "[OK] rust already installed ($(/root/.cargo/bin/rustc --version 2>/dev/null || echo installed))"
    return 0
  fi
  echo "[mod] Installing Rust toolchain (rustup + cargo + rustfmt + clippy)..."
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal
  . "$MOD_PROFILE" 2>/dev/null || true
  export PATH="/root/.cargo/bin:$PATH"
  /root/.cargo/bin/rustup component add rustfmt clippy || true
  if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME" ]; then
    /root/.cargo/bin/rustup target add aarch64-linux-android armv7-linux-androideabi || true
  fi
  cs_ext rust-lang.rust-analyzer
  write_profile
  echo "[OK] rust ready"
}

inst_go() {
  target_ver="${1:-$GO_VER}"
  if [ -x /opt/go/bin/go ] && /opt/go/bin/go version 2>/dev/null | grep -q "$target_ver"; then
    echo "[OK] go already installed ($(/opt/go/bin/go version 2>/dev/null || echo $target_ver))"
    return 0
  fi
  echo "[mod] Installing $target_ver (linux-$GO_ARCH)..."
  rm -rf /opt/go /tmp/go.tgz
  curl -fL -o /tmp/go.tgz "https://go.dev/dl/${target_ver}.linux-${GO_ARCH}.tar.gz"
  tar -C /opt -xzf /tmp/go.tgz
  rm -f /tmp/go.tgz
  mkdir -p /root/go/bin
  cs_ext golang.go
  write_profile
  echo "[OK] go ready ($target_ver)"
}

inst_web_rn() {
  echo "[mod] Installing Web & React Native / Expo CLI stack..."
  command -v npm >/dev/null 2>&1 || { echo "[!] npm missing"; return 1; }
  npm install -g pnpm yarn typescript tsx vite @expo/cli eas-cli
  cs_ext dbaeumer.vscode-eslint
  cs_ext esbenp.prettier-vscode
  echo "[OK] web_rn ready"
}

inst_python() {
  echo "[mod] Installing Python Data & API Lab (uv + ruff + httpie + sqlite3)..."
  apt-get update -qq && apt-get -y -qq install sqlite3 || true
  if [ ! -x /root/.local/bin/uv ]; then
    curl -fsSL https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
  fi
  export PATH="/root/.local/bin:$PATH"
  /root/.local/bin/uv tool install ruff || true
  /root/.local/bin/uv tool install httpie || true
  cs_ext ms-python.python
  write_profile
  echo "[OK] python ready"
}

inst_server() {
  cv="${1:-$CADDY_VER}"; cfv="${2:-$CF_VER}"
  cv="${cv#v}"
  echo "[mod] Installing Self-Hosting & Tunnel stack (Caddy v$cv + cloudflared $cfv + sqlite3)..."
  apt-get update -qq && apt-get -y -qq install sqlite3 || true
  if [ ! -x /usr/local/bin/caddy ] || ! /usr/local/bin/caddy version 2>/dev/null | grep -Fq "$cv"; then
    rm -rf /tmp/caddy /tmp/caddy.tgz
    mkdir -p /tmp/caddy
    curl -fL -o /tmp/caddy.tgz "https://github.com/caddyserver/caddy/releases/download/v${cv}/caddy_${cv}_linux_${BIN_ARCH}.tar.gz"
    tar -xzf /tmp/caddy.tgz -C /tmp/caddy caddy
    mv /tmp/caddy/caddy /usr/local/bin/caddy
    chmod 755 /usr/local/bin/caddy
    rm -rf /tmp/caddy /tmp/caddy.tgz
  fi
  if [ ! -x /usr/local/bin/cloudflared ] || ! /usr/local/bin/cloudflared --version 2>/dev/null | grep -Fq "$cfv"; then
    curl -fL -o /usr/local/bin/cloudflared "https://github.com/cloudflare/cloudflared/releases/download/${cfv}/cloudflared-linux-${BIN_ARCH}"
    chmod 755 /usr/local/bin/cloudflared
  fi
  echo "[OK] server ready"
}

inst_reverse() {
  jv="${1:-$JADX_VER}"; av="${2:-$APKTOOL_VER}"
  jv="${jv#v}"; av="${av#v}"
  echo "[mod] Installing APK Reverse & Modding stack (jadx $jv + apktool $av)..."
  if [ ! -x /opt/jadx/bin/jadx ] || ! /opt/jadx/bin/jadx --version 2>&1 | grep -Fq "$jv"; then
    rm -rf /opt/jadx /tmp/jadx.zip
    mkdir -p /opt/jadx
    curl -fL -o /tmp/jadx.zip "https://github.com/skylot/jadx/releases/download/v${jv}/jadx-${jv}.zip"
    unzip -q /tmp/jadx.zip -d /opt/jadx
    chmod 755 /opt/jadx/bin/jadx /opt/jadx/bin/jadx-gui 2>/dev/null || true
    ln -sf /opt/jadx/bin/jadx /usr/local/bin/jadx
    rm -f /tmp/jadx.zip
  fi
  if [ ! -f /opt/apktool/apktool.jar ] || ! /usr/local/bin/apktool --version 2>/dev/null | grep -Fq "$av"; then
    mkdir -p /opt/apktool
    curl -fL -o /opt/apktool/apktool.jar "https://github.com/iBotPeaches/Apktool/releases/download/v${av}/apktool_${av}.jar"
    printf '#!/bin/sh\nexec java -jar /opt/apktool/apktool.jar "$@"\n' > /usr/local/bin/apktool
    chmod 755 /usr/local/bin/apktool
  fi
  write_profile
  echo "[OK] reverse ready"
}

inst_blood() {
  if [ -x /root/.blood/bin/blood ]; then
    echo "[OK] blood already installed ($(/root/.blood/bin/blood --version 2>/dev/null || echo installed))"
    return 0
  fi
  echo "[mod] Installing Blood compiler toolchain (clang + lld + blood)..."
  if ! command -v clang >/dev/null 2>&1 || ! command -v ld.lld >/dev/null 2>&1; then
    apt-get update -qq && apt-get -y -qq install clang lld || true
  fi
  curl -fsSL https://blood-lang.org/install.sh | sh
  write_profile
  if ! /root/.blood/bin/blood --version >/dev/null 2>&1; then
    echo "[!] blood installed, but failed to run --version (on older ARM64 CPUs set BLOOD_CPU=generic)"
  else
    echo "[OK] blood ready ($(/root/.blood/bin/blood --version 2>/dev/null))"
  fi
}

remove_mod() {
  case "$1" in
    rust)    rm -rf /root/.rustup /root/.cargo; echo "[OK] removed rust" ;;
    go)      rm -rf /opt/go; echo "[OK] removed go" ;;
    web_rn)  npm uninstall -g pnpm yarn typescript tsx vite @expo/cli eas-cli >/dev/null 2>&1 || true; echo "[OK] removed web_rn" ;;
    python)  rm -rf /root/.local/bin/uv /root/.local/bin/uvx /root/.local/bin/ruff /root/.local/bin/http /root/.local/share/uv; echo "[OK] removed python" ;;
    server)  rm -f /usr/local/bin/caddy /usr/local/bin/cloudflared; echo "[OK] removed server" ;;
    reverse) rm -rf /opt/jadx /opt/apktool /usr/local/bin/jadx /usr/local/bin/apktool; echo "[OK] removed reverse" ;;
    blood)   rm -rf /root/.blood; echo "[OK] removed blood" ;;
    *) echo "Unknown module: $1"; return 1 ;;
  esac
}

install_mod() {
  case "$1" in
    rust)    inst_rust ;;
    go)      inst_go ;;
    web_rn)  inst_web_rn ;;
    python)  inst_python ;;
    server)  inst_server ;;
    reverse) inst_reverse ;;
    blood)   inst_blood ;;
    all)     for m in rust go web_rn python server reverse blood; do install_mod "$m" || echo "[!] $m failed"; done ;;
    *) echo "Unknown module: $1 (rust|go|web_rn|python|server|reverse|blood|all)"; return 1 ;;
  esac
}

show_status() {
  write_profile
  echo "--- Optional Modules (shared Ubuntu) ---"
  [ -x /root/.cargo/bin/rustc ]   && echo "[OK] rust    $(/root/.cargo/bin/rustc --version 2>/dev/null || echo installed)" || echo "[--] rust    off"
  [ -x /opt/go/bin/go ]           && echo "[OK] go      $(/opt/go/bin/go version 2>/dev/null || echo installed)"           || echo "[--] go      off"
  command -v pnpm >/dev/null 2>&1 && echo "[OK] web_rn  pnpm $(pnpm -v 2>/dev/null || echo installed)"                     || echo "[--] web_rn  off"
  [ -x /root/.local/bin/uv ]      && echo "[OK] python  $(/root/.local/bin/uv --version 2>/dev/null || echo installed)"    || echo "[--] python  off"
  [ -x /usr/local/bin/caddy ]     && echo "[OK] server  caddy $(caddy version 2>/dev/null | head -n 1 || echo installed)"  || echo "[--] server  off"
  [ -x /usr/local/bin/jadx ]      && echo "[OK] reverse jadx $(jadx --version 2>&1 | head -n 1 || echo installed)"         || echo "[--] reverse off"
  [ -x /root/.blood/bin/blood ]   && echo "[OK] blood   $(/root/.blood/bin/blood --version 2>/dev/null || echo installed)" || echo "[--] blood   off"
}

show_live() {
  [ -x /root/.cargo/bin/rustc ]   && echo "rust:ON"    || echo "rust:OFF"
  [ -x /opt/go/bin/go ]           && echo "go:ON"      || echo "go:OFF"
  command -v pnpm >/dev/null 2>&1 && echo "web_rn:ON"  || echo "web_rn:OFF"
  [ -x /root/.local/bin/uv ]      && echo "python:ON"  || echo "python:OFF"
  [ -x /usr/local/bin/caddy ]     && echo "server:ON"  || echo "server:OFF"
  [ -x /usr/local/bin/jadx ]      && echo "reverse:ON" || echo "reverse:OFF"
  [ -x /root/.blood/bin/blood ]   && echo "blood:ON"   || echo "blood:OFF"
}

check_updates() {
  write_profile
  echo "=== Checking updates ($ARCH) ==="
  echo "--- Base Tools ---"
  if [ -x /opt/node/bin/node ]; then
    cmp_line "node" "$(/opt/node/bin/node -v 2>/dev/null)" "$(latest_node22)"
  else
    echo "[--] node         not installed"
  fi
  if [ -x /opt/kotlin/bin/kotlinc ]; then
    kc=$(/opt/kotlin/bin/kotlinc -version 2>&1 | awk '{for(i=1;i<=NF;i++) if($i~/^[0-9]+\.[0-9]+/){print $i; exit}}')
    cmp_line "kotlin" "$kc" "$(gh_latest_tag JetBrains/kotlin)"
  else
    echo "[--] kotlin       not installed"
  fi
  if [ -x /opt/gradle/bin/gradle ]; then
    gv=$(/opt/gradle/bin/gradle --version 2>/dev/null | awk '/^Gradle /{print $2; exit}')
    cmp_line "gradle" "$gv" "$(latest_gradle8)"
  else
    echo "[--] gradle       not installed"
  fi
  if [ -x /opt/code-server/bin/code-server ]; then
    csv=$(/opt/code-server/bin/code-server --version 2>/dev/null | head -n 1 | awk '{print $1}')
    cmp_line "code_server" "$csv" "$(gh_latest_tag coder/code-server)"
  else
    echo "[--] code_server  not installed"
  fi
  if command -v pi >/dev/null 2>&1; then
    piv=$(pi --version 2>/dev/null | head -n 1 | awk '{print $NF}')
    cmp_line "pi" "$piv" "$(npm_latest @earendil-works/pi-coding-agent)"
  else
    echo "[--] pi           not installed"
  fi
  if [ -f /root/.pi/agent/settings.json ] || command -v pi >/dev/null 2>&1; then
    bv=$(python3 -c 'import glob,json,os
p="/root/.pi/agent"
v=""
for f in glob.glob(p+"/npm/**/node_modules/pi-bansos/package.json", recursive=True)+glob.glob("/opt/node/lib/node_modules/pi-bansos/package.json"):
    try: v=json.load(open(f)).get("version",""); break
    except: pass
print(v)' 2>/dev/null || true)
    cmp_line "bansos" "${bv:-installed}" "$(npm_latest pi-bansos)"
  fi
  apt_up=$(apt list --upgradable 2>/dev/null | grep -c '/.*upgradable' || true)
  if [ "${apt_up:-0}" -gt 0 ]; then
    printf "[UP] %-12s %s Ubuntu packages upgradable\n" "apt" "$apt_up"
  else
    printf "[OK] %-12s up to date\n" "apt"
  fi
  if [ "$ARCH" = "x86_64" ] || [ "$ARCH" = "amd64" ]; then
    printf "[--] %-12s run 'update sdk' to check via sdkmanager\n" "sdk"
  else
    printf "[OK] %-12s ARM64 community SDK (check OpenManager updates)\n" "sdk"
  fi
  echo "--- Optional Modules (installed only) ---"
  if [ -x /root/.cargo/bin/rustup ]; then
    rc=$(/root/.cargo/bin/rustup check 2>/dev/null | grep -i 'Update available' | head -n 1 || true)
    if [ -n "$rc" ]; then
      printf "[UP] %-12s %s\n" "rust" "$rc"
    else
      printf "[OK] %-12s %s\n" "rust" "$(/root/.cargo/bin/rustc --version 2>/dev/null || echo installed)"
    fi
  else
    echo "[--] rust         not installed"
  fi
  if [ -x /opt/go/bin/go ]; then
    cmp_line "go" "$(/opt/go/bin/go version 2>/dev/null | awk '{print $3}')" "$(latest_go)"
  else
    echo "[--] go           not installed"
  fi
  if command -v pnpm >/dev/null 2>&1; then
    wo=$(npm outdated -g --depth=0 pnpm yarn typescript tsx vite @expo/cli eas-cli 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
    if [ "${wo:-0}" -gt 0 ]; then
      printf "[UP] %-12s %s npm package(s) outdated\n" "web_rn" "$wo"
    else
      printf "[OK] %-12s pnpm %s\n" "web_rn" "$(pnpm -v 2>/dev/null || echo installed)"
    fi
  else
    echo "[--] web_rn       not installed"
  fi
  if [ -x /root/.local/bin/uv ]; then
    printf "[--] %-12s %s (run 'update python' for uv/ruff/httpie)\n" "python" "$(/root/.local/bin/uv --version 2>/dev/null || echo installed)"
  else
    echo "[--] python       not installed"
  fi
  if [ -x /usr/local/bin/caddy ]; then
    cad=$(/usr/local/bin/caddy version 2>/dev/null | head -n 1 | awk '{print $1}')
    cmp_line "caddy" "$cad" "$(gh_latest_tag caddyserver/caddy)"
  else
    echo "[--] caddy        not installed"
  fi
  if [ -x /usr/local/bin/cloudflared ]; then
    cfv=$(/usr/local/bin/cloudflared --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^20[0-9]{2}\./){print $i; exit}}')
    cmp_line "cloudflared" "$cfv" "$(gh_latest_tag cloudflare/cloudflared)"
  else
    echo "[--] cloudflared  not installed"
  fi
  if [ -x /opt/jadx/bin/jadx ]; then
    cmp_line "jadx" "$(/opt/jadx/bin/jadx --version 2>&1 | head -n 1)" "$(gh_latest_tag skylot/jadx)"
  else
    echo "[--] jadx         not installed"
  fi
  if [ -x /usr/local/bin/apktool ]; then
    cmp_line "apktool" "$(/usr/local/bin/apktool --version 2>/dev/null | head -n 1)" "$(gh_latest_tag iBotPeaches/Apktool)"
  else
    echo "[--] apktool      not installed"
  fi
  if [ -x /root/.blood/bin/blood ]; then
    blv=$(/root/.blood/bin/blood --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^v?[0-9]+\.[0-9]+/){print $i; exit}}')
    cmp_line "blood" "$blv" "$(gh_latest_tag anomalyco/blood)"
  else
    echo "[--] blood        not installed"
  fi
  echo "[--] scripts      run 'update scripts' to sync latest plugin scripts"
}

upd_scripts() {
  echo "[upd] Syncing android-modules, android-ide.ts & AGENTS.md..."
  mkdir -p /root/.pi/agent/extensions
  curl -fsSL --max-time 30 -o /tmp/android-ide.ts.new "$RAW_BASE/android-ide.ts" && mv /tmp/android-ide.ts.new /root/.pi/agent/extensions/android-ide.ts
  curl -fsSL --max-time 30 -o /tmp/AGENTS.md.new "$RAW_BASE/AGENTS.md" && mv /tmp/AGENTS.md.new /root/.pi/agent/AGENTS.md
  curl -fsSL --max-time 30 -o /tmp/android-modules.new "$RAW_ROOT/scripts/modules.sh" && chmod 755 /tmp/android-modules.new && mv /tmp/android-modules.new /usr/local/bin/android-modules
  write_profile
  echo "[OK] scripts updated"
}

upd_apt() {
  echo "[upd] Updating Ubuntu packages..."
  apt-get update && apt-get -y upgrade && apt-get clean
  echo "[OK] apt updated"
}

upd_node() {
  lat=$(latest_node22)
  [ -n "$lat" ] || { echo "[!] Could not detect latest Node 22"; return 1; }
  cur=$(/opt/node/bin/node -v 2>/dev/null || true)
  if [ "$cur" = "$lat" ]; then echo "[OK] node already $cur"; return 0; fi
  echo "[upd] Updating Node.js $cur -> $lat..."
  rm -rf /tmp/n.txz /tmp/n.new && mkdir -p /tmp/n.new
  curl -fL -o /tmp/n.txz "https://nodejs.org/dist/${lat}/node-${lat}-linux-${NODE_ARCH}.tar.xz"
  tar -xJf /tmp/n.txz -C /tmp/n.new --strip-components=1
  rm -rf /opt/node /tmp/n.txz && mv /tmp/n.new /opt/node
  echo "[OK] node updated to $lat"
}

upd_kotlin() {
  lat=$(gh_latest_tag JetBrains/kotlin); lat_n="${lat#v}"
  [ -n "$lat_n" ] || { echo "[!] Could not detect latest Kotlin"; return 1; }
  cur=$(/opt/kotlin/bin/kotlinc -version 2>&1 || true)
  if printf '%s' "$cur" | grep -Fq "$lat_n"; then echo "[OK] kotlin already $lat_n"; return 0; fi
  echo "[upd] Updating Kotlin -> $lat_n..."
  rm -rf /tmp/k.zip /tmp/ke && mkdir -p /tmp/ke
  curl -fL -o /tmp/k.zip "https://github.com/JetBrains/kotlin/releases/download/v${lat_n}/kotlin-compiler-${lat_n}.zip"
  unzip -q /tmp/k.zip -d /tmp/ke
  rm -rf /opt/kotlin && mv /tmp/ke/kotlinc /opt/kotlin && rm -rf /tmp/k.zip /tmp/ke
  echo "[OK] kotlin updated to $lat_n"
}

upd_gradle() {
  lat=$(latest_gradle8)
  [ -n "$lat" ] || { echo "[!] Could not detect latest Gradle 8.x"; return 1; }
  cur=$(/opt/gradle/bin/gradle --version 2>/dev/null | awk '/^Gradle /{print $2; exit}' || true)
  if [ "$cur" = "$lat" ]; then echo "[OK] gradle already $cur"; return 0; fi
  echo "[upd] Updating Gradle $cur -> $lat (8.x line for AGP compatibility)..."
  rm -rf /tmp/g.zip /tmp/ge && mkdir -p /tmp/ge
  curl -fL -o /tmp/g.zip "https://services.gradle.org/distributions/gradle-${lat}-bin.zip"
  unzip -q /tmp/g.zip -d /tmp/ge
  rm -rf /opt/gradle && mv /tmp/ge/gradle-* /opt/gradle && rm -rf /tmp/g.zip /tmp/ge
  echo "[OK] gradle updated to $lat"
}

upd_code_server() {
  [ -x /opt/code-server/bin/code-server ] || { echo "[--] code_server not installed"; return 0; }
  lat=$(gh_latest_tag coder/code-server); lat_n="${lat#v}"
  [ -n "$lat_n" ] || { echo "[!] Could not detect latest code-server"; return 1; }
  cur=$(/opt/code-server/bin/code-server --version 2>/dev/null | head -n 1 | awk '{print $1}' || true)
  if [ "$cur" = "$lat_n" ]; then echo "[OK] code_server already $cur"; return 0; fi
  echo "[upd] Updating code-server $cur -> $lat_n..."
  rm -rf /tmp/cs.tgz /tmp/cs.new && mkdir -p /tmp/cs.new
  curl -fL -o /tmp/cs.tgz "https://github.com/coder/code-server/releases/download/v${lat_n}/code-server-${lat_n}-linux-${NODE_ARCH}.tar.gz"
  tar -xzf /tmp/cs.tgz -C /tmp/cs.new --strip-components=1
  rm -rf /opt/code-server /tmp/cs.tgz && mv /tmp/cs.new /opt/code-server
  echo "[OK] code_server updated to $lat_n"
}

upd_pi() {
  echo "[upd] Updating Pi-Agent (@earendil-works/pi-coding-agent)..."
  npm install -g --ignore-scripts @earendil-works/pi-coding-agent@latest
  echo "[OK] pi updated ($(pi --version 2>/dev/null | head -n 1))"
}

upd_bansos() {
  echo "[upd] Updating pi-bansos..."
  HOME=/root pi install npm:pi-bansos || true
  echo "[OK] bansos updated"
}

upd_sdk() {
  if [ "$ARCH" = "x86_64" ] || [ "$ARCH" = "amd64" ]; then
    echo "[upd] Updating Android SDK via sdkmanager..."
    yes | sdkmanager --sdk_root="${ANDROID_HOME:-/opt/android-sdk}" --licenses >/dev/null 2>&1 || true
    sdkmanager --sdk_root="${ANDROID_HOME:-/opt/android-sdk}" --update
  else
    echo "[OK] ARM64 uses zhuwanhong/android-sdk-linux-arm64; update via OpenManager plugin reinstall if a new release ships."
  fi
}

upd_rust() {
  [ -x /root/.cargo/bin/rustup ] || { echo "[--] rust not installed"; return 0; }
  echo "[upd] Updating Rust toolchain..."
  /root/.cargo/bin/rustup update
  /root/.cargo/bin/rustup component add rustfmt clippy || true
  echo "[OK] rust updated ($(/root/.cargo/bin/rustc --version 2>/dev/null))"
}

upd_go() {
  [ -x /opt/go/bin/go ] || { echo "[--] go not installed"; return 0; }
  lat=$(latest_go)
  [ -n "$lat" ] || { echo "[!] Could not detect latest Go"; return 1; }
  inst_go "$lat"
}

upd_web_rn() {
  command -v pnpm >/dev/null 2>&1 || { echo "[--] web_rn not installed"; return 0; }
  echo "[upd] Updating Web/Expo npm stack..."
  npm install -g pnpm@latest yarn@latest typescript@latest tsx@latest vite@latest @expo/cli@latest eas-cli@latest
  echo "[OK] web_rn updated"
}

upd_python() {
  [ -x /root/.local/bin/uv ] || { echo "[--] python not installed"; return 0; }
  echo "[upd] Updating uv + Python CLI tools..."
  /root/.local/bin/uv self update || curl -fsSL https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
  /root/.local/bin/uv tool upgrade --all || true
  echo "[OK] python updated ($(/root/.local/bin/uv --version 2>/dev/null))"
}

upd_server() {
  [ -x /usr/local/bin/caddy ] || [ -x /usr/local/bin/cloudflared ] || { echo "[--] server not installed"; return 0; }
  cv=$(gh_latest_tag caddyserver/caddy); cfv=$(gh_latest_tag cloudflare/cloudflared)
  inst_server "${cv:-$CADDY_VER}" "${cfv:-$CF_VER}"
}

upd_reverse() {
  [ -x /opt/jadx/bin/jadx ] || [ -x /usr/local/bin/apktool ] || { echo "[--] reverse not installed"; return 0; }
  jv=$(gh_latest_tag skylot/jadx); av=$(gh_latest_tag iBotPeaches/Apktool)
  inst_reverse "${jv:-$JADX_VER}" "${av:-$APKTOOL_VER}"
}

upd_blood() {
  [ -x /root/.blood/bin/blood ] || { echo "[--] blood not installed"; return 0; }
  echo "[upd] Updating Blood compiler..."
  /root/.blood/bin/blood update || curl -fsSL https://blood-lang.org/install.sh | sh
  write_profile
  echo "[OK] blood updated ($(/root/.blood/bin/blood --version 2>/dev/null || echo installed))"
}

update_target() {
  write_profile
  t="${1:-all}"
  case "$t" in
    scripts)     upd_scripts ;;
    apt)         upd_apt ;;
    node)        upd_node ;;
    kotlin)      upd_kotlin ;;
    gradle)      upd_gradle ;;
    code_server) upd_code_server ;;
    pi)          upd_pi ;;
    bansos)      upd_bansos ;;
    sdk)         upd_sdk ;;
    rust)        upd_rust ;;
    go)          upd_go ;;
    web_rn)      upd_web_rn ;;
    python)      upd_python ;;
    server)      upd_server ;;
    reverse)     upd_reverse ;;
    blood)       upd_blood ;;
    all)
      for step in apt node kotlin gradle code_server pi bansos sdk rust go web_rn python server reverse blood scripts; do
        update_target "$step" || echo "[!] $step update failed"
      done
      apt-get clean >/dev/null 2>&1 || true
      npm cache clean --force >/dev/null 2>&1 || true
      echo "[OK] All installed tools checked/updated."
      ;;
    *)
      echo "Unknown target: $t (all|scripts|apt|node|kotlin|gradle|code_server|pi|bansos|sdk|rust|go|web_rn|python|server|reverse|blood)"
      return 1
      ;;
  esac
}

apply_settings() {
  write_profile
  [ "${SETTING_MOD_RUST:-false}" = "true" ]    && { inst_rust    || echo "[!] rust failed"; }
  [ "${SETTING_MOD_GO:-false}" = "true" ]      && { inst_go      || echo "[!] go failed"; }
  [ "${SETTING_MOD_WEB_RN:-false}" = "true" ]  && { inst_web_rn  || echo "[!] web_rn failed"; }
  [ "${SETTING_MOD_PYTHON:-false}" = "true" ]  && { inst_python  || echo "[!] python failed"; }
  [ "${SETTING_MOD_SERVER:-false}" = "true" ]  && { inst_server  || echo "[!] server failed"; }
  [ "${SETTING_MOD_REVERSE:-false}" = "true" ] && { inst_reverse || echo "[!] reverse failed"; }
  [ "${SETTING_MOD_BLOOD:-false}" = "true" ]   && { inst_blood   || echo "[!] blood failed"; }
  apt-get clean >/dev/null 2>&1 || true
  npm cache clean --force >/dev/null 2>&1 || true
}

DEFAULT_ADB_TARGET="${ANDROID_ADB_TARGET:-127.0.0.1:5555}"

adb_has_device() {
  command -v adb >/dev/null 2>&1 || return 1
  adb devices 2>/dev/null | awk 'NR>1 && $2=="device" {found=1} END {exit !found}'
}

adb_port_open() {
  target="${1:-$DEFAULT_ADB_TARGET}"
  host="${target%:*}"
  port="${target##*:}"
  case "$port" in ''|*[!0-9]*) return 1 ;; esac
  python3 -c 'import socket,sys
s=socket.socket();s.settimeout(0.6)
try: s.connect((sys.argv[1],int(sys.argv[2]))); sys.exit(0)
except Exception: sys.exit(1)
finally: s.close()' "$host" "$port" 2>/dev/null
}

storage_status() {
  echo "--- Storage Access (OpenManager R/W) ---"
  own="/storage/emulated/0/OM2/android-ide"
  if [ -d /storage/emulated/0/Android ] || [ -d /storage/emulated/0/Download ] || [ -d /sdcard/Download ]; then
    rw="read-only"
    test_f="/storage/emulated/0/.om_rw_probe_$$"
    if ( : > "$test_f" ) 2>/dev/null; then
      rm -f "$test_f" 2>/dev/null || true
      rw="read-write"
    fi
    echo "[OK] storage: FULL ($rw) — /storage & /sdcard mounted"
  elif [ -d "$own" ]; then
    rw="read-only"
    test_f="$own/.om_rw_probe_$$"
    if ( : > "$test_f" ) 2>/dev/null; then
      rm -f "$test_f" 2>/dev/null || true
      rw="read-write"
    fi
    echo "[--] storage: FOLDER ONLY ($rw) — $own"
    echo "     Enable 'Use all my storage' (all_storage) in OpenManager plugin settings for full /storage & /sdcard R/W."
  else
    echo "[--] storage: not mounted (/storage & /sdcard unavailable)"
  fi
}

adb_ensure_conn() {
  target="${1:-$DEFAULT_ADB_TARGET}"
  command -v adb >/dev/null 2>&1 || { echo "[!] adb not found"; return 1; }
  if adb_has_device; then
    return 0
  fi
  if adb_port_open "$target"; then
    adb connect "$target" >/dev/null 2>&1 || true
    sleep 1
  fi
  adb_has_device
}

adb_status() {
  target="${1:-$DEFAULT_ADB_TARGET}"
  echo "--- ADB & Real Android Root ---"
  echo "[i]  proot uid=0 is FAKE root (Ubuntu only, not Android su)."
  echo "[i]  proot shares the phone network: 127.0.0.1 IS the phone itself."
  if ! command -v adb >/dev/null 2>&1; then
    echo "[--] adb binary missing"
    return 1
  fi
  devs=$(adb devices 2>/dev/null | awk 'NR>1 && NF>=2 {print $1 " (" $2 ")"}')
  if [ -n "$devs" ]; then
    echo "[OK] adb devices:"
    printf '%s\n' "$devs" | sed 's/^/     /'
  else
    echo "[--] adb devices: none connected"
  fi
  if adb_port_open "$target"; then
    echo "[OK] adb tcp $target: listening"
  else
    echo "[--] adb tcp $target: closed"
  fi
  if adb_has_device; then
    sh_id=$(adb shell id 2>/dev/null | tr -d '\r' | head -n 1 || true)
    echo "[OK] adb shell: ${sh_id:-connected}"
    su_id=$(adb shell "su -c id" 2>/dev/null | tr -d '\r' | head -n 1 || true)
    case "$su_id" in
      *uid=0*) echo "[OK] android root (via adb su): $su_id" ;;
      *) echo "[--] android root (via adb su): not granted to shell (grant 'Shell' / UID 2000 in Magisk/KernelSU/APatch if rooted)" ;;
    esac
  else
    echo "     Rooted phone (Android IDE Root Helper or OpenManager Root Terminal):"
    echo "       settings put global adb_enabled 1; setprop service.adb.tcp.port 5555; stop adbd; sleep 1; start adbd"
    echo "     Non-root (Android 11+ Wireless Debugging):"
    echo "       android-env android-modules adb-pair 127.0.0.1:<pair_port> <code>"
    echo "       android-env android-modules adb-connect 127.0.0.1:<port>"
  fi
}

adb_connect_cmd() {
  target="${1:-$DEFAULT_ADB_TARGET}"
  command -v adb >/dev/null 2>&1 || { echo "[!] adb not found"; return 1; }
  echo "[adb] Connecting to $target..."
  adb connect "$target" || true
  adb_status "$target"
}

adb_pair_cmd() {
  addr="$1"; code="$2"
  [ -n "$addr" ] && [ -n "$code" ] || { echo "Usage: android-modules adb-pair <ip:port> <code>"; return 1; }
  command -v adb >/dev/null 2>&1 || { echo "[!] adb not found"; return 1; }
  adb pair "$addr" "$code"
}

adb_install_cmd() {
  apk="$1"; target="${2:-$DEFAULT_ADB_TARGET}"
  [ -f "$apk" ] || { echo "Usage: android-modules adb-install <file.apk> [ip:port]"; return 1; }
  if ! adb_ensure_conn "$target"; then
    adb_status "$target"
    return 1
  fi
  echo "[adb] Installing $apk..."
  adb install -r "$apk"
}

adb_logcat_cmd() {
  lines="${1:-200}"; target="${2:-$DEFAULT_ADB_TARGET}"
  if ! adb_ensure_conn "$target"; then
    adb_status "$target"
    return 1
  fi
  case "$lines" in
    --all|all) adb logcat -d -t 300 ;;
    ''|*[!0-9]*) adb logcat -d -t 200 '*:E' AndroidRuntime:E ;;
    *) adb logcat -d -t "$lines" '*:E' AndroidRuntime:E ;;
  esac
}

adb_root_cmd() {
  target="${1:-$DEFAULT_ADB_TARGET}"
  shift 2>/dev/null || true
  [ $# -gt 0 ] || { echo "Usage: android-modules adb-root <ip:port> <cmd...>"; return 1; }
  if ! adb_ensure_conn "$target"; then
    adb_status "$target"
    return 1
  fi
  adb shell su -c "$*"
}

case "${1:-status}" in
  status)              show_status ;;
  live)                show_live ;;
  apply)               apply_settings ;;
  install)             install_mod "$2" ;;
  remove)              remove_mod "$2" ;;
  check|check-updates) check_updates ;;
  update)              update_target "${2:-all}" ;;
  storage-status)      storage_status ;;
  adb-status)          adb_status "$2" ;;
  adb-connect)         adb_connect_cmd "$2" ;;
  adb-pair)            adb_pair_cmd "$2" "$3" ;;
  adb-install)         adb_install_cmd "$2" "$3" ;;
  adb-logcat)          adb_logcat_cmd "$2" "$3" ;;
  adb-root)            shift; adb_root_cmd "$@" ;;
  *) echo "Usage: android-modules [status|live|apply|install <mod>|remove <mod>|check-updates|update [target|all]|storage-status|adb-status [addr]|adb-connect [addr]|adb-pair <addr> <code>|adb-install <apk> [addr]|adb-logcat [lines|all] [addr]|adb-root <addr> <cmd>]"; exit 1 ;;
esac
