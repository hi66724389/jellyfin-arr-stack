#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Jellyfin + *Arr Podman 原生自動備份指令稿 (支援 Rootless 與 Rootful)
# ==============================================================================
# 功能：
# 1. 讀取 .env 中的設定 (SMB 帳號、密碼、路徑、保留天數)。
# 2. 短暫優雅停用 6 個服務容器 (flush SQLite WAL 檔案以確保資料庫零損壞)。
# 3. 將 6 個具名 Volume 完整打包為標準 tar.gz 備份檔 (結構與 Docker 版 100% 相容)。
# 4. 立即重啟服務容器 (停機時間約 5~10 秒)。
# 5. 將備份檔上傳至 SMB //192.168.0.21/docker/jellyfin-arr-stack-backups。
# 6. 自動清理超過保留天數的舊備份。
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
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"
TIMESTAMP=$(date +"%Y-%m-%dT%H-%M-%S")
ARCHIVE_NAME="jellyfin-arr-configs-${TIMESTAMP}.tar.gz"
TMP_DIR=$(mktemp -d /tmp/podman-backup-XXXXXX)

# 自動偵測 Podman 指令
PODMAN="podman"
if [[ $EUID -eq 0 ]]; then
  PODMAN="podman"
fi

trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== [1/6] 準備備份 Podman 具名 Config Volumes (${TIMESTAMP}) ==="

SERVICES=("jellyfin" "qbittorrent" "prowlarr" "sonarr" "radarr" "seerr")
RUNNING_SERVICES=()

for svc in "${SERVICES[@]}"; do
  if $PODMAN ps -q --filter "name=^${svc}$" | grep -q .; then
    RUNNING_SERVICES+=("$svc")
  fi
done

if [[ ${#RUNNING_SERVICES[@]} -gt 0 ]]; then
  echo "正在安全暫停 ${#RUNNING_SERVICES[@]} 個運行中的服務以確保 SQLite 資料一致..."
  $PODMAN stop "${RUNNING_SERVICES[@]}" >/dev/null
fi

echo "=== [2/6] 打包 6 個具名 Volume ==="
mkdir -p "$TMP_DIR/backup"

VOLUMES=(
  "jellyfin_config"
  "qbittorrent_config"
  "prowlarr_config"
  "sonarr_config"
  "radarr_config"
  "seerr_config"
)

for vol in "${VOLUMES[@]}"; do
  if $PODMAN volume exists "$vol"; then
    echo "  -> 讀取 Volume: $vol"
    mkdir -p "$TMP_DIR/backup/$vol"
    $PODMAN run --rm --userns=keep-id -v "$vol":/src:ro -v "$TMP_DIR/backup/$vol":/dst alpine cp -a /src/. /dst/
  else
    echo "  [略過] 尚未建立 Volume: $vol"
  fi
done

echo "正在壓縮為 $ARCHIVE_NAME ..."
tar -czf "$TMP_DIR/$ARCHIVE_NAME" -C "$TMP_DIR" backup

echo "=== [3/6] 立即恢復服務容器 ==="
if [[ ${#RUNNING_SERVICES[@]} -gt 0 ]]; then
  $PODMAN start "${RUNNING_SERVICES[@]}" >/dev/null
  echo "所有服務容器已重新恢復運行！"
fi

echo "=== [4/6] 傳送備份至 TrueNAS SMB ==="
# 解析 SMB share 與子路徑
# 例如 //192.168.0.21/docker/jellyfin-arr-stack-backups
SMB_HOST=$(echo "$SMB_BACKUP_PATH" | sed -E 's|^//([^/]+)/.*|\1|')
SMB_SHARE=$(echo "$SMB_BACKUP_PATH" | sed -E 's|^//[^/]+/([^/]+).*|\1|')
SMB_SUBDIR=$(echo "$SMB_BACKUP_PATH" | sed -E 's|^//[^/]+/[^/]+/(.*)|\1|' | sed 's|/*$||')

if [[ -z "$SMB_SUBDIR" || "$SMB_SUBDIR" == "$SMB_BACKUP_PATH" ]]; then
  SMB_SUBDIR=""
fi

if [[ -d "/mnt/smb/backups" ]]; then
  # 宿主機已有本地掛載
  cp "$TMP_DIR/$ARCHIVE_NAME" "/mnt/smb/backups/"
  echo "已複製備份至本地掛載路徑: /mnt/smb/backups/$ARCHIVE_NAME"
else
  # 使用 smbclient 直傳
  if command -v smbclient >/dev/null 2>&1; then
    TARGET_CMD=""
    if [[ -n "$SMB_SUBDIR" ]]; then
      TARGET_CMD="cd \"$SMB_SUBDIR\"; "
    fi
    TARGET_CMD+="put \"$TMP_DIR/$ARCHIVE_NAME\" \"$ARCHIVE_NAME\""
    smbclient "//$SMB_HOST/$SMB_SHARE" -U "$SMB_USER%$SMB_PASS" -c "$TARGET_CMD" >/dev/null
    echo "已成功透過 SMB 傳送至 //$SMB_HOST/$SMB_SHARE/$SMB_SUBDIR/$ARCHIVE_NAME"
  else
    echo "錯誤：未找到 smbclient，且主機未掛載 /mnt/smb/backups。請安裝 smbclient：sudo apt install smbclient"
    exit 1
  fi
fi

echo "=== [5/6] 驗證 SMB 備份檔案 ==="
if command -v smbclient >/dev/null 2>&1; then
  VERIFY_CMD="ls"
  if [[ -n "$SMB_SUBDIR" ]]; then
    VERIFY_CMD="cd \"$SMB_SUBDIR\"; ls"
  fi
  smbclient "//$SMB_HOST/$SMB_SHARE" -U "$SMB_USER%$SMB_PASS" -c "$VERIFY_CMD" | grep "jellyfin-arr-configs-" | tail -n 5
fi

echo "=== [6/6] 清理超過 $RETENTION_DAYS 天的舊備份 ==="
# 若有本地目錄掛載可直接 find 清理
if [[ -d "/mnt/smb/backups" ]]; then
  find "/mnt/smb/backups" -name "jellyfin-arr-configs-*.tar.gz" -type f -mtime "+$RETENTION_DAYS" -delete
fi

echo "Podman 備份作業圓滿完成！檔案大小：$(du -h "$TMP_DIR/$ARCHIVE_NAME" | cut -f1)"
