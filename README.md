# Boss Voice Lab iOS

Ứng dụng iOS hợp nhất để test hai backend độc lập:

- **OpenAI Realtime** — session/history, text SSE, SwiftData cache, artifact/export, WebRTC realtime và telemetry.
- **Custom Voice Pipeline** — session/history, text SSE, audio playback/interruption và WebSocket voice. WebRTC vẫn có trong Debug để đối chiếu.

Hai backend không dùng chung database hay session ID. App chỉ dùng chung beta token và installation ID để xác thực, sau đó route request về đúng backend.

## Yêu cầu

- Xcode 26.x, iOS 17+
- Swift 6
- WebRTC `150.0.0` (Swift Package Manager tự resolve)
- Hai backend ở thư mục ngang hàng `test_voice_agent` và `test_voice_agent_2`

## Cấu trúc

```text
BossVoiceLab.xcodeproj
App/                              # App shell, engine picker, Debug settings
Packages/
  Sources/SharedBetaCore/         # auth headers, installation ID, URL policy
  Sources/OpenAIRealtimeFeature/  # OpenAI Realtime harness đã chuyển sang module
  Sources/CustomPipelineFeature/  # Custom Pipeline harness đã chuyển sang module
Config/                           # xcconfig và Info.plist theo build mode
BossVoiceLabTests/
```

Installation ID là UUID chuẩn hóa lowercase, được lưu trong Keychain với
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. HTTP, SSE và WebSocket luôn gửi
`X-Client-Installation-ID`. `Authorization: Bearer ...` chỉ được thêm khi beta token không rỗng.
Token không được đưa vào URL hoặc log.

## 1. Chạy tất cả ở local

Mở hai terminal và chạy backend ở chế độ auth-off:

```bash
cd /Users/dung/Desktop/agent-labs/test_voice_agent
BETA_REQUIRE_AUTH=false REALTIME_HOST=0.0.0.0 REALTIME_PORT=8001 \
  poetry run realtime-api
```

```bash
cd /Users/dung/Desktop/agent-labs/test_voice_agent_2
BETA_REQUIRE_AUTH=false \
  poetry run uvicorn voice_agent_lab.main:app --host 0.0.0.0 --port 8002
```

Sau đó mở `BossVoiceLab.xcodeproj`, chọn scheme `BossVoiceLab` và chạy Debug:

- Simulator dùng mặc định `http://127.0.0.1:8001` và `http://127.0.0.1:8002`.
- iPhone thật: tại Engine Picker, mở **Settings**, thay `127.0.0.1` bằng IP LAN của Mac. Mac và iPhone phải cùng mạng.
- Dù backend auth-off, app vẫn gửi installation ID nên session của lần cài app này vẫn được phân nhóm.

## 2. Backend trên server, app build local

Tạo file secrets không được commit:

```bash
cd /Users/dung/Desktop/agent-labs/boss_voice_lab_ios
cp Config/Secrets.xcconfig.example Config/Secrets.xcconfig
```

Điền hai URL HTTPS và cùng beta token đang cấu hình trên backend:

```xcconfig
REALTIME_BACKEND_URL = https:/$()/voice-realtime.example.com
PIPELINE_BACKEND_URL = https:/$()/voice-pipeline.example.com
BETA_API_TOKEN = replace-with-random-beta-token
```

Với Debug, cũng có thể đổi riêng hai URL từ màn hình Settings mà không rebuild. Scoped voice token của Custom Pipeline được backend mint sau khi app xác thực bằng beta token; WebSocket/WebRTC gửi scoped token trong header `Authorization`, không dùng `?token=`.

## 3. Backend trên server, app qua TestFlight

Release chỉ nhận URL từ build configuration, bỏ qua toàn bộ Debug override và từ chối HTTP. `Info-Release.plist` không có ATS exception.

Plan phát hành sau sẽ override thêm:

```xcconfig
APP_BUNDLE_IDENTIFIER = com.company.bossvoicelab
APP_DEVELOPMENT_TEAM = COMPANY_TEAM_ID
REALTIME_BACKEND_URL = https:/$()/...
PIPELINE_BACKEND_URL = https:/$()/...
BETA_API_TOKEN = ...
```

Không commit `Config/Secrets.xcconfig`. Beta token nhúng trong app chỉ là lớp bảo vệ cho bản test nội bộ, không phải bí mật tuyệt đối trước người có thể phân tích binary. Installation ID dùng để cô lập lịch sử theo thiết bị/cài đặt; app không có users, roles hay login.

## Build và test

Liệt kê simulator hiện có bằng `xcrun simctl list devices available`, sau đó chạy:

```bash
xcodebuild test \
  -project BossVoiceLab.xcodeproj \
  -scheme BossVoiceLab \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGNING_ALLOWED=NO
```

Build Release không ký:

```bash
xcodebuild build \
  -project BossVoiceLab.xcodeproj \
  -scheme BossVoiceLab \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO
```

App luôn mở Engine Picker ở cold launch. Khi đổi engine hoặc app vào background, feature đang hoạt động đóng SSE, telemetry, WebSocket/WebRTC, recorder/playback và audio session trước khi kết thúc runtime. History/cache/backend URL của hai engine không dùng lẫn nhau.

## Lưu ý vận hành

- Health có thể mang headers nhưng backend không yêu cầu auth cho `/health` và `/healthz`.
- OpenAI telemetry dùng shared beta token + installation ID.
- Custom voice mint dùng shared beta token; voice handshake dùng scoped token + installation ID.
- Hai harness iOS cũ vẫn được giữ nguyên trong hai repo backend để đối chiếu.
- Voice smoke test thật cần provider keys ở backend và không nằm trong test suite mặc định.
