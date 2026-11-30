#!/usr/bin/env bash
set -euo pipefail

# 若尚無 .env，從範本複製一份
if [[ ! -f .env ]]; then
  cp .env.example .env
  echo "已建立 .env，請務必填寫 SMB_SHARE_PATH、SMB_BACKUP_PATH、SMB_USER 與 SMB_PASS 後再啟動 Docker Compose。"
fi

# 檢查 Linux 主機是否已安裝 cifs-utils (Docker 內建 CIFS Volume 需要此套件)
if ! command -v mount.cifs >/dev/null 2>&1; then
  echo "⚠️  偵測到系統尚未安裝 cifs-utils (mount.cifs)。"
  echo "    使用 Docker Compose 內建 SMB/CIFS Volume 前，請先執行："
  echo "    Ubuntu / Debian: sudo apt update && sudo apt install -y cifs-utils"
  echo "    CentOS / RHEL  : sudo dnf install -y cifs-utils"
  echo ""
fi

echo "本專案所有 /config 已改用 Docker Named Volumes (jellyfin_config 等)，會由 Docker 自動建立與管理。"
echo "請確認 .env 中的 SMB_SHARE_PATH、SMB_BACKUP_PATH (須先存在於 SMB)、SMB_USER 與 SMB_PASS 已填寫正確，"
echo "接著執行：docker compose up -d"
