# Jellyfin + *Arr 全自動影音串流 — 完整架設與串接教學 (Setup Guide)

本指南對應目前部署於主機的設定：
- **本機具名 Volumes (`jellyfin_config`、`qbittorrent_config`、`prowlarr_config`、`sonarr_config`、`radarr_config`、`seerr_config`)**：存放各服務的 SQLite 資料庫與設定，確保效能與穩定性。
- **SMB Config 自動備份 (`//192.168.0.21/docker/jellyfin-arr-stack-backups` → `smb_config_backup`)**：透過 `jellyfin-arr-backup` 容器每天凌晨 `04:00` 安全暫停服務數秒並打包備份全部 6 個 Config 至 SMB（預設保留 14 天）。
- **SMB 媒體與下載掛載 (`//192.168.0.21/media` → `smb_media:/data/media`)**：集中存放全部媒體分類與 BT 下載區（已啟用 `nobrl,cache=none,iocharset=utf8`，實測支援寫入與 SMB Hardlink）。
- **Podman 支援**：若欲改用 Podman 部署，請參閱專屬指南 👉 [PODMAN_GUIDE.md](./PODMAN_GUIDE.md)。

---

## 目錄
1. [目錄與路徑對照表](#一目錄與路徑對照表)
2. [各服務 Web UI 串接設定（按順序做）](#二各服務-web-ui-串接設定按順序做)
   - [2.1 qBittorrent (`:8080`)](#21-qbittorrent-8080)
   - [2.2 Jellyfin (`:8096`)](#22-jellyfin-8096)
   - [2.3 Radarr (`:7878`) — 電影與動畫電影](#23-radarr-7878--電影與動畫電影)
   - [2.4 Sonarr (`:8989`) — 一般影集與動漫番劇](#24-sonarr-8989--一般影集與動漫番劇)
   - [2.5 Prowlarr (`:9696`) — 來源抓取管理](#25-prowlarr-9696--來源抓取管理)
   - [2.6 Seerr (`:5055`) — 類 Netflix 點片前台](#26-seerr-5055--類-netflix-點片前台)
3. [日常維運與常見問題排錯](#三日常維運與常見問題排錯)

---

## 一、目錄與路徑對照表

所有容器 (`jellyfin`、`qbittorrent`、`sonarr`、`radarr`) 都已將 `//192.168.0.21/media` 掛載於 `/data/media`：

| 分類 | 容器內路徑 | 用途說明 |
| :--- | :--- | :--- |
| 電影 | `/data/media/Movie` | Jellyfin 電影庫、Radarr 預設 Root Folder、Seerr 電影路徑 |
| 動畫電影 | `/data/media/Movie-Anime` | Jellyfin 動畫電影庫、Radarr 第二 Root Folder |
| 一般影集 | `/data/media/TV-Show` | Jellyfin 影集庫、Sonarr 預設 Root Folder、Seerr 影集路徑 |
| 動漫番劇 | `/data/media/TV-Show-Anime` | Jellyfin 動漫庫、Sonarr 第二 Root Folder、Seerr Anime Root Folder |
| BT 下載區 | `/data/media/downloads` | qBittorrent 預設下載路徑，Sonarr / Radarr 自動 Hardlink 入庫來源 |
| 舊下載區 | `/data/media/Download` | 既有舊下載檔保留區（不會被自動刪除，如需匯入可用 Manual Import） |
| 音樂 | `/data/media/Music`、`/data/media/Music-FLAC`、`/data/media/Music-ACC` | Jellyfin 音樂庫（選用） |
| 書籍／圖片 | `/data/media/Book`、`/data/media/Picture` | Jellyfin 書籍／相片庫（選用） |
| 影片／專案 | `/data/media/Video`、`/data/media/Project` | Jellyfin 一般影片／專案庫（選用） |
| 私密分類 | `/data/media/NSFW` | Jellyfin 獨立媒體庫（選用，可設定僅特定使用者可見） |

---

## 二、各服務 Web UI 串接設定（按順序做）

> 💡 **內部連線黃金法則**  
> 容器之間互相連線時，**Host / URL 一律填寫容器名稱**（例如 `qbittorrent`、`http://sonarr:8989`、`http://jellyfin:8096`），**不要填 `localhost` 或 `127.0.0.1`**。

---

### 2.1 qBittorrent (`http://<主機IP>:8080`)

- [ ] **1. 取得初始臨時密碼並登入**
  ```bash
  docker logs qbittorrent | grep -i password
  ```
  使用帳號 `admin` 與查到的臨時密碼登入。

- [ ] **2. 修改帳號密碼**  
  右上角齒輪 **Tools → Options → Web UI**，修改 `Username` 與 `Password`，滑到底部按 **Save**。

- [ ] **3. 設定下載路徑與自動分類**  
  前往 **Tools → Options → Downloads**：
  - **Default Torrent Management Mode**：選 **`Automatic`**（必改！否則分類子資料夾不會自動歸位）
  - **Default Save Path**：填入 **`/data/media/downloads`**
  - 滑到底部按 **Save**。

- [ ] **4. 設定做種上限（控管 SMB 剩餘空間）**  
  前往 **Tools → Options → BitTorrent → Seeding Limits**：
  - 勾選 **When ratio reaches**（例如 `1.0`）與／或 **When seeding time reaches**（例如 `1440` 分鐘 = 24 小時）
  - **Then**：選擇 **`Stop torrent`**（或 **`Pause torrent`**），按 **Save**。
  > 搭配下方 Sonarr / Radarr 的 `Remove Completed`，做種達標後會自動清除 `downloads/` 裡的種子與暫存指向，只保留整理入庫的影片檔。

---

### 2.2 Jellyfin (`http://<主機IP>:8096`)

- [ ] **1. 完成初始化精靈**
  - 語言選 **繁體中文 (台灣)**，建立管理員帳號與密碼。

- [ ] **2. 匯入現有的分類媒體庫**  
  進入 **控制台 (Dashboard) → 媒體庫 (Libraries) → 新增媒體庫**：

  | 媒體庫名稱 | 內容類型 | 資料夾路徑 |
  | :--- | :--- | :--- |
  | **電影** | `電影 (Movies)` | `/data/media/Movie` |
  | **動畫電影** | `電影 (Movies)` | `/data/media/Movie-Anime` |
  | **影集** | `電視節目 (Shows)` | `/data/media/TV-Show` |
  | **動漫** | `電視節目 (Shows)` | `/data/media/TV-Show-Anime` |
  | *(選用)* **音樂** | `音樂 (Music)` | `/data/media/Music`、`/data/media/Music-FLAC`、`/data/media/Music-ACC` |
  | *(選用)* **書籍 / 相片** | `書籍` / `相片` | `/data/media/Book`、`/data/media/Picture` |
  | *(選用)* **影片 / 專案** | `混合內容` 或 `家庭影片與相片` | `/data/media/Video`、`/data/media/Project` |
  | *(選用)* **NSFW** | `電影` 或 `家庭影片與相片` | `/data/media/NSFW`（可在「使用者 → 存取權」限制誰能看到此媒體庫） |

  > 建議在「電影／影集／動漫」媒體庫設定中將 **偏好下載語言** 設為 `Chinese`，**國家/地區** 設為 `Taiwan`。

---

### 2.3 Radarr (`http://<主機IP>:7878`) — 電影與動畫電影

- [ ] **1. 首次開啟建立管理員驗證**（選 `Forms (Login Page)`）。

- [ ] **2. 設定 Root Folders 與 Hardlink (`Settings → Media Management`)**
  - 點擊上方 **`Show Advanced`**。
  - 確認 **Importing → Use Hardlinks instead of Copy** **已勾選**。
  - 確認 **Permissions → Set Permissions** 為 **未勾選（關閉）**。
  - **Root Folders → Add Root Folder**，加入兩個目錄：
    - **`/data/media/Movie`**
    - **`/data/media/Movie-Anime`**
  - 點擊上方 **Save Changes**。

- [ ] **3. 匯入已存在的電影（讓 Radarr 知道你原本就有那 ~20 部電影）**  
  前往 **Movies → Library Import**：
  - 選擇 `/data/media/Movie` 與 `/data/media/Movie-Anime` 掃描匯入，之後 Seerr 就不會重複點到已經有的電影！

- [ ] **4. 綁定 qBittorrent (`Settings → Download Clients`)**
  - `+` → **qBittorrent**：
    - **Host**：`qbittorrent`、**Port**：`8080`
    - **Username / Password**：步驟 2.1 設定的帳密
    - **Category**：`movies`
  - **Test → Save**。
  - 同頁面下方 **Completed Download Handling** 確認 **`Enable`** 與 **`Remove Completed`** 都有打勾。

- [ ] **5. 複製 API Key**：**Settings → General → Security** 複製 **API Key**。

---

### 2.4 Sonarr (`http://<主機IP>:8989`) — 一般影集與動漫番劇

- [ ] **1. 首次開啟建立管理員驗證**（選 `Forms (Login Page)`）。

- [ ] **2. 設定 Root Folders 與 Hardlink (`Settings → Media Management`)**
  - 點擊上方 **`Show Advanced`**。
  - 確認 **Importing → Use Hardlinks instead of Copy** **已勾選**。
  - 確認 **Permissions → Set Permissions** 為 **未勾選（關閉）**。
  - **Root Folders → Add Root Folder**，加入兩個目錄：
    - **`/data/media/TV-Show`**
    - **`/data/media/TV-Show-Anime`**
  - 點擊上方 **Save Changes**。

- [ ] **3. 匯入已存在的影集與動漫**  
  前往 **Series → Library Import**：
  - 匯入 `/data/media/TV-Show`（`Series Type` 選 `Standard`）。
  - 匯入 `/data/media/TV-Show-Anime`（匯入時將 `Series Type` 選為 **`Anime`**）。

- [ ] **4. 綁定 qBittorrent (`Settings → Download Clients`)**
  - `+` → **qBittorrent**：
    - **Host**：`qbittorrent`、**Port**：`8080`
    - **Username / Password**：步驟 2.1 設定的帳密
    - **Category**：`tv-sonarr`
  - **Test → Save**。
  - 同頁面下方 **Completed Download Handling** 確認 **`Enable`** 與 **`Remove Completed`** 都有打勾。

- [ ] **5. 複製 API Key**：**Settings → General → Security** 複製 **API Key**。

---

### 2.5 Prowlarr (`http://<主機IP>:9696`) — 來源抓取管理

- [ ] **1. 首次開啟建立管理員驗證**。

- [ ] **2. 綁定 Sonarr 與 Radarr (`Settings → Apps`)**
  - `+` → **Sonarr**：
    - **Prowlarr Server**：`http://prowlarr:9696`
    - **Sonarr Server**：`http://sonarr:8989`
    - **API Key**：貼上 Sonarr API Key → **Test → Save**
  - `+` → **Radarr**：
    - **Prowlarr Server**：`http://prowlarr:9696`
    - **Radarr Server**：`http://radarr:7878`
    - **API Key**：貼上 Radarr API Key → **Test → Save**

- [ ] **3. 新增來源站點 (`Indexers → Add Indexer`)**
  - **動漫推薦**：`Nyaa.si`、`AnimeTosho`
  - **電影／影集推薦**：`1337x`、`TorrentGalaxy`、`YTS`、`EZTV`（或你常用的 PT 站）
  - 加完後回到 **Settings → Apps** 點擊 **`Sync App Indexers`**。

---

### 2.6 Seerr (`http://<主機IP>:5055`) — 類 Netflix 點片前台

- [ ] **1. 連接 Jellyfin**
  - 選擇 **Jellyfin**、**Hostname**：`jellyfin`、**Port**：`8096`。
  - 輸入 Jellyfin 管理員帳密登入 → **Sync Libraries** 勾選電影、動畫電影、影集、動漫媒體庫並掃描。

- [ ] **2. 連接 Radarr 與 Sonarr (`Settings → Services`)**
  - **Add Radarr Server**：
    - 勾選 `Default Server`
    - **Hostname**：`radarr`、**Port**：`7878`、貼上 Radarr API Key → **Test**
    - **Root Folder**：`/data/media/Movie`
    - 勾選 `Enable Scan` → **Save Changes**
    *(小技巧：若常透過 Seerr 點動畫電影，可再新增第二組 Radarr Server 指到 `/data/media/Movie-Anime`，點片時即可手動選要放進一般電影還是動畫電影！)*
  - **Add Sonarr Server**：
    - 勾選 `Default Server`
    - **Hostname**：`sonarr`、**Port**：`8989`、貼上 Sonarr API Key → **Test**
    - **Root Folder**：`/data/media/TV-Show`
    - **Anime Root Folder**：`/data/media/TV-Show-Anime`
    - 勾選 `Season Folders` 與 `Enable Scan` → **Save Changes**

---

## 三、日常維運與常見問題排錯

### 1. 修改 `.env` 的 SMB 參數後沒生效？
```bash
docker compose down
docker volume rm smb_media smb_config_backup
docker compose up -d
```

### 2. TrueNAS (`192.168.0.21`) 重開機後，容器抓不到 `/data/media`？
```bash
docker compose restart jellyfin qbittorrent sonarr radarr backup
```

### 3. Sonarr / Radarr 出現 `Not enough free space` 警告？
到 Sonarr / Radarr 的 **Settings → Media Management**（開啟 `Show Advanced`），勾選 **`Skip Free Space Check`**。（目前 TrueNAS `//192.168.0.21/media` 總容量 1.9 TB、剩餘約 89 GB，請留意容量空間。）

### 4. 若遇 Cloudflare 擋公開 BT 站（如 `1337x`）
可在 `docker-compose.yml` 加入 `ghcr.io/thephaseless/byparr:latest`（Port `8191`，`shm_size: 512mb`），並在 Prowlarr 加入 FlareSolverr Proxy 指向 `http://byparr:8191`。

### 5. 手動觸發 Config 備份與災難還原
```bash
# 手動立即執行一次安全停機備份至 //192.168.0.21/docker/jellyfin-arr-stack-backups
docker compose exec backup backup

# 檢視 SMB 上的備份檔案
docker compose exec backup ls -lh /archive

# 未來重灌 VM 或移機時，一鍵還原全部 6 個具名 Config Volumes
./restore-config.sh
```
