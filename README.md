# Hướng dẫn Tự Host RustDesk trong Mạng Nội Bộ (Linux systemd + IP tĩnh)

Bộ cấu hình này thiết kế riêng cho môi trường công ty:
- **Mạng nội bộ hoàn toàn (LAN)**, các máy đều có **IP tĩnh**.
- **Server Linux** chạy trực tiếp bằng **`systemd`** (không dùng Docker).
- Điều khiển tập trung từ **1 vị trí (PC hoặc Tablet iPad/Android)** ra nhiều máy khác trong công ty.

---

## 1. Cấu trúc thư mục

```text
remote_rustdesk/
├── README.md                              # Tài liệu hướng dẫn đầy đủ
├── server/                                # CÁCH 1: Cài trực tiếp Linux systemd (không Docker)
│   ├── setup-all-a-to-z.sh                # Script A-Z (chạy 1 lệnh cài toàn bộ)
│   ├── install-rustdesk-server.sh         # Cài riêng hbbs + hbbr + firewall
│   ├── install-rustdesk-api.sh            # Cài riêng Web Quản lý & API (build từ nguồn)
│   ├── backup-rustdesk.sh                 # Sao lưu cặp khóa id_ed25519 & DB
│   └── systemd/
│       ├── rustdesk-hbbs.service
│       ├── rustdesk-hbbr.service
│       └── rustdesk-api.service
├── server-docker/                         # CÁCH 2: Cài bằng Docker Compose trên Linux
│   ├── setup-docker-a-to-z.sh             # Script A-Z (chạy 1 lệnh cài Docker + toàn bộ stack)
│   ├── docker-compose.yml                 # Stack hbbs + hbbr + rustdesk-api (network_mode: host)
│   ├── .env.example                       # Mẫu biến môi trường
│   └── backup-docker.sh                   # Sao lưu toàn bộ data + .env + compose
└── client/
    └── deploy-windows-client.ps1          # Script PowerShell cài & cấu hình máy Windows hàng loạt
```

> **Chọn `server/` (systemd) hay `server-docker/` (Docker)?**
> - **`server-docker/` (Khuyên dùng nếu server Linux có Internet khi cài):** Nhanh nhất (~1–2 phút), dùng ảnh dựng sẵn, không cần cài Go/Node.js để build, nâng cấp chỉ cần `docker compose pull && docker compose up -d`.
> - **`server/` (systemd, không Docker):** Phù hợp nếu quy định công ty không cho cài Docker trên server, hoặc muốn chạy binary native cực nhẹ trực tiếp trên Linux.
> - **Lưu ý:** Chỉ chọn **1 trong 2 cách** trên cùng 1 server (vì cả hai cùng dùng các cổng `21114–21117`).

---

## 2. Nên chọn mô hình nào khi điều khiển từ PC / Tablet ra nhiều máy?

| Nhu cầu thực tế | Giải pháp khuyến nghị | Lý do |
| :--- | :--- | :--- |
| Điều khiển từ **1 PC hoặc 1 Tablet** (hoặc 1–2 thiết bị cố định) tới **vài chục máy** | **RustDesk Server OSS (`hbbs` + `hbbr`)** *(bộ script trong repo này)* | Rất nhẹ, cực bền, không cần bảo trì thêm DB/Web app. Hỗ trợ đầy đủ cả Windows, macOS, Linux, iPadOS, Android. Lưu danh sách máy vào **Favorites** kèm tên gợi nhớ (Alias) và mật khẩu cố định để chạm là vào. |
| Dùng **nhiều thiết bị điều khiển** (PC + nhiều Tablet + nhiều IT) và muốn **tự đồng bộ Sổ địa chỉ (Address Book) + phân nhóm phòng ban + xem Online/Offline** | **RustDesk Server OSS + API Server** (VD: `rustdesk-api` cộng đồng hoặc **RustDesk Server Pro**) | Cứ đăng nhập tài khoản trên PC hay Tablet là tự có đủ danh sách máy đã phân nhóm, không cần nhập lại danh sách trên từng thiết bị. *(Có thể cài OSS trước ngay bây giờ, sau này gắn thêm API Server mà không cần đổi Key!)* |
| Chỉ muốn kết nối thẳng bằng IP tĩnh không cài server | Direct IP Access (port TCP 21118) | **Không khuyến nghị làm giải pháp chính** nếu dùng Tablet/nhiều máy (phải mở Firewall trên mọi máy bị điều khiển, không thấy trạng thái Online/Offline, dễ vướng khi khác VLAN). Chỉ nên bật làm phương án dự phòng. |

