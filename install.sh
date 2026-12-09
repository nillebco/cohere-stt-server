#!/bin/sh
# Install a local OpenAI-compatible speech-to-text server (Cohere Transcribe 2
# via CrispASR) on macOS or Linux, started at login on 127.0.0.1:8179.
#
#   sh install.sh                 # 2B model (best accuracy, ~2.3 GB)
#   sh install.sh --model nano    # 450M model (~0.5 GB, faster, weaker on mixed languages)
#   sh install.sh --cpu           # never use the GPU
#   sh install.sh --uninstall
set -eu

CRISPASR_VERSION=v0.8.57
PORT=8179
THREADS=4
MODEL=2b
GPU=1
LABEL=co.nillebco.cohere-stt

while [ $# -gt 0 ]; do
  case $1 in
    --model) MODEL=$2; shift 2 ;;
    --port) PORT=$2; shift 2 ;;
    --cpu) GPU=0; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

OS=$(uname -s)
ARCH=$(uname -m)
case $OS in
  Darwin) HOME_DIR="$HOME/Library/Application Support/cohere-stt" ;;
  Linux) HOME_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/cohere-stt" ;;
  *) echo "unsupported OS: $OS (use install.ps1 on Windows)" >&2; exit 1 ;;
esac
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UNIT="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/cohere-stt.service"

if [ "${UNINSTALL:-0}" = 1 ]; then
  if [ "$OS" = Darwin ]; then
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
  else
    systemctl --user disable --now cohere-stt 2>/dev/null || true
    rm -f "$UNIT"
  fi
  rm -rf "$HOME_DIR"
  echo "uninstalled"
  exit 0
fi

# Release asset + sha256 (from the GitHub release's asset digests).
case "$OS/$ARCH" in
  Darwin/arm64) ASSET=crispasr-macos-arm64; SHA=b66466005a270ed7b1a2cb43c98e8815d6de74fbe0e9f4b735dc7a102494e02a ;;
  Darwin/x86_64) ASSET=crispasr-macos-x86_64; SHA=28702f6b1f13306506a534049d7ee792fabd0ee6bef3f0e90860af4d9dd28759 ;;
  Linux/x86_64) ASSET=crispasr-linux-x86_64; SHA=fbe7f34ce647eb0c76e020bc2295c37d17ae8f166a3a9f009c16877aaec838d4 ;;
  Linux/aarch64 | Linux/arm64) ASSET=crispasr-linux-arm64; SHA=d4fd9a8e3dc8e3e7901ae8c456fe04681b4c2185f70285692902b7e22c31cb22 ;;
  *) echo "unsupported platform: $OS/$ARCH" >&2; exit 1 ;;
esac
if [ "$OS/$ARCH" = Darwin/x86_64 ]; then
  echo "note: Intel Mac — runs on CPU; consider --model nano if dictation feels slow" >&2
fi

case $MODEL in
  2b) GGUF_REPO=cstr/cohere-transcribe-2.0-GGUF; GGUF=cohere-transcribe-2-q8_0.gguf
      GGUF_SHA=4f9e7fa9b5af1f4f993d6984f2218ffa38502a8578dc821f99aecefbea561820 ;;
  nano) GGUF_REPO=cstr/cohere-transcribe-2.0-nano-GGUF; GGUF=cohere-transcribe-2-nano-q8_0.gguf
      GGUF_SHA=190d17c4cc5eb57cea55d4b8dae41ec1c033c6f7e8a7bd1efcd526d0cc4e9037 ;;
  *) echo "--model must be 2b or nano" >&2; exit 2 ;;
esac

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# fetch <url> <dest> <sha256>: download unless dest already matches.
fetch() {
  if [ -f "$2" ] && [ "$(sha256 "$2")" = "$3" ]; then return; fi
  echo "downloading $(basename "$2")…"
  curl -fL --progress-bar -o "$2.part" "$1"
  if [ "$(sha256 "$2.part")" != "$3" ]; then
    rm -f "$2.part"; echo "checksum mismatch for $(basename "$2")" >&2; exit 1
  fi
  mv "$2.part" "$2"
}

mkdir -p "$HOME_DIR/bin" "$HOME_DIR/models" "$HOME_DIR/logs" "$HOME_DIR/downloads"
fetch "https://github.com/CrispStrobe/CrispASR/releases/download/$CRISPASR_VERSION/$ASSET.tar.gz" \
  "$HOME_DIR/downloads/$ASSET-$CRISPASR_VERSION.tar.gz" "$SHA"
rm -rf "$HOME_DIR/bin/$ASSET"
tar xzf "$HOME_DIR/downloads/$ASSET-$CRISPASR_VERSION.tar.gz" -C "$HOME_DIR/bin"
BIN="$HOME_DIR/bin/$ASSET/crispasr"
fetch "https://huggingface.co/$GGUF_REPO/resolve/main/$GGUF" "$HOME_DIR/models/$GGUF" "$GGUF_SHA"

# Clean mode drops fillers (uh/um) — what a dictation client wants.
set -- "$BIN" --server --host 127.0.0.1 --port "$PORT" --backend cohere_v2 \
  -m "$HOME_DIR/models/$GGUF" --transcript-mode clean -t "$THREADS"
[ "$GPU" = 0 ] && set -- "$@" -ng

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

if [ "$OS" = Darwin ]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  # bootout returns before the old job is gone; bootstrapping too early fails with error 5.
  while launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; do sleep 1; done
  mkdir -p "$(dirname "$PLIST")"
  {
    printf '<?xml version="1.0" encoding="UTF-8"?>\n'
    printf '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    printf '<plist version="1.0">\n<dict>\n'
    printf '\t<key>Label</key>\n\t<string>%s</string>\n' "$LABEL"
    printf '\t<key>ProgramArguments</key>\n\t<array>\n'
    for arg in "$@"; do printf '\t\t<string>%s</string>\n' "$(xml "$arg")"; done
    printf '\t</array>\n'
    printf '\t<key>RunAtLoad</key>\n\t<true/>\n\t<key>KeepAlive</key>\n\t<true/>\n'
    printf '\t<key>StandardOutPath</key>\n\t<string>%s</string>\n' "$(xml "$HOME_DIR/logs/server.out.log")"
    printf '\t<key>StandardErrorPath</key>\n\t<string>%s</string>\n' "$(xml "$HOME_DIR/logs/server.err.log")"
    printf '</dict>\n</plist>\n'
  } > "$PLIST"
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
else
  mkdir -p "$(dirname "$UNIT")"
  exec_start=""
  for arg in "$@"; do exec_start="$exec_start \"$arg\""; done
  cat > "$UNIT" <<EOF
[Unit]
Description=Local speech-to-text server (Cohere Transcribe 2 via CrispASR)

[Service]
ExecStart=$exec_start
Restart=always
StandardOutput=append:$HOME_DIR/logs/server.out.log
StandardError=append:$HOME_DIR/logs/server.err.log

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable --now cohere-stt
fi

printf 'waiting for the server'
i=0
until curl -sf "http://127.0.0.1:$PORT/health" >/dev/null; do
  i=$((i + 1))
  if [ $i -gt 120 ]; then
    echo; echo "server did not come up; see $HOME_DIR/logs/server.err.log" >&2; exit 1
  fi
  printf '.'; sleep 1
done
echo
echo "ready: http://127.0.0.1:$PORT/v1  (any API key, model name is ignored)"
