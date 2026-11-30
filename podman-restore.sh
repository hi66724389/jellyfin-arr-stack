#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Jellyfin + *Arr Podman 原生還原指令稿 (支援 Rootless 與 Rootful)
# ==============================================================================
# 用法：
#   ./podman-restore.sh                        # 自動抓取 SMB 上最新的一份備份
#   ./podman-restore.sh jellyfin-arr-configs-2026-11-13T08-22-41.tar.gz
#   ./podman-restore.sh /path/to/local-archive.tar.gz
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [[ -f .env ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*# ]] || [[ -z "${line// }" ]]; then
      continue
    fi
    if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      val="${BASH_REMATCH[2]}"
      val="${val#\"}"
      val="${val%\"}"
      val="${val#\'}"
      val="${val%\'}"
      export "$key=$val"
    fi
  done < .env
fi

SMB_USER="${SMB_USER:-docker}"
SMB_PASS="${SMB_PASS:-Aa101057}"
SMB_BACKUP_PATH="${SMB_BACKUP_PATH:-//192.168.0.21/docker/jellyfin-arr-stack-backups}"

PODMAN="podman"
if [[ $EUID -eq 0 ]]; then
  PODMAN="podman"
fi

TMP_DIR=$(mktemp -d /tmp/podman-restore-XXXXXX)
trap 'rm -rf "$TMP_DIR"' EXIT

SMB_HOST=$(echo "$SMB_BACKUP_PATH" | sed -E 's|^//([^/]+)/.*|\1|')
SMB_SHARE=$(echo "$SMB_BACKUP_PATH" | sed -E 's|^//[^/]+/([^/]+).*|\1|')
SMB_SUBDIR=$(echo "$SMB_BACKUP_PATH" | sed -E 's|^//[^/]+/[^/]+/(.*)|\1|' | sed 's|/*$||')

TARGET_FILE="${1:-}"

if [[ -z "$TARGET_FILE" ]]; then
  echo "正在從 SMB (//$SMB_HOST/$SMB_SHARE/$SMB_SUBDIR) 搜尋最新備份檔..."
  if [[ -d "/mnt/smb/backups" ]]; then
    LATEST=$(ls -1t /mnt/smb/backups/jellyfin-arr-configs-*.tar.gz 2>/dev/null | head -n 1 || true)
    if [[ -n "$LATEST" ]]; then
      TARGET_FILE="$LATEST"
    fi
  fi

  if [[ -z "$TARGET_FILE" ]]; then
    if ! command -v smbclient >/dev/null 2>&1; then
      echo "錯誤：找不到 smbclient，請先安裝：sudo apt install smbclient"
      exit 1
    fi
    REMOTE_LIST=$(smbclient "//$SMB_HOST/$SMB_SHARE" -U "$SMB_USER%$SMB_PASS" -c "cd \"$SMB_SUBDIR\"; ls jellyfin-arr-configs-*.tar.gz" 2>/dev/null || true)
    LATEST_NAME=$(echo "$REMOTE_LIST" | grep -o 'jellyfin-arr-configs-[^ ]*\.tar\.gz' | sort -V | tail -n 1 || true)
    if [[ -z "$LATEST_NAME" ]]; then
      echo "錯誤：在 SMB 上找不到任何備份檔。"
      exit 1
    fi
    TARGET_FILE="$LATEST_NAME"
  fi
fi

# 取得本地實體 tar.gz 檔案
ARCHIVE_PATH=""
if [[ -f "$TARGET_FILE" ]]; then
  ARCHIVE_PATH="$TARGET_FILE"
elif [[ -f "/mnt/smb/backups/$TARGET_FILE" ]]; then
  ARCHIVE_PATH="/mnt/smb/backups/$TARGET_FILE"
else
  # 從 SMB 下載至暫存目錄
  echo "正在從 SMB 下載備份檔：$TARGET_FILE ..."
  smbclient "//$SMB_HOST/$SMB_SHARE" -U "$SMB_USER%$SMB_PASS" -c "cd \"$SMB_SUBDIR\"; get \"$TARGET_FILE\" \"$TMP_DIR/restore.tar.gz\"" >/dev/null
  ARCHIVE_PATH="$TMP_DIR/restore.tar.gz"
fi

echo "準備從備份檔進行還原：$TARGET_FILE"
read -r -p "⚠️ 這將會清空並覆寫現有的 6 個 Config Volumes，確定要繼續嗎？(y/N) " ans
if [[ ! "$ans" =~ ^[Yy]$ ]]; then
  echo "已取消還原。"
  exit 0
fi

echo "=== [1/4] 停止運作中的 Podman 容器 ==="
SERVICES=("jellyfin" "qbittorrent" "prowlarr" "sonarr" "radarr" "seerr")
for svc in "${SERVICES[@]}"; do
  if $PODMAN ps -q --filter "name=^${svc}$" | grep -q .; then
    $PODMAN stop "$svc" >/dev/null || true
  fi
done

echo "=== [2/4] 解壓備份檔案 ==="
tar -xzf "$ARCHIVE_PATH" -C "$TMP_DIR"

if [[ ! -d "$TMP_DIR/backup" ]]; then
  echo "錯誤：備份檔案結構不正確 (缺少 backup 目錄)。"
  exit 1
fi

echo "=== [3/4] 依序還原 6 個具名 Volume ==="
VOLUMES=(
  "jellyfin_config"
  "qbittorrent_config"
  "prowlarr_config"
  "sonarr_config"
  "radarr_config"
  "seerr_config"
)

for vol in "${VOLUMES[@]}"; do
  if [[ -d "$TMP_DIR/backup/$vol" ]]; then
    echo "  -> 正在還原 $vol ..."
    if ! $PODMAN volume exists "$vol"; then
      $PODMAN volume create "$vol" >/dev/null
    fi
    $PODMAN run --rm --userns=keep-id -v "$vol":/restore -v "$TMP_DIR/backup/$vol":/src:ro alpine sh -c "
      find /restore -mindepth 1 -maxdepth 1 -exec rm -rf {} +
      cp -a /src/. /restore/
    "
  fi
done

echo "=== [4/4] 重新啟動 Podman 服務 ==="
if [[ "${NO_START:-0}" == "1" ]]; then
  echo "已指定 NO_START=1，略過自動啟動容器。"
elif command -v podman-compose >/dev/null 2>&1; then
  echo "正在啟動 Podman Compose 服務..."
  podman-compose up -d || echo "⚠️ 提示：若 Port 衝突 (例如現有 Docker 正在運行)，請先停止 Docker (docker compose down) 後再執行 podman-compose up -d"
else
  echo "請手動執行你的啟動指令 (例如 podman-compose up -d 或 sudo podman compose up -d)"
fi

echo "Podman Config Volumes 還原完成！"
