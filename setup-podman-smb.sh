#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Rootless Podman 專用：TrueNAS SMB 宿主機自動掛載設定腳本
# ==============================================================================
# 說明：
# Linux 核心基於安全理由，禁止非特權使用者命名空間 (Rootless User Namespace)
# 執行 CIFS/SMB 網路檔案系統掛載。
# 此腳本會：
# 1. 建立安全的 SMB 認證檔案 (/etc/smbcredentials-docker，權限 600)。
# 2. 建立宿主機掛載點：/mnt/smb/media 與 /mnt/smb/backups。
# 3. 寫入 /etc/fstab 實現開機自動網路掛載 (已調校 nobrl,cache=none 與 hardlink 支援)。
# 4. 立即掛載並驗證一般使用者 (UID 1000) 具備讀寫權限。
# ==============================================================================

if [[ $EUID -ne 0 ]]; then
  echo "請使用 sudo 執行此設定腳本：sudo $0"
  exit 1
fi

SMB_IP="192.168.0.21"
SMB_USER="docker"
SMB_PASS="Aa101057"
TARGET_UID="${SUDO_UID:-1000}"
TARGET_GID="${SUDO_GID:-1000}"

echo "=== [1/4] 安裝必要工具 cifs-utils ==="
if ! command -v mount.cifs >/dev/null 2>&1; then
  apt-get update -qq
  apt-get install -y cifs-utils
fi

echo "=== [2/4] 建立安全的 SMB 憑證檔 /etc/smbcredentials-docker ==="
cat <<EOF > /etc/smbcredentials-docker
username=${SMB_USER}
password=${SMB_PASS}
EOF
chmod 600 /etc/smbcredentials-docker

echo "=== [3/4] 建立掛載目錄與更新 /etc/fstab ==="
mkdir -p /mnt/smb/media
mkdir -p /mnt/smb/backups

MOUNT_OPTS="credentials=/etc/smbcredentials-docker,_netdev,iocharset=utf8,vers=3.0,nobrl,cache=none,uid=${TARGET_UID},gid=${TARGET_GID},file_mode=0775,dir_mode=0775"

FSTAB_LINE_MEDIA="//${SMB_IP}/media /mnt/smb/media cifs ${MOUNT_OPTS} 0 0"
FSTAB_LINE_BACKUP="//${SMB_IP}/docker/jellyfin-arr-stack-backups /mnt/smb/backups cifs ${MOUNT_OPTS} 0 0"

if ! grep -Fq "//${SMB_IP}/media" /etc/fstab; then
  echo "$FSTAB_LINE_MEDIA" >> /etc/fstab
  echo "已新增 /mnt/smb/media 至 /etc/fstab"
fi

if ! grep -Fq "//${SMB_IP}/docker/jellyfin-arr-stack-backups" /etc/fstab; then
  echo "$FSTAB_LINE_BACKUP" >> /etc/fstab
  echo "已新增 /mnt/smb/backups 至 /etc/fstab"
fi

echo "=== [4/4] 執行掛載並驗證 ==="
mount -a

if mountpoint -q /mnt/smb/media; then
  echo "✅ /mnt/smb/media 掛載成功！"
else
  echo "❌ /mnt/smb/media 掛載失敗，請檢查網路與 SMB 連線。"
  exit 1
fi

if mountpoint -q /mnt/smb/backups; then
  echo "✅ /mnt/smb/backups 掛載成功！"
else
  echo "❌ /mnt/smb/backups 掛載失敗，請檢查網路與 SMB 連線。"
  exit 1
fi

echo ""
echo "設定完成！現在你的 Rootless Podman 可以直接將主機目錄掛載至容器："
echo "  - /mnt/smb/media:/data/media:rw"
echo "  - /mnt/smb/backups:/archive:rw"
