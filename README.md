# Jellyfin + *Arr 全自動影音串流架構 (具名 Volume + SMB 片庫與自動備份版)

這套 Docker Compose 將 **點片介面、來源抓取、自動追劇/追番、BT 下載、SMB 遠端分類片庫、Config 自動備份至 SMB** 整合在同一個 Compose 專案內，無需修改 Linux 主機的 `/etc/fstab` 即可透過內建 CIFS Volume 直接讀寫 TrueNAS SMB (`//192.168.0.21/media` 與 `//192.168.0.21/docker`)。

> 📖 **完整一步步設定與還原清單**：請參閱 👉 [SETUP_GUIDE.md](./SETUP_GUIDE.md)  
> 🦭 **Podman 專屬指南 (Rootless / Rootful)**：請參閱 👉 [PODMAN_GUIDE.md](./PODMAN_GUIDE.md)

---

## 一、架構與資料流規劃

```text
  [使用者]
     │  1. 像 Netflix 一樣瀏覽與一鍵點片
     ▼
  Seerr (:5055) ──(同步已入庫狀態)──▶ Jellyfin (:8096) ──▶ [smb_media:/data/media]
     │                                                        ├── Movie / Movie-Anime
     │ 2. 發送電影 / 影集 / 動漫請求                             ├── TV-Show / TV-Show-Anime
     ▼                                                        ├── Music / Music-FLAC / Music-ACC
  Radarr (:7878) / Sonarr (:8989) ◀──(Hardlink 歸檔入庫)──┐    ├── Book / Picture / Video / Project / NSFW
     │                                                   │    └── downloads/  (BT 下載區)
     │ 3. 查詢種子來源                                     │
     ▼                                                   │
  Prowlarr (:9696) ──────────▶ qBittorrent (:8080) ──────┘

  [backup 容器] ──(每天 04:00 安全暫停容器 3~5 秒)──▶ [smb_config_backup]
                                                     //192.168.0.21/docker/jellyfin-arr-stack-backups
```

### Volume 命名與儲存規劃

| Volume 名稱 | 類型 | 掛載內容 | 設計原因 |
| :--- | :--- | :--- | :--- |
| **`jellyfin_config`**、**`qbittorrent_config`**、**`prowlarr_config`**、**`sonarr_config`**、**`radarr_config`**、**`seerr_config`** | 本機 Docker Named Volumes | 各服務 `/config` 設定與資料庫 | SQLite WAL 資料庫放本機速度最快且絕不鎖死損壞，具名管理好辨識。 |
| **`smb_media`** | Docker 內建 CIFS Volume | `//192.168.0.21/media` | 全部媒體分類與 BT 下載區集中於 TrueNAS，支援 **SMB Hardlink（零雙倍空間）**。 |
| **`smb_config_backup`** | Docker 內建 CIFS Volume | `//192.168.0.21/docker/jellyfin-arr-stack-backups` | `backup` 容器每日自動將上述 6 個具名 Config Volume 打包備份至此 SMB 路徑（預設保留 14 天）。 |

---

## 二、服務清單與預設 Port

| 服務 | 用途 | 容器名稱 | 預設對外 Port |
| :--- | :--- | :--- | :--- |
| **Seerr** *(原 Jellyseerr)* | 統一搜片、一鍵點片、自動追劇請求前台 | `seerr` | `5055` |
| **Jellyfin** | 影音串流播放器與片庫伺服器 | `jellyfin` | `8096` |
| **Sonarr** | 影集、日韓劇、動漫番劇自動追蹤與整理 | `sonarr` | `8989` |
| **Radarr** | 電影、動畫劇場版自動追蹤與整理 | `radarr` | `7878` |
| **Prowlarr** | 統一管理所有 BT / PT 來源站點 (Indexer) | `prowlarr` | `9696` |
| **qBittorrent** | BT 下載器 | `qbittorrent` | `8080` (WebUI)、`6881` (BT) |
| **Backup** | 每日定時自動停機備份所有 Config 至 SMB | `jellyfin-arr-backup` | *(背景執行)* |

---

## 三、常用備份與還原指令

```bash
# 手動立即執行一次 Config 備份至 SMB
docker compose exec backup backup

# 查看 SMB 備份資料夾內的歷史備份檔
docker compose exec backup ls -lh /archive

# 未來重灌 VM 或換機時，從 SMB 一鍵還原全部 6 個服務的 Config
chmod +x restore-config.sh
./restore-config.sh
```

---

## 四、Podman 版本支援

本專案同時原生支援 **Podman (Daemonless / Rootless)** 架構：
- **專屬 Compose 檔案**：[podman-compose.yml](./podman-compose.yml)（內建 `userns_mode: keep-id` 與相容性調整）
- **原生備份腳本**：[podman-backup.sh](./podman-backup.sh)（利用原生命令備份，零 Socket 依賴）
- **原生還原腳本**：[podman-restore.sh](./podman-restore.sh)（支援還原 Docker 或 Podman 的任何備份檔）
- **Rootless SMB 設定**：[setup-podman-smb.sh](./setup-podman-smb.sh)
- **詳細教學**：請參閱 [PODMAN_GUIDE.md](./PODMAN_GUIDE.md)

> ⚠️ **修改 `.env` 的 SMB 參數後需重建對應 SMB Volume**  
> 若日後更改 `SMB_SHARE_PATH`、`SMB_BACKUP_PATH`、`SMB_USER`、`SMB_PASS` 或 `SMB_VERSION`，需執行：  
> `docker compose down && docker volume rm smb_media smb_config_backup && docker compose up -d`  
> （此動作僅移除掛載定義，不會刪除本機 `*_config` 資料與遠端 SMB 檔案）。
