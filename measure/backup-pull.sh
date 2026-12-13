#!/usr/bin/env bash
# 3-2-1 의 '1' (오프사이트 사본): mon 의 최신 백업을 PC 로 가져오고 체크섬을 검증한다.
set -Eeuo pipefail
. "$(dirname "$0")/../scenarios/lib/common.sh"
DEST="$REPO/ops/offsite-backups"; mkdir -p "$DEST"
LATEST=$(rsh mon "sudo ls -1t /srv/backups/ | grep -E '\\.dump(\\.enc)?$' | head -n1")
LATEST="/srv/backups/$LATEST"
for ext in "" .sha256 .meta; do fetch_root_file mon "$LATEST$ext" "$DEST/$(basename "$LATEST")$ext"; done
(cd "$DEST" && sha256sum -c "$(basename "$LATEST").sha256")
cat "$DEST/$(basename "$LATEST").meta"
