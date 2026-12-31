#!/bin/bash
set -euo pipefail

case "${1:-}" in
  --keys)
    source_dir="$(cd "$(dirname "$0")" && pwd)"
    target="$HOME/.config/karabiner/karabiner.json"
    if [[ -e "$target" || -L "$target" ]]; then
      echo "已有配置，请先备份并手动合并。Existing profile. Back up and merge manually." >&2
      exit 1
    fi
    mkdir -p "$(dirname "$target")"
    set -C
    cat "$source_dir/karabiner.json" > "$target"
    ;;
  --s3)
    pmset -g custom
    sudo pmset -a hibernatemode 0 standby 0 autopoweroff 0 powernap 0 \
      ttyskeepawake 0 proximitywake 0 tcpkeepalive 0 lidwake 1
    ;;
  *)
    echo "Usage: bash extras/post-install.sh --keys | --s3" >&2
    exit 2
    ;;
esac