---

## 3. Cài đặt trên Server Linux (chọn 1 trong 2 cách A-Z)

### Cách A (Siêu nhanh): Cài A-Z bằng Docker (`server-docker/`)

1. **Copy thư mục `server-docker/` lên server Linux** (thay `192.168.1.10` bằng IP tĩnh server):
   ```powershell
   scp -r D:\Workspace\remote_rustdesk\server-docker user@192.168.1.10:/tmp/rustdesk-docker
   ```
2. **Chạy 1 lệnh duy nhất từ A-Z trên server Linux:**
   ```bash
   cd /tmp/rustdesk-docker
   # Chạy tương tác (script sẽ hỏi từng thông số):
   sudo bash setup-docker-a-to-z.sh
   ```
   Hoặc chạy tự động không cần hỏi:
   ```bash
   sudo bash setup-docker-a-to-z.sh \
     --server-ip 192.168.1.10 \
     --lan-subnet 192.168.1.0/24 \
     --admin-password "MatKhauAdminManh!2026"
   ```
   Script tự động làm toàn bộ: cài Docker (nếu chưa có) → kéo image `hbbs`, `hbbr`, `rustdesk-api` → tạo cặp khóa `-k _` → đặt mật khẩu `admin` → khóa firewall chỉ cho dải LAN → cài cron backup hằng ngày tại `/opt/rustdesk-docker` → in ra **IP Server, Key và link Web Quản lý**.

---

### Cách B: Cài A-Z trực tiếp bằng `systemd` không Docker (`server/`)

1. **Copy thư mục `server/` lên server Linux:**
   ```powershell
   scp -r D:\Workspace\remote_rustdesk\server user@192.168.1.10:/tmp/rustdesk-setup
   ```
2. **Chạy 1 lệnh duy nhất từ A-Z trên server Linux:**
   ```bash
   cd /tmp/rustdesk-setup
   # Chạy tương tác (script sẽ hỏi từng thông số):
   sudo bash setup-all-a-to-z.sh
   ```
   Hoặc chạy tự động không cần hỏi:
   ```bash
   sudo bash setup-all-a-to-z.sh \
     --server-ip 192.168.1.10 \
     --lan-subnet 192.168.1.0/24 \
     --admin-password "MatKhauAdminManh!2026"
   ```
   Script tự động cài đủ Go (>= 1.21), Node.js 20 LTS, `hbbs`, `hbbr`, build & cài `rustdesk-api`, khóa firewall cho dải LAN và thiết lập backup tự động hằng ngày.

#### (Tùy chọn) Cài lẻ từng bước khi cần tùy biến hoặc cài offline
- **Nếu Server Linux KHÔNG có Internet (chỉ cài `hbbs` + `hbbr` offline):**
  ```bash
  sudo bash install-rustdesk-server.sh \
    --lan-subnet 192.168.1.0/24 \
    --zip /duong/dan/rustdesk-server-linux-amd64.zip
  ```
- **Các port được mở trên Server (chỉ cho dải LAN):**
  - `21114/TCP`: Web Quản lý & API (`rustdesk-api`)
  - `21115/TCP`: Kiểm tra NAT (`hbbs`)
  - `21116/TCP` & **`21116/UDP`**: Đăng ký ID, heartbeat, hole punching (`hbbs`)
  - `21117/TCP`: Relay nội bộ (`hbbr`)
  - `21118–21119/TCP`: Chỉ mở nếu bật cờ `--enable-web-client`
- **Đổi lại mật khẩu `admin` Web Quản lý bất cứ lúc nào:**
  - Nếu dùng `systemd`:
    ```bash
    sudo -u rustdesk bash -c 'set -a; source /etc/rustdesk-api.env; set +a; cd /opt/rustdesk-api && ./apimain reset-admin-pwd "MatKhauMoi!2026"'
    ```
  - Nếu dùng `Docker`:
    ```bash
    docker exec rustdesk-api ./apimain reset-admin-pwd "MatKhauMoi!2026"
    ```

---

## 4. Cài đặt trên máy bị điều khiển & máy điều khiển (PC / Tablet)

