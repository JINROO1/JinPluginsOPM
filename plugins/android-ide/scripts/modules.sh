#!/bin/sh
# Optional modular toolchains for Android IDE + Pi-Agent (Ubuntu 26.04, ARM64/x86_64).
# Reuses the single Ubuntu rootfs, OpenJDK, Node.js 22, Python 3, code-server & pi-bansos.
set -e

export DEBIAN_FRONTEND=noninteractive
export HOME=/root
if [ -f /etc/profile.d/android-ide.sh ]; then . /etc/profile.d/android-ide.sh || true; fi

MOD_PROFILE=/etc/profile.d/android-ide-modules.sh
ARCH=$(uname -m)
case "$ARCH" in
  aarch64|arm64) GO_ARCH=arm64; BIN_ARCH=arm64 ;;
  x86_64|amd64)  GO_ARCH=amd64; BIN_ARCH=amd64 ;;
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
if [ -d /root/.cargo/bin ]; then PATH="/root/.cargo/bin:$PATH"; fi
if [ -d /opt/go/bin ]; then PATH="/opt/go/bin:$PATH"; fi
if [ -d /root/go/bin ]; then PATH="/root/go/bin:$PATH"; fi
if [ -d /root/.local/bin ]; then PATH="/root/.local/bin:$PATH"; fi
if [ -d /opt/jadx/bin ]; then PATH="/opt/jadx/bin:$PATH"; fi
export PATH
EOF
  . "$MOD_PROFILE" || true
}

cs_ext() {
  if [ -x /opt/code-server/bin/code-server ]; then
    /opt/code-server/bin/code-server --install-extension "$1" >/dev/null 2>&1 || true
  fi
}

inst_rust() {
  if [ -x /root/.cargo/bin/rustc ]; then
    echo "[OK] rust already installed ($(/root/.cargo/bin/rustc --version))"
    return 0
  fi
  echo "[mod] Installing Rust toolchain (rustup + cargo + rustfmt + clippy)..."
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal
  . "$MOD_PROFILE" 2>/dev/null || true
  export PATH="/root/.cargo/bin:$PATH"
  rustup component add rustfmt clippy || true
  if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME" ]; then
    rustup target add aarch64-linux-android armv7-linux-androideabi || true
  fi
  cs_ext rust-lang.rust-analyzer
  write_profile
  echo "[OK] rust ready"
}

inst_go() {
  if [ -x /opt/go/bin/go ] && /opt/go/bin/go version 2>/dev/null | grep -q "$GO_VER"; then
    echo "[OK] go already installed ($(/opt/go/bin/go version))"
    return 0
  fi
  echo "[mod] Installing $GO_VER (linux-$GO_ARCH)..."
  rm -rf /opt/go /tmp/go.tgz
  curl -fL -o /tmp/go.tgz "https://go.dev/dl/${GO_VER}.linux-${GO_ARCH}.tar.gz"
  tar -C /opt -xzf /tmp/go.tgz
  rm -f /tmp/go.tgz
  mkdir -p /root/go/bin
  cs_ext golang.go
  write_profile
  echo "[OK] go ready"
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
  echo "[mod] Installing Self-Hosting & Tunnel stack (Caddy + cloudflared + sqlite3)..."
  apt-get update -qq && apt-get -y -qq install sqlite3 || true
  if [ ! -x /usr/local/bin/caddy ]; then
    rm -rf /tmp/caddy /tmp/caddy.tgz
    mkdir -p /tmp/caddy
    curl -fL -o /tmp/caddy.tgz "https://github.com/caddyserver/caddy/releases/download/v${CADDY_VER}/caddy_${CADDY_VER}_linux_${BIN_ARCH}.tar.gz"
    tar -xzf /tmp/caddy.tgz -C /tmp/caddy caddy
    mv /tmp/caddy/caddy /usr/local/bin/caddy
    chmod 755 /usr/local/bin/caddy
    rm -rf /tmp/caddy /tmp/caddy.tgz
  fi
  if [ ! -x /usr/local/bin/cloudflared ]; then
    curl -fL -o /usr/local/bin/cloudflared "https://github.com/cloudflare/cloudflared/releases/download/${CF_VER}/cloudflared-linux-${BIN_ARCH}"
    chmod 755 /usr/local/bin/cloudflared
  fi
  echo "[OK] server ready"
}

