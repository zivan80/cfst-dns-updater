#!/usr/bin/env bash
# Install cfst-dns-updater into ~/cfst-dns-updater (user space, no sudo).
# Downloads CloudflareSpeedTest for this machine's architecture, writes config
# template if absent, and installs crontab entries (04:00 update, 08:00 push).
set -euo pipefail
CFST_VERSION="v2.3.5"
DIR="$HOME/cfst-dns-updater"
SRC="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$DIR"
cp "$SRC/update.sh" "$SRC/bark-send.sh" "$DIR/"
chmod +x "$DIR/update.sh" "$DIR/bark-send.sh"

case "$(uname -m)" in
  aarch64|arm64) ARCH=arm64 ;;
  x86_64)        ARCH=amd64 ;;
  armv7l)        ARCH=armv7 ;;
  armv6l)        ARCH=armv6 ;;
  *) echo "unsupported arch: $(uname -m)"; exit 1 ;;
esac
if [ ! -x "$DIR/cfst" ]; then
  echo "downloading CloudflareSpeedTest $CFST_VERSION ($ARCH)..."
  TMP="$(mktemp -d)"
  curl -fsSL -o "$TMP/cfst.tar.gz" \
    "https://github.com/XIU2/CloudflareSpeedTest/releases/download/${CFST_VERSION}/cfst_linux_${ARCH}.tar.gz"
  tar -xzf "$TMP/cfst.tar.gz" -C "$TMP"
  find "$TMP" -name cfst -type f -exec cp {} "$DIR/cfst" \;
  find "$TMP" -name 'ip.txt' -exec cp {} "$DIR/" \; 2>/dev/null || true
  find "$TMP" -name 'ipv6.txt' -exec cp {} "$DIR/" \; 2>/dev/null || true
  chmod +x "$DIR/cfst"
  rm -rf "$TMP"
fi

if [ ! -f "$DIR/config.env" ]; then
  cp "$SRC/config.example.env" "$DIR/config.env"
  chmod 600 "$DIR/config.env"
  echo "created $DIR/config.env - edit it before first run"
fi

# crontab: replace our lines, keep everything else
( crontab -l 2>/dev/null | grep -v 'cfst-dns-updater' || true
  echo "0 4 * * * TZ=Asia/Shanghai /bin/bash $DIR/update.sh >>$DIR/cfst.log 2>&1"
  echo "0 8 * * * TZ=Asia/Shanghai /bin/bash $DIR/bark-send.sh >>/tmp/cfst-bark-send.log 2>&1"
) | crontab -
echo "installed to $DIR"
echo "next: edit $DIR/config.env, then test once: $DIR/update.sh"