### Bước 1: Cấu hình mẫu trên 1 máy PC (để kiểm thử và xuất chuỗi Config)
1. Cài đặt RustDesk Client chính thức.
2. Vào **Settings (⚙) → Network → Unlock network settings**:
   - **ID Server:** IP tĩnh của server Linux (VD: `192.168.1.10`)
   - **Relay Server:** Để trống (hoặc điền `192.168.1.10`)
   - **API Server:** `http://192.168.1.10:21114` *(điền nếu đã cài Web Quản lý ở Bước 4; bỏ trống nếu chỉ dùng OSS thuần)*
   - **Key:** Dán nguyên chuỗi trong file `id_ed25519.pub`
3. Bấm **Apply**. Quay lại màn hình chính, thấy chấm xanh **Ready** ở góc dưới là xong.
4. Vào lại **Settings → Network → Export Server Config** để copy chuỗi `<CONFIG_STRING>` (dùng cho bước triển khai hàng loạt).

### Bước 2: Triển khai hàng loạt cho các máy Windows bị điều khiển
Chạy PowerShell bằng quyền **Administrator** trên từng máy (hoặc đẩy qua GPO / file share nội bộ):

```powershell
.\client\deploy-windows-client.ps1 `
    -InstallerPath "\\192.168.1.10\share\rustdesk-x.x.x-x86_64.exe" `
    -ConfigString "<DAN_CHUOI_EXPORT_SERVER_CONFIG>" `
    -PermanentPassword "MatKhauCoDinhManh!2026"
```

> **Mẹo cho kịch bản 1 nơi remote ra nhiều máy:**
> - Khi đặt `-PermanentPassword`, bạn vào **Settings → Security → Password** trên máy mẫu và chọn chế độ cho phép kết nối bằng **Permanent password** (hoặc *Use both passwords*) để Tablet/PC có thể vào trực tiếp mà không cần người ngồi trước màn hình bấm Accept.
> - Script sẽ in ra `Hostname | IPv4 | RustDesk ID` để bạn lưu vào file Excel quản lý.

### Bước 3: Thiết lập máy điều khiển trung tâm (PC / iPad / Android Tablet)
1. Cài app **RustDesk** (trên App Store cho iPad, Google Play hoặc APK từ GitHub cho Android, bản desktop cho PC).
2. Vào **Settings → ID/Relay Server**:
   - Nhập **ID Server** = IP tĩnh server Linux (`192.168.1.10`).
   - Nhập **API Server** = `http://192.168.1.10:21114` *(nếu có cài Web Quản lý)*.
   - Nhập **Key** = nội dung `id_ed25519.pub` (hoặc dùng nút **Import Server Config**).
3. **Nếu có cài Web Quản lý:** Đăng nhập tài khoản của bạn ngay trên app RustDesk (PC & Tablet) → tab **Address Book** sẽ tự đồng bộ danh sách toàn bộ máy công ty theo nhóm!
4. **Nếu chỉ dùng OSS thuần:** Kết nối lần đầu tới từng máy → bấm **Remember password** → thêm vào **Favorites** và đặt **Alias** dễ nhớ (VD: `PC-KeToan-01 (192.168.1.21)`). Từ lần sau trên Tablet/PC chỉ cần **chạm 1 lần** là remote vào ngay!

---

## 5. Xử lý sự cố thường gặp

- **Client báo `Not ready` / không kết nối được:**
  - Kiểm tra service: `sudo systemctl status rustdesk-hbbs rustdesk-hbbr`
  - Xem log trực tiếp: `sudo journalctl -u rustdesk-hbbs -u rustdesk-hbbr -f`
  - Kiểm tra đã mở đủ **`21116/UDP`** chưa (lỗi phổ biến nhất).
  - Kiểm tra lại **Key** có bị dính khoảng trắng hoặc xuống dòng ở cuối không.
- **Báo `Key mismatch`:**
  - Do copy thiếu ký tự của `id_ed25519.pub` hoặc `hbbr` chưa khởi động lại sau khi `hbbs` tạo khóa mới. Khởi động lại cả hai:
    ```bash
    sudo systemctl restart rustdesk-hbbs rustdesk-hbbr
    ```
- **Chuyển script từ Windows sang Linux bị lỗi `/usr/bin/env: 'bash\r'`:**
  - Chạy lệnh chuẩn hóa xuống dòng LF trên Linux:
    ```bash
    sed -i 's/\r$//' install-rustdesk-server.sh backup-rustdesk.sh systemd/*.service
    ```