inst_reverse() {
  echo "[mod] Installing APK Reverse & Modding stack (jadx $JADX_VER + apktool $APKTOOL_VER)..."
  if [ ! -x /opt/jadx/bin/jadx ]; then
    rm -rf /opt/jadx /tmp/jadx.zip
    mkdir -p /opt/jadx
    curl -fL -o /tmp/jadx.zip "https://github.com/skylot/jadx/releases/download/v${JADX_VER}/jadx-${JADX_VER}.zip"
    unzip -q /tmp/jadx.zip -d /opt/jadx
    chmod 755 /opt/jadx/bin/jadx /opt/jadx/bin/jadx-gui 2>/dev/null || true
    ln -sf /opt/jadx/bin/jadx /usr/local/bin/jadx
    rm -f /tmp/jadx.zip
  fi
  if [ ! -f /opt/apktool/apktool.jar ]; then
    mkdir -p /opt/apktool
    curl -fL -o /opt/apktool/apktool.jar "https://github.com/iBotPeaches/Apktool/releases/download/v${APKTOOL_VER}/apktool_${APKTOOL_VER}.jar"
    printf '#!/bin/sh\nexec java -jar /opt/apktool/apktool.jar "$@"\n' > /usr/local/bin/apktool
    chmod 755 /usr/local/bin/apktool
  fi
  write_profile
  echo "[OK] reverse ready"
}

remove_mod() {
  case "$1" in
    rust)    rm -rf /root/.rustup /root/.cargo; echo "[OK] removed rust" ;;
    go)      rm -rf /opt/go; echo "[OK] removed go" ;;
    web_rn)  npm uninstall -g pnpm yarn typescript tsx vite @expo/cli eas-cli >/dev/null 2>&1 || true; echo "[OK] removed web_rn" ;;
    python)  rm -rf /root/.local/bin/uv /root/.local/bin/uvx /root/.local/bin/ruff /root/.local/bin/http /root/.local/share/uv; echo "[OK] removed python" ;;
    server)  rm -f /usr/local/bin/caddy /usr/local/bin/cloudflared; echo "[OK] removed server" ;;
    reverse) rm -rf /opt/jadx /opt/apktool /usr/local/bin/jadx /usr/local/bin/apktool; echo "[OK] removed reverse" ;;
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
    all)     for m in rust go web_rn python server reverse; do install_mod "$m" || echo "[!] $m failed"; done ;;
    *) echo "Unknown module: $1 (rust|go|web_rn|python|server|reverse|all)"; return 1 ;;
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
}

show_live() {
  [ -x /root/.cargo/bin/rustc ]   && echo "rust:ON"    || echo "rust:OFF"
  [ -x /opt/go/bin/go ]           && echo "go:ON"      || echo "go:OFF"
  command -v pnpm >/dev/null 2>&1 && echo "web_rn:ON"  || echo "web_rn:OFF"
  [ -x /root/.local/bin/uv ]      && echo "python:ON"  || echo "python:OFF"
  [ -x /usr/local/bin/caddy ]     && echo "server:ON"  || echo "server:OFF"
  [ -x /usr/local/bin/jadx ]      && echo "reverse:ON" || echo "reverse:OFF"
}

apply_settings() {
  write_profile
  [ "${SETTING_MOD_RUST:-false}" = "true" ]    && { inst_rust    || echo "[!] rust failed"; }
  [ "${SETTING_MOD_GO:-false}" = "true" ]      && { inst_go      || echo "[!] go failed"; }
  [ "${SETTING_MOD_WEB_RN:-false}" = "true" ]  && { inst_web_rn  || echo "[!] web_rn failed"; }
  [ "${SETTING_MOD_PYTHON:-false}" = "true" ]  && { inst_python  || echo "[!] python failed"; }
  [ "${SETTING_MOD_SERVER:-false}" = "true" ]  && { inst_server  || echo "[!] server failed"; }
  [ "${SETTING_MOD_REVERSE:-false}" = "true" ] && { inst_reverse || echo "[!] reverse failed"; }
  apt-get clean >/dev/null 2>&1 || true
  npm cache clean --force >/dev/null 2>&1 || true
}

case "${1:-status}" in
  status)  show_status ;;
  live)    show_live ;;
  apply)   apply_settings ;;
  install) install_mod "$2" ;;
  remove)  remove_mod "$2" ;;
  *) echo "Usage: android-modules [status|live|apply|install <mod>|remove <mod>]"; exit 1 ;;
esac
