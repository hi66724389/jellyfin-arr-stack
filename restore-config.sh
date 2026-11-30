#!/usr/bin/env bash
set -euo pipefail

# 從 SMB 備份檔還原 6 個服務的具名 Config Volumes
# 用法：
#   ./restore-config.sh                        # 自動選取 SMB 上最新的一份備份
#   ./restore-config.sh jellyfin-arr-configs-2026-11-10T04-00-00.tar.gz

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [[ ! -f .env ]]; then
  echo "找不到 .env，請先設定好 .env 內的 SMB 連線資訊。"
  exit 1
fi

TARGET_FILE="${1:-}"

echo "1. 確保 smb_config_backup Volume 已建立..."
docker compose up --no-start backup >/dev/null 2>&1 || true

if [[ -z "$TARGET_FILE" ]]; then
  echo "2. 正在搜尋 SMB 上最新的備份檔..."
  TARGET_FILE=$(docker run --rm -v smb_config_backup:/archive:ro alpine sh -c 'ls -1t /archive/jellyfin-arr-configs-*.tar.gz 2>/dev/null | head -n 1' | xargs -r basename)
  if [[ -z "$TARGET_FILE" ]]; then
    echo "錯誤：在 smb_config_backup (/archive) 找不到任何 jellyfin-arr-configs-*.tar.gz 備份檔。"
    exit 1
  fi
fi

echo "準備從備份檔還原：${TARGET_FILE}"
read -r -p "這將會覆寫本機現有的 6 個 Config Volumes，確定要繼續嗎？(y/N) " ans
if [[ ! "$ans" =~ ^[Yy]$ ]]; then
  echo "已取消還原。"
  exit 0
fi

echo "3. 停止服務容器以確保資料庫還原安全..."
docker compose down

echo "4. 正在從 /archive/${TARGET_FILE} 解壓還原 6 個 Config Volumes..."
docker run --rm \
  -v smb_config_backup:/archive:ro \
  -v jellyfin_config:/restore/jellyfin_config \
  -v qbittorrent_config:/restore/qbittorrent_config \
  -v prowlarr_config:/restore/prowlarr_config \
  -v sonarr_config:/restore/sonarr_config \
  -v radarr_config:/restore/radarr_config \
  -v seerr_config:/restore/seerr_config \
  alpine sh -c "
    set -e
    TMP=\$(mktemp -d)
    tar -xzf \"/archive/${TARGET_FILE}\" -C \"\$TMP\"
    for v in jellyfin_config qbittorrent_config prowlarr_config sonarr_config radarr_config seerr_config; do
      if [ -d \"\$TMP/backup/\$v\" ]; then
        echo \"Restoring \$v...\"
        find \"/restore/\$v\" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
        cp -a \"\$TMP/backup/\$v/.\" \"/restore/\$v/\"
      fi
    done
    rm -rf \"\$TMP\"
  "

echo "5. 重新啟動全部服務..."
docker compose up -d
echo "還原完成！請執行 docker compose ps 確認服務狀態。"
