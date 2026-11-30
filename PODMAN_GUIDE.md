# Jellyfin + *Arr 全自動影音串流 — Podman 專屬部署與維運指南 (Podman Guide)

本指南專門為習慣或希望採用 **Podman (Daemonless / Rootless)** 的環境所設計。支援兩種部署模式：
- **模式 A（Rootful 模式 / `sudo podman compose`）**：使用方式與 Docker Compose 99% 一致，原生支援 Compose CIFS 具名掛載。
- **模式 B（Rootless 模式 / 一般使用者 `podman`）**：Podman 最具安全優勢的非特權模式，結合宿主機 SMB 自動掛載與 `keep-id` 使用者命名空間。

---

## 目錄
1. [Podman 與 Docker 的關鍵架構差異](#一podman-與-docker-的關鍵架構差異)
2. [模式 A：Rootful Podman Compose (最快上手)](#二模式-arootful-podman-compose-最快上手)
3. [模式 B：Rootless Podman (最高安全架構，推薦)](#三模式-brootless-podman-最高安全架構推薦)
4. [Podman 原生備份與災難還原](#四podman-原生備份與災難還原)
5. [從 Docker Compose 一鍵平滑遷移至 Podman](#五從-docker-compose-一鍵平滑遷移至-podman)

---

## 一、Podman 與 Docker 的關鍵架構差異

| 特性 | Docker Compose | Podman (Rootful) | Podman (Rootless) |
| :--- | :--- | :--- | :--- |
| **守護行程 (Daemon)** | 需要 `dockerd` (Root) | **無 (Fork/Exec 模型)** | **無 (Fork/Exec 模型)** |
| **執行權限** | Host Root | Host Root | **一般使用者 (UID 1000)** |
| **CIFS/SMB Volume** | Compose 內建 CIFS Driver | **支援 Compose 內建 CIFS** | **需由主機掛載後 Bind Mount** *(Linux 核心限制非特權 namespace 掛載 CIFS)* |
| **UID 映射** | `PUID/PGID=1000` | `PUID/PGID=1000` | 需要 **`userns_mode: keep-id`** 使內部與外部 UID 保持 1000 |
| **Volume 備份** | 依賴 `/var/run/docker.sock` 輔助容器 | 可用原生指令或 Socket | **原生 `podman volume export` / `import` (零依賴最穩)** |

---

## 二、模式 A：Rootful Podman Compose (最快上手)

在此模式下，直接透過 `sudo podman compose`（或 `sudo podman-compose`）執行，Compose 會自動調用系統的 `mount.cifs` 建立具名 CIFS Volume，無需更動主機掛載設定。

### 1. 準備環境與設定檔
```bash
# 1. 確保安裝 cifs-utils 與 podman
sudo apt update && sudo apt install -y cifs-utils podman podman-compose

# 2. 確認 .env 內的 SMB 設定 (已更新為專屬帳號 docker)
SMB_SHARE_PATH=//192.168.0.21/media
SMB_BACKUP_PATH=//192.168.0.21/docker/jellyfin-arr-stack-backups
SMB_USER=docker
SMB_PASS=Aa101057
```

### 2. 啟動服務
```bash
sudo podman-compose -f podman-compose.yml up -d
# 或使用原生 podman compose 外掛：
sudo podman compose -f podman-compose.yml up -d
```

### 3. 檢查狀態
```bash
sudo podman ps
```

---

## 三、模式 B：Rootless Podman (最高安全架構，推薦)

Rootless 模式完全不需要 root 權限執行容器，即使容器遭遇攻擊逃逸也無法危害主機系統。

### 為什麼 Rootless 需要宿主機先掛載 SMB？
Linux 核心基於安全沙盒機制，**嚴格禁止非特權使用者命名空間（User Namespace）執行 CIFS/NFS 網路檔案系統掛載**（否則會回傳 `Operation not permitted`）。
因此官方標準解法為：**宿主機先掛載 SMB 目錄，再以 Bind Mount 掛進容器**。

### 步驟 1：使用提供的腳本一鍵設定主機 SMB 掛載
專案內已提供 `setup-podman-smb.sh`，會自動產生憑證檔並設定 `/etc/fstab`：
```bash
chmod +x setup-podman-smb.sh
sudo ./setup-podman-smb.sh
```
此腳本會：
- 建立安全的憑證檔 `/etc/smbcredentials-docker`（權限 `600`，使用者 `docker`）。
- 掛載 `//192.168.0.21/media` 至 `/mnt/smb/media`。
- 掛載 `//192.168.0.21/docker/jellyfin-arr-stack-backups` 至 `/mnt/smb/backups`。
- 寫入 `/etc/fstab` 保證重開機自動掛載。

### 步驟 2：啟用一般使用者的常駐背景權限 (Linger)
避免 SSH 斷線後 systemd 自動清理使用者 Session：
```bash
sudo loginctl enable-linger $USER
```

### 步驟 3：以一般使用者啟動 Podman Compose
```bash
# 指定將主機已掛載好的 /mnt/smb/media 掛進容器
export SMB_MEDIA_MOUNT=/mnt/smb/media

# 啟動全部 6 個服務
podman-compose -f podman-compose.yml up -d
```

### 步驟 4：檢查容器運作
```bash
podman ps
```

---

## 四、Podman 原生備份與災難還原

Podman 具備原生 `podman volume export` 與 `import` 功能，無需像 Docker 一樣依賴複雜且具安全性爭議的 `/var/run/docker.sock` 容器。

### 1. 手動立即備份
專案內的 `podman-backup.sh` 會：
1. 優雅暫停 6 個容器（避免 SQLite WAL 鎖死）。
2. 打包 6 個具名 Volume 為 `jellyfin-arr-configs-YYYY-MM-DDTHH-MM-SS.tar.gz`。
3. 立即重啟容器（停機僅約 5~10 秒）。
4. 自動送入 TrueNAS SMB 目錄並自動清理超過 14 天的舊備份。

```bash
chmod +x podman-backup.sh
./podman-backup.sh
```

### 2. 設定每天凌晨 04:00 自動備份 (Crontab)
執行 `crontab -e` 並加入下行：
```cron
0 4 * * * /bin/bash /home/hi66724389/jellyfin-arr-stack/podman-backup.sh >> /home/hi66724389/jellyfin-arr-stack/podman-backup.log 2>&1
```

### 3. 一鍵災難還原 (可直接還原 Docker 版或 Podman 版的備份檔)
```bash
chmod +x podman-restore.sh

# 自動還原 SMB 上最新的一份備份：
./podman-restore.sh

# 或指定特定歷史備份檔還原：
./podman-restore.sh jellyfin-arr-configs-2026-11-13T08-22-41.tar.gz
```

> 💡 **備份檔 100% 雙向互通**  
> `podman-backup.sh` 產生的壓縮檔目錄結構與 Docker 版完全相同（皆為 `backup/<volume_name>/...`），因此無論以前是由 Docker 備份、還是未來由 Podman 備份，兩套還原腳本皆可無縫通用。

---

## 五、從 Docker Compose 一鍵平滑遷移至 Podman

如果你目前正在運行 Docker 版，希望將現有片庫設定、Sonarr/Radarr 訂閱無縫轉移到 Podman：

```bash
# 1. 在 Docker 環境下執行最後一次最新備份
cd ~/jellyfin-arr-stack
docker compose exec backup backup

# 2. 停止並清除舊的 Docker 容器 (本機具名 Volume 與 SMB 檔案皆會保留)
docker compose down

# 3. 執行 Podman 還原腳本 (會自動從 SMB 抓取剛才產生的最新備份檔並匯入 Podman Volumes)
./podman-restore.sh

# 4. 驗證服務狀態
podman ps
```
所有 Web UI 帳號密碼、影音庫設定、下載佇列將完全無損保留！
