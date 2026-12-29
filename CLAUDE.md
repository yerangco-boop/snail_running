# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```bash
# Run on connected device / emulator
flutter run

# Run on specific platform
flutter run -d chrome        # Web
flutter run -d android
flutter run -d ios

# Build
flutter build apk            # Android APK
flutter build ios            # iOS (Mac required)

# Analyze / lint
flutter analyze
dart analyze lib test        # 한글 경로에서 flutter analyze가 크래시할 때는 이걸 사용

# Tests
flutter test
flutter test test/some_test.dart   # Single test file
```

## Architecture

### State management pattern
`AppSettings` is a plain mutable Dart object (no Provider/Riverpod/Bloc). It is created once in `_SnailRunningAppState` and passed down as a constructor argument. Mutations happen directly on the object; callers invoke the `onSettingsChanged` / `onChanged` VoidCallback to propagate changes upward so the root `setState` re-renders the MaterialApp theme.

### Screen structure
`MainScreen` uses `IndexedStack` with three tabs:
- **HomeScreen** — the workout screen (idle → countdown → running → paused state machine via `WorkoutState` enum). Contains the goal-setting bottom sheet (`_GoalSheet`) inline.
- **HistoryScreen** — lists past `WorkoutRecord`s from SQLite.
- **SettingsScreen** — BPM picker, pace input, theme preset grid, audio toggles.

### Theme system
`ThemePreset` (in `lib/models/theme_preset.dart`) holds color roles including `background`, `surface`, `accent`, `grey`, `runGradient`, plus `accentGradientStart`/`accentGradientEnd` and `cardGradient`/`cardBorder` (added 2026-07-13 for the dark-luxury redesign). The five built-in presets in `kThemePresets` are now **dark luxury gem-tone themes** (미드나잇 바이올렛/아크틱 블루/에메랄드 나이트/로즈 골드/앰버 프레스티지) — dark background + saturated jewel-tone cards + 2-color gradient accents (replaced the earlier light-background 코랄 선샤인 etc. set on 2026-07-13, per a Claude Design mockup). `AppSettings.preset` holds the active selection.

`ThemePreset` derives: `sheetBg`, `divider`, `onBackground` (text color for content sitting directly on `background`), `onSurface` (text color for content sitting on `surface` — **not** the same computed value as `onBackground` since the two can have very different luminance; conflating them was the root cause of several invisible-text bugs), `onBackgroundMuted` (translucent `onBackground`, used instead of the flat `grey` field wherever text sits directly on `background`), and `onRun`.

`MaterialApp`'s `ColorScheme.onSurface` (in `main.dart`) must be wired to `preset.onSurface`, not `preset.onBackground` — Flutter uses `ColorScheme.onSurface` as the default color for unstyled text/dialogs/TextFields, so getting this backwards makes anything using the Material default (dialog titles, `_settingCard` labels, TextField values) render invisible white-on-light-card text.

### Metronome & platform split
`MetronomeService` wraps a `ClickPlayer` selected by a conditional import:
- **Mobile/desktop** (`click_player_stub.dart`): uses `audioplayers` with `AudioFocus.none` and, on Android, `contentType: music` / `usageType: media` (routes through the normal media volume slider — using `sonification`/`assistanceSonification` instead routes to the separate system/accessibility sound volume, which is often muted independently and made the metronome silent on real devices even with media volume up and TTS working fine). On iOS: `AVAudioSession.ambient + mixWithOthers` so the metronome overlays music apps.
  - **채널 자동 전환 (2026-11-25)**: 플레이어를 두 개 둠 — 평소용(media)과 통화용(`usageType: alarm`). `MainActivity.kt`의 `snail_running/audio` 통로(`isInCall`, `AudioManager.mode` 조회)로 1초마다 통화 여부를 확인해 **통화 중에만** 통화용으로 울리고, 통화가 끝나면 평소용 플레이어를 새로 만들어 복귀. 알람 채널 하나로 항상 울리던 방식(11/3 기본값 변경)은 박자마다 음악이 같이 끊겨서 폐기. "통화 중에도 재생" 스위치가 꺼져 있으면 통화용 플레이어를 만들지 않음(통화 중 무음). 확인 항목은 `TEST_CHECKLIST.md`
- **Web** (`click_player_web.dart`): synthesises a 1500 Hz sine burst via Web Audio API through `dart:js`, bypassing the missing `OscillatorNode.start()` Dart binding.

The click sound asset is `assets/sounds/click.wav` (used only on native).

### TTS voice selection
Name-based male/female matching was abandoned (2026-07-11) — Android voice names don't reliably encode gender, so it silently never matched on real devices. `AppSettings.ttsVoiceName` now stores the exact voice name the user picked from a full list-with-preview picker in Settings (`null` = auto). `HomeScreen._applyTtsVoice()` matches `ttsVoiceName` exactly against `flutter_tts.getVoices`; if unset or no longer present, falls back to a voice with "google" in the name, then the first available Korean voice. Re-applied reactively via `didUpdateWidget` when `ttsVoiceName` changes.

Available voices are entirely dependent on the browser/OS — on desktop Chrome this project has seen anywhere from one voice (`Microsoft Heami`, robotic) to a better one (`Google 한국의`) depending on browser session state, with no code-level way to force a specific voice into existence if the platform doesn't expose it. Real devices (Android/iOS OS-level TTS) are expected to have more reliable multi-voice support.

### Distance tracking
Distance is measured from real GPS movement via `Geolocator.getPositionStream` (accuracy: high, `distanceFilter: 1`), accumulated in `HomeScreen._startGpsTracking()` **from raw (unsmoothed) coordinates** — an EMA-smoothed copy is kept separately purely for route-line/map-marker display, after an earlier attempt (2026-07-10) that fed the smoothed point into the distance calc itself turned out to systematically shorten distance on curved/looped courses (see git history on `_startGpsTracking` if this regresses). Readings with `accuracy` worse than `_gpsAccuracyThresholdMeters` (35m, loosened from 25m on 2026-07-11) are ignored; 3+ consecutive rejections log a `[GPS] 신호불량 N초 지속` line for diagnosis. Instantaneous speed over `_maxPlausibleSpeedKmh` (25km/h) is capped rather than discarded, and the reference point always advances (avoids the old "skip-and-chord" bug that cut corners on repeated-loop courses). The stream starts on workout start/resume and is cancelled on pause/stop. `AndroidManifest.xml` must declare `ACCESS_FINE_LOCATION`/`ACCESS_COARSE_LOCATION` — these were missing entirely until 2026-07-03, which silently broke all location features on real devices (web/desktop testing didn't surface it since the browser prompts separately).

**Background tracking (added 2026-08-10, v18) is the load-bearing part of distance accuracy** — not the accumulation algorithm. Until v17 the app ran with "while in use" location permission, so the OS cut the GPS/accelerometer streams the moment the screen turned off, losing whole stretches of the run (measured -7.9~-54.7%, worsening with run length). `_startGpsTracking` now requests `always` in the Android-required two-step order (whileInUse first, then escalate) and passes an `AndroidSettings` with `foregroundNotificationConfig` so the run is a foreground service; `wakelock_plus` additionally keeps the screen on by default. The `AndroidSettings` reference lives behind the `location_settings_factory.dart` conditional import so web builds don't pull in `geolocator_android`. **If distance under-measurement is ever reported again, first check the `[Perm]` log line says `always` and that a "러닝 기록 중" notification appeared — don't touch the accumulation math before ruling those out.**

Lap counting (`_checkLapCompletion`) counts a loop when the runner moves `_lapMinAwayMeters` (40m) from the start point and then returns within `_lapReturnRadiusMeters` (18m), with a 60-second minimum interval as hysteresis against double-counting. These numbers replaced 150m/80m on 2026-08-10: the real course is a ~240m loop, which as an equilateral-triangle approximation has 80m sides, so the *maximum* straight-line distance from the start vertex is 80.0m — the old `> 80m` test was mathematically unreachable and laps always read 0. A bearing-based "turnaround confirmation" gate existed briefly in v17 and was removed, since low-speed jogging makes GPS bearing too noisy and it suppressed real laps more than the 60s hysteresis suppresses false ones. The `[LAP]` log records current/max distance-from-start per check, so the max value tells you the course size if the thresholds need retuning again.

**현재 방식 (2026-09-14, v31)**: 위치 정확도가 나쁠 때(>20m, 직전 좌표 부정확, 콜백 간격 >5초)는 GPS 좌표 대신 `걸음 수 × 학습 보폭`(정밀 구간에서 학습, 150보 이상부터)으로 거리를 누적하고, 바퀴도 학습한 한 바퀴 거리(정밀 랩의 중앙값)를 채울 때마다 센다. 정밀 구간에서도 걸음×보폭×1.6+1.5m를 넘는 이동은 잘라낸다. 상세 경위는 `docs/history.md`의 v31 절.

### Data persistence
`DatabaseService` is a singleton wrapping `sqflite` (`snail_running.db`). All methods guard against web with `kIsWeb` checks (sqflite has no web support). Schema: single `workouts` table — `id, date, distance_km, duration_seconds, avg_pace_sec`.

### 기록 내보내기·가져오기 (2026-11-26, v38)
설정의 "기록 옮기기"에서 모든 러닝 기록을 JSON 파일 하나로 저장하고(안드로이드 기본 파일 저장 창을 `MainActivity.kt`의 `snail_running/files` 통로로 띄움, 위치는 사용자가 고름. `file_picker` 11.0.3은 넣자마자 APK 빌드가 실패해 쓰지 않음), 다른 앱·다른 폰에서 그 파일을 골라 이력에 추가함. 변환은 `lib/utils/workout_backup.dart`(DB의 `toMap`과 같은 모양, id 제외). 시작 시각과 운동 시간이 같은 기록은 중복으로 보고 건너뜀. 계기: 미리보기 앱(`.preview`)은 정식 앱과 저장소가 달라 그 사이 기록 6건이 미리보기 앱에만 남았음.

### 업데이트 알림 (2026-09-28, v36)
스토어 밖 APK 배포라 설치한 사람은 새 버전이 나온 걸 알 수 없어서 추가. `lib/services/update_checker.dart`가
앱 시작 시(`HomeScreen._offerUpdate`) GitHub `releases/latest`의 `tag_name`(예: `v36`)을 읽어 설치된
앱의 빌드 번호(versionCode)보다 크면 "새 버전이 있습니다" 다이얼로그를 띄우고, [업데이트]는
`releases/latest/download/app-release.apk`를 브라우저로 열어 다운로드시킴(설치는 사용자가 직접 탭).
**릴리스 태그는 반드시 pubspec versionCode와 같은 `vN` 규칙**이어야 비교가 맞음. 네트워크·파싱 실패는 조용히 무시,
웹·러닝 중·다른 다이얼로그가 떠 있으면 그 실행에서는 건너뜀. **v35 이하를 이미 설치한 사람에게는 알림이 안 뜸**
(기능이 v36부터 들어 있으므로) — 그분들은 QR로 한 번 직접 받아야 함.

### Map
**타일 서버 교체 (2026-09-28, v35)**: CARTO(`basemaps.cartocdn.com`)가 어떤 좌표·스타일·UA로 요청해도
2,049바이트짜리 "API KEY REQUIRED" 이미지만 돌려주게 됨(직접 curl로 확인) → 지도 배경이 워터마크/빈 화면.
OSM 공용 서버(`https://tile.openstreetmap.org/{z}/{x}/{y}.png`)로 교체. **OSM 공용 타일은 소규모·개인 사용
전제(이용정책)** — 플레이스토어 등 대규모 배포 시에는 키 기반 무료 티어(MapTiler/Stadia 등, 키는 `--dart-define`)로
옮길 것. 이전에 적었던 "월 500만 타일 무료"는 더 이상 유효하지 않음.

**출처 표시 (2026-09-20, v34 추가)**: OSM 데이터(ODbL) 표기가 이용 조건. 이력 상세 지도에는
`RichAttributionWidget`(ⓘ 버튼), 주행 화면에는 하단 여백에 `지도 © OpenStreetMap contributors` 한 줄.
주행 화면은 지도 위에 알파 0.9 그라디언트 오버레이가 덮여 있어 **FlutterMap children 안에 넣으면
가려짐** — 반드시 오버레이보다 위(Stack의 마지막 child)에 얹을 것.

**지도 배경이 안 보이고 경로선만 나오는 경우**: 경로선·마커는 저장된 좌표로 기기에서 그리는 반면 타일은
매번 인터넷에서 받아오고 `flutter_map`은 기본적으로 디스크 캐시를 하지 않는다. 원인은 두 가지:
①그 시점에 인터넷이 안 됨(데이터 꺼짐/약한 신호/절약 모드), ②**타일 서버가 막혔거나 키를 요구**함(v34까지의
CARTO가 이 경우 — 9/22 "인터넷 문제"라는 진단은 사실 이쪽이었을 가능성이 높음). 의심되면 타일 URL을 curl로 받아
크기·내용부터 확인할 것(실제 타일은 수 KB~수십 KB, 워터마크는 2KB). 기록 자체는 정상 저장됨.

OpenStreetMap via `flutter_map` + OSM standard tiles. No API key required. `MapController` lives in `HomeScreen` state. The current-location marker uses `_s.accent` with no glow/shadow (a heavy shadow made it look like a warning light on the light tiles — fixed 2026-07-03).

## Key design notes from SPEC_v2.md

- **No-stop principle**: timer and distance never auto-stop at goal. Only a user "stop" action terminates a workout.
- **TTS milestones**: announced at each whole km, at 50% of goal distance, and at goal distance.
- BPM range: 140–200 in steps of 10 (values: 140, 150, 160, 170, 180, 190, 200).
- Stretching YouTube link (post-workout, implemented): `김병곤 [부위] 스트레칭` keyword via `url_launcher`, triggered from the workout-summary dialog.

## 환경

- Flutter SDK 위치: `D:\src\flutter` (강의실 PC)
- **2026-10-02: `JUNG WON DESK1` PC에 Flutter 3.47.6(stable) 설치** — `C:\src\flutter`, 사용자 PATH 등록. 웹(Chrome)·`dart analyze` 가능(설치 시점 오류 0·경고 0),
  Android SDK·Visual Studio는 없음(APK는 CI로). **`flutter pub get`을 돌리면 자동 생성 파일 20여 개(GeneratedPluginRegistrant, ephemeral, local.properties, pubspec.lock 등)가
  이 PC 경로로 바뀜** — 의도한 변경이 아니면 커밋 전에 `git checkout -- .`로 되돌릴 것
- **노트북에는 Flutter 없음** — `flutter run`/`flutter build`/`dart analyze` 전부 불가. 코드 편집(Edit/Write)과 `git`만 가능. 2026-07-11~14에 GitHub Actions로 release APK 자동 빌드·배포가 갖춰진 뒤로는(아래 "GitHub Actions APK 자동 빌드·릴리스" 참고), **노트북에서 코드만 고쳐서 push하면 GitHub Release 페이지에서 서명된 APK를 받아 폰에 설치하는 흐름이 로컬 빌드 환경 없이도 가능**함 — 방학 중 배포 자체는 이 경로로 준비 완료. 다만 노트북에는 문법 오류를 미리 잡아줄 `dart analyze`/`flutter run -d chrome` 같은 즉석 확인 수단이 없어서, 오타/타입 오류가 있으면 push 후 5~6분 뒤 CI 빌드가 실패하고 나서야 알게 됨(2026-07-13 테마 커밋이 실제로 이렇게 검증 없이 커밋된 사례) — 되도록 변경을 작게 나누고, 여유가 있으면 노트북에 Flutter SDK만이라도 설치해 `flutter run -d chrome`으로 UI를 미리 확인하는 걸 권장(Android SDK/키스토어까지는 필요 없음, 로컬 APK 빌드/서명은 강의실 PC 전용으로 유지)
- 한글 경로 문제로 `flutter analyze` 크래시 발생 → `dart analyze` 사용 (노트북에는 해당 없음 — Dart 자체가 없음)
- **Android APK 빌드 환경 (강의실 PC, 2026-07-03 세팅 완료)**:
  - JDK 21: `D:\src\jdk-21.0.11+10`
  - Android SDK: `D:\src` (cmdline-tools, platform-tools, platforms 31/33/35/36, build-tools 35/36 설치됨)
  - `android/build.gradle.kts`에 서브프로젝트 compileSdk를 36으로 강제 통일하는 블록 있음 (일부 플러그인이 낮은 compileSdk로 고정돼 최신 androidx와 충돌하는 문제 방지)
  - **중요**: 프로젝트 경로에 한글이 섞여 있어 Dart AOT 스냅샷 생성이 실패함 (`gradle.properties`의 `android.overridePathCheck=true`로는 AGP 경로 검사만 우회되고, 이 문제는 못 막음). `flutter build apk`는 반드시 **영문 경로로 복사한 뒤**(예: `robocopy "<프로젝트>" "C:\build\snail_running" /MIR /XD ".git" ".dart_tool" "build"`) 그 복사본에서 실행할 것. 빌드 결과물만 원본 위치로 복사해오면 됨
  - 빌드 후 실기기 배포는 같은 와이파이의 LAN IP로 `python -m http.server`(또는 유사 서버) 띄워서 폰 브라우저로 다운로드하거나, 카톡은 `.apk` 확장자를 차단하므로 `.zip`으로 이름 바꿔 보내고 받은 쪽에서 다시 `.apk`로 이름 변경 후 설치
  - **release 빌드마다 `pubspec.yaml`의 `version: 1.0.0+N`에서 `+N`(versionCode) 1씩 증가시킬 것** (2026-07-06부터 적용). 패키지 ID가 안 바뀌고 서명 키가 로컬·CI 양쪽에서 동일(아래 참고)하므로 기존 설치 앱 위에 그냥 덮어설치 가능하며 데이터도 유지되는데, versionCode를 안 올리면 안드로이드가 "업데이트"로 명확히 인식하지 못하고 재설치처럼 동작함
  - **릴리스 서명 키스토어 (2026-07-11부터, 로컬↔GitHub Actions 공용)**: 로컬 빌드는 debug 키(기기/세션마다 달라짐), CI는 러너마다 새로 생기는 debug 키를 각각 쓰던 게 원인이 되어 "로컬에서 설치한 앱 위에 CI가 만든 APK를 업데이트로 못 얹는" 서명 불일치 충돌이 있었음 → 하나의 release 키스토어를 만들어 로컬·CI 둘 다 그걸로 서명하도록 통일.
    - **최초 1회, 강의실 PC에서 키스토어 생성** (키스토어 파일과 비밀번호는 절대 커밋 금지 — `.gitignore`에 `*.jks`/`key.properties` 등록됨):
      ```bash
      "D:\src\jdk-21.0.11+10\bin\keytool.exe" -genkeypair -v \
        -keystore "D:\src\snail_running_upload_keystore.jks" \
        -alias upload -keyalg RSA -keysize 2048 -validity 10000
      ```
      스토어 비밀번호/키 비밀번호를 직접 정해서 입력(같아도 무방), 이름 등 나머지 질문은 그냥 Enter로 넘겨도 됨. **이 파일과 비밀번호를 잃어버리면 이후 업데이트 배포가 영구히 불가능해지므로 별도 백업 필수.**
    - **로컬(강의실 PC) 빌드 설정**: 프로젝트 루트의 `android/key.properties` 파일을 새로 만들고(커밋 안 됨) 아래 내용 채울 것:
      ```properties
      storePassword=<스토어 비밀번호>
      keyPassword=<키 비밀번호>
      keyAlias=upload
      storeFile=D:/src/snail_running_upload_keystore.jks
      ```
      `android/app/build.gradle.kts`가 이 파일이 있으면 release 서명에 자동으로 사용하고, 없으면(예: 이 파일을 아직 안 만든 다른 PC) debug 키로 안전하게 폴백함.
    - **GitHub Secrets 등록**: 저장소 → **Settings** → **Secrets and variables** → **Actions** → **New repository secret**에서 4개 등록:
      - `ANDROID_KEYSTORE_BASE64` — 키스토어 파일을 base64로 인코딩한 문자열. 클립보드로 바로 복사하려면:
        ```powershell
        [Convert]::ToBase64String([IO.File]::ReadAllBytes("D:\src\snail_running_upload_keystore.jks")) | Set-Clipboard
        ```
        복사된 값을 그대로 Secret 값 칸에 붙여넣기
      - `ANDROID_KEYSTORE_PASSWORD` — 스토어 비밀번호
      - `ANDROID_KEY_PASSWORD` — 키 비밀번호
      - `ANDROID_KEY_ALIAS` — `upload`
    - `.github/workflows/release-apk.yml`이 빌드 시점에 이 Secrets로 키스토어를 복원하고 `android/key.properties`를 러너 임시로 생성해 서명 — 커밋되는 파일은 없음
    - **2026-07-14 키 교체**: 원래 키스토어 파일이 이 PC에서 사라져 있었고(로컬 `android/key.properties`도 애초에 없어 그동안 로컬 빌드는 debug 키로 폴백되고 있었음) CI의 `ANDROID_KEYSTORE_BASE64`도 손상되어(`KeytoolException: Tag number over 30 is not supported`) v14 빌드가 실패 → 위와 동일한 방법으로 새 키스토어를 재생성하고 로컬·CI 양쪽에 재등록함. **주의**: `android/key.properties`를 PowerShell로 새로 쓸 때 `Set-Content -Encoding utf8`/`Out-File`은 UTF-8 **BOM을 붙여서** 저장하는데, Java `Properties` 파서가 BOM을 못 걷어내 첫 번째 키(`storePassword`)를 못 읽는 문제가 있었음 — 반드시 `[System.IO.File]::WriteAllText(path, content, (New-Object System.Text.UTF8Encoding($false)))`처럼 BOM 없는 인코딩으로 쓸 것. 새 키로 서명된 APK는 기존에 debug 키로 설치된 앱과 서명이 달라 처음 한 번은 삭제 후 재설치 필요
  - **날씨 기능(OpenWeatherMap) API 키는 이 PC의 사용자 환경변수 `OPENWEATHER_API_KEY`에 저장됨** (하드코딩 금지, `--dart-define`으로 주입). 이 Bash 세션은 등록 시점 이후에 뜬 새 프로세스가 아니면 `$env:`로 못 읽으므로, 빌드 시 레지스트리에서 직접 읽어와야 함:
    ```bash
    OWM_KEY=$(powershell.exe -NoProfile -Command "[Environment]::GetEnvironmentVariable('OPENWEATHER_API_KEY','User')" | tr -d '\r\n')
    flutter build apk --release --dart-define=OPENWEATHER_API_KEY="$OWM_KEY"
    ```
    (`flutter run -d chrome`으로 UI만 확인할 때는 키 없이 실행해도 됨 — "날씨 정보 없음"으로 안전하게 표시됨)

## 작업 규칙

- 브라우저 자동 스크린샷 시도 금지. UI 확인은 사용자가 직접 localhost에서 수행
  - (UI 개편 기간 2026-10-02~11-25에 한해 내장 브라우저 캡처 예외가 있었으나, 폰 최종 확인과 main 병합으로 종료됨)
- 실패하는 명령어는 2회 이내 재시도 후 다른 방법 제안
- APK 빌드는 기능·디자인 완성 후 마지막 단계에서 수행
- 작업 완료 후 반드시 `git commit` + `git push`
- **버그 수정 전 반드시 근본 원인을 먼저 진단할 것** (증상만 보고 값을 임의로 바꾸지 말 것 — 예: "화면이 검게 보인다"면 색상값을 이것저것 바꿔보기 전에 실제 RGB/명도(luminance)를 계산해서 원인을 수치로 확인). 같은 문제를 2번 이상 고쳤는데도 재발하면, 추가로 값을 바꾸지 말고 사용자에게 "재발 중이며 별도 진단이 필요할 수 있다"고 알릴 것
- ⚠️ **GPS/랩/케이던스 로직은 이제 검증된 상태 — 다른 문제를 고칠 때 이 3개는 건드리지 말 것** (2026-08-12 v18/v19 실외 검증 근거, 상세는 `docs/history.md`)
- 작업을 시작하기 전에 완료 기준을 한 줄로 먼저 밝힐 것
- 큰 작업은 하나씩 확인할 수 있는 작은 단위로 나눠서 진행할 것
- 완료 보고에는 실제로 돌린 명령과 결과(통과 수, 오류 수 등)를 함께 적을 것

## 동기화 방법

- 어느 컴퓨터든 세션 시작 시 가장 먼저 `git status && git pull origin main` 실행할 것.
- 세션 종료 시 미완성 상태여도 반드시 commit + push할 것 (WIP 커밋 허용, 커밋 메시지에 "WIP:" 표시).
- pull 시 충돌이 나면, 특별한 이유가 없는 한 더 최근에 push된 쪽(원격)을 우선 적용할 것.

## 다음 작업 목록

완료된 항목은 `docs/history.md`로 옮겼음.

- [ ] 지역명이 시/군 단위까지만 나오고 동 단위(예: "충주시 목행동")가 잘 안 나오는 경우 있음 — 안드로이드 기본 Geocoder(`geocoding` 패키지) 데이터가 이 위치에 대해 그 정도까지만 갖고 있는 것으로 보임. 카카오/네이버 로컬 API로 교체하면 더 정확할 수 있으나, **2026-07-08 기준 사용자가 "실사용해보고 필요하면 그때 바꾸자"고 보류 결정** — 먼저 바꾸자고 제안하지 말 것
- [ ] GitHub Pages 주소에서 웹 빌드 동작 테스트
- [ ] 메트로놈 `usageType`/`contentType` 변경 — 2026-07-11 커밋 메시지에 "과거 실기기 무음 버그의 근본 원인 수정을 되돌리는 것이라 사용자 확인 후 보류"라고만 기록되어 있고 원래 요청 내용 상세는 없음. **2026-09-07 v29에서 `metronomeDuringCall` 스위치로 해결됨** (아래 v29 항목 참고)
- [ ] **활동 종류 선택 (슬로우 조깅 / 러닝 / 걷기) — 2026-09-07 사용자 승인, "v29를 다음에 수정할 때 함께 진행" 으로 보류.** 기본값은 슬로우 조깅 유지.
  - 배경: "슬로우 조깅 말고 일반 러닝·산책·도보운동에서도 모든 측정이 정상이면 좋겠다"는 요청. 코드를 훑어 확인한 결과 **대부분의 측정은 활동 종류를 안 탐** — 시간·거리(GPS)·걸음수·케이던스·바퀴·경로·페이스 모두 정상. v28의 저정밀 속도 상한도 "최근 실측 속도 × 1.5" 방식이라 걷기 속도에 자동으로 맞춰짐. **손봐야 할 곳은 아래 2개뿐임**
  - **(1) 칼로리 MET 구간표** — `_metForPace`가 슬로우 조깅 기준으로 상향돼 있어(2026-08-12 v20) 걷기에서 크게 과다. 같은 페이스라도 조깅은 상하 운동이 커서 MET가 높은데 앱은 페이스만 보고 판단함. 검산값:

    | 활동 | 페이스 | 앱 MET | 실제 MET | 오차 |
    |---|---|---|---|---|
    | 러닝~슬로우 조깅 | 5~11분 | 6.2~10.0 | 6.0~11.5 | ±13% 이내 (문제 없음) |
    | 빠르게 걷기 | 10분 | 7.5 | 5.0 | **+50%** |
    | 보통 걷기 | 12분 | 6.2 | 3.5 | **+77%** |
    | 산책 | 15분 | 5.0 | 3.0 | **+67%** |

  - **(2) 케이던스 필터 통과대역** — 빠른 필터가 3Hz(`_stepFastAlpha=0.2738`)라 통과대역이 0.5~3.0Hz = **30~180spm**. 슬로우 조깅(150~175spm)은 여유가 있으나 **190~200spm대 전력 질주는 감쇠되어 걸음이 덜 잡힐 수 있음**(필터 설계상 추정, 실측 미확인). 러닝 모드에서는 4Hz(240spm)까지 확장 검토
  - 그 외: 걷기 모드에서는 BPM 권장 카드를 숨기는 게 자연스러움(표준 보폭표가 7~15분/km만 정의됨). 오래 서 있으면 GPS 잡음이 거리로 조금씩 쌓이는 문제는 활동 종류와 무관한 별개 사안

## 수익 방식 (2026-12-07 사용자 확정)

- **앱은 무료로 배포하고, 이력을 확인할 때 광고를 보여 준다.** 앱 자체를 돈 받고 파는(유료 다운로드) 계획은 없고, 사용자가 생각한 적도 없음
- 러닝 중(카운트다운·주행·일시정지)에는 광고를 넣지 않는다
- 12/7에 Claude가 예전 메모의 "유료 판매 계획"을 "앱 자체 유료"로 넘겨짚어 검토 문서에 "지금 계획"이라고 썼다가 사용자에게 지적받음. **수익·가격 이야기를 할 때는 이 절을 기준으로 하고, 적혀 있지 않은 것은 사용자에게 물을 것**
- 프리미엄 1회 구매·동호회 기능·기관 판매 등은 검토만 한 것이고 정해진 것이 아님 (검토 문서: 구글 드라이브 `달팽이앱\벤치마킹_일본_슬로우조깅앱`)

## 플레이스토어 출시 로드맵 — 보류

`docs/store_launch_roadmap.md`로 옮겼음. **보류 상태 — 먼저 착수를 제안하지 말 것.** 사용자가 출시 작업을 꺼낼 때 그 문서부터 볼 것.

## UI 개편 최신 결정 (2026-10-05~07) — 아래 10/02 기준과 충돌하면 **이 절이 우선**

상세 경위·참조 ID는 Claude 메모(`project_ui_redesign_decisions.md`)와 저장소 밖 폴더
`Documents\달팽이_디자인_이미지`(`목록_읽어주세요.md`)에 있음. **현재 상태: 구현 완료 — 2026-11-25 사용자 폰 확인 후 main 병합(v37). 테스트용 미리보기 앱(`.preview`)은 `ui-redesign` 브랜치에 push할 때만 빌드됨.**
10/21 도미체크 발표는 끝나 보류 해제(2026-10-26). 유료 결제가 드는 이미지 작업은 사용자가 시작을 승인할 때까지 대기. 색·토큰 설계안은 `docs/design_tokens.md`.

### 범위
- **순수 시각 변경만.** 성취 화면, 정지 길게 누르기, 풍향 추가, 주행 화면 일출·일몰 자동 전환은 이번에서 제외
- 지도 타일 교체는 나중. 이번엔 경로선·마커·오버레이 디자인만
- **라이트/다크 구분 없이 하나의 룩, 기본은 밝음.** (10/02의 "폰 다크모드 따름 + 주행 자동 전환" 대체)
- 10/02 기준 중 아래도 대체됨: "기본 색 체계 + 포인트 색 2~3종" 구조, 성취 화면, 박자/걸음 용어 통일, 정지 길게 누르기
- 대비·버튼 크기·글자 크기 수치 기준(7:1 / 4.5:1, 56·48px 등)과 Pretendard, 색은 테마 파일 한 곳에서만 정의하는 원칙은 유지

### 기준 디자인과 달팽이
- 기준은 **1번 시안**(크림 배경, 코랄 주황, 후드 입은 3D 달팽이). 레이아웃·문구·색은 그대로 두고 입체감만 더함. 유리형·도자기형·강한 입체는 기준이 아님
- 달팽이는 **분홍빛 코랄 껍질 + 주황 후드(흰 나선 로고) + 주황 운동화**로 고정. 매끈·통통하되 날렵하게 — 두껍고 거칠고 무겁게 만들지 말 것
- 시안에 있는 알림 벨, 연속 카드, 음악 버튼, 코칭 말풍선, 기록/코스/더보기 탭 등은 디자인 단계에서는 보여 주되, 실제 구현 범위는 구현 때 결정(이전 결정: 실제 앱 항목인 홈·이력·설정 탭과 날씨 줄만 반영)

### 질감 (클레이)
- 점토(클레이) 질감은 **달팽이 + 지도 경로선(굵은 점토 줄) + 시작/일시정지/정지/재생 버튼에만**. 은은한 매트 마감만
- 카드·배경·탭바·글자는 매끈한 평면 + 은은한 그림자. **주행 중 숫자는 평면 고대비**, 운동 완료 화면 숫자만 점토 허용
- 사용자 현재 의견은 "부분 점토". "부분 vs 전체 점토" 비교 이미지는 10/21 이후 제작 예정

### 이미지 제작 규칙
- 이미지에 **한글·영어 글자 금지**(라벨 자리는 빈 알약/회색 막대). **큰 숫자는 허용.** 글자는 앱에서 코드로 넣음
- 응원 동작: 음악 없이 달팽이만의 동작. 유사 동작은 한 번만 쓰고 나머지는 독자 동작. 삐끼삐끼 등 특정 유행 안무·음악 사용 금지
- 실패(목표 미달성) 동작: 울고 뒤돌아 멀어지다 마지막에 "내일 또" 손 흔들기. 압박감 없는 톤인지 재논의 필요
- 스튜디오 캐릭터·경쟁 앱 모방 금지, 이미지 생성물 라이선스 확인 (플레이스토어에 올려 **광고로 수익**을 낼 계획이라 상업적 이용이 가능해야 함 — 앱을 돈 받고 파는 계획이 아님, 아래 "수익 방식" 참고)
- 이미지 도구: Canva(한도 11/1 복구) 또는 Higgsfield(3일 무료 체험 100크레딧, 3일 뒤 $49 자동결제 → 끝나면 자동 갱신 해지). 비용 드는 도구는 사용 전 고지·승인

### 홈·지도·날씨
- 홈: 시작 전엔 지도 없음, 시작(3·2·1) 후 지도 — 현재 구조 유지
- 날씨: 큰 글씨 + 3D 이모티콘(Fluent Emoji 3D, MIT) + 라벨(기온/습도/강수/풍속, 아이콘 의미에 맞게)
- 지도: 현재 OSM 타일에 채도↓ 필터 + 흰 덮개로 1차, 벡터 지도 이전(OpenFreeMap Positron 등)은 출시 전 별도 검토. 푸릇푸릇한 초록 지도·나무 일러스트는 참고안일 뿐 **적용 여부 미확정**

### 코랄 색과 글자 대비 (미확정)
- 시안 코랄 #F57A51은 흰/크림 위 2.5~2.7:1이라 글자에 부족. #C2410C는 사용자가 너무 어둡다고 함
- 제안: 면은 #F57A51, 큰 글자·아이콘은 약간 진한 주황, 작은 글자는 검정 또는 진한 주황 (색 실측 단계에서 확정)

### 구현 때 주의
- 텍스트 겹침 방지: 글자 영역 여유, 최대 줄 수·말줄임, 시스템 글자 크기 1.3~2배, 긴 지역명, 숫자 자릿수 변화 점검. 글자가 올라가는 면은 매끈하게
- 순서: 시안 확정 → 색 실측·대비 계산 → 디자인 토큰 → **별도 브랜치**에서 홈·주행부터 구현 → 사용자 폰 확인 후에만 main 병합
- 후속 아이디어(이번 범위 밖): 목표 거리 진행에 따라 달팽이가 완성되고 달성 시 응원 동작, 미달성 시 실패 동작

### 2026-11-02 확정 (위 "점토 부분 적용" 결정을 확대함 — 충돌하면 이 항목이 우선)
- **C안(06 점토 시안 방향)**: 점토 판처럼 부푼 카드·칩·탭바(미세 알갱이+주름 질감), 홈 큰 숫자·팝업 제목은 도톰한 엠보스. **주행 중 큰 숫자는 가독성 때문에 거의 평면 검정 유지**. 한글 글자엔 강한 입체 그림자 금지(번짐).
- **움직이는 달팽이 3종**(힉스필드 Wan 2.7 영상 → 투명 프레임 → 애니메이션 WebP): 같이 달리는(왼쪽을 향함, 무한 반복) / 목표 달성 응원(1회) / 미달성 아쉬워함(1회, 눈물→눈 닦음→돌아섬→돌아보며 손 흔들기). 소재는 `assets/snail/`(메타: `meta.json`에 프레임 수·몸통 비율 — 화면에서 달팽이 크기를 맞출 때 `avgBodyHeightRatio`로 보정). 버튼 4종·질감 타일은 `assets/ui/`.
- **지도는 A안**: 기존 OSM 지도를 채도↓·크림 덮개로 톤다운하고 **코드로** 점토 느낌 경로선(그림자→어두운 가장자리→코랄 본체→흰 하이라이트)과 핀·km 표시·깃발을 그림. 점토로 빚은 지도 이미지는 스타일 참고용.
- 모델이 좌우 방향 지시를 못 지키므로 이미지는 방향을 확인하고 어긋나면 **좌우 반전**으로 맞춤(왼쪽을 보고 껍질이 오른쪽이 기준).
- 원본 이미지·영상·시안 HTML은 저장소 밖(`Documents\달팽이_디자인_이미지`, 구글 드라이브 `달팽이앱`). 앱 적용 계획은 `docs/ui_apply_plan.md`, 디자인 정리는 `docs/design_asset_plan.md`.
- 힉스필드: 2026-12-01 해지 대신 **월 $1 유지 요금제(25크레딧/월)** 로 바꾸기로 사용자가 결정. 해지 알림은 하지 말 것. 쓸 때는 비용을 먼저 말하고 승인받을 것.

### 한 건만 저장 (2026-12-02, v43)
이력 상세 화면 위쪽 "파일로 저장" 버튼으로 그 러닝 한 건만 같은 모양의 파일로 저장(`singleWorkoutFileName`, 예: `달팽이러닝_기록_20261202_1923.json`). 계기: 분석용으로 보낼 때마다 전체(73건, 2.9MB)가 들어가 사용자가 "그럴 필요가 있나"라고 함. 설정의 전체 내보내기는 폰을 바꿀 때 쓰는 용도로 그대로 둠.
**사용자가 기록 파일을 넣는 곳(2026-12-02 결정)**: 구글 드라이브 `달팽이앱\러닝기록` — 이 PC에서는 `G:\내 드라이브\달팽이앱\러닝기록`으로 바로 읽힘(폴더 전체를 훑는 find는 매우 느리니 경로를 직접 열 것). 같은 `달팽이앱` 폴더에 서명 키와 비밀번호 파일이 있으니 폴더 공유 금지.

## 이력 고도 그래프 (2026-11-15 작성, **2026-11-26 v37에 병합** — 폰 확인 없이 배포, 사용자 본인만 쓰는 단계라 승인)
- 사용자 요청: 이력 상세에서 달린 경로의 고도를 그래프와 수치로 확인. "일단 저장해 두고 나중에 다른 내용과 함께 업데이트"
- `ui-redesign`(11/03)에서 갈라짐. 병합 시 `.github/workflows/check-altitude.yml`(이 브랜치 전용 검사)은 지워도 됨
- 고도 원본: 러닝 중 GPS `Position.altitude`를 경로 좌표와 같은 순서로 저장(`routeAltitudes`, DB v10 `route_alt_json`). 0.0(고도 없음)은 null
- 표시: 이력 상세 '고도' 카드 — 오르막·내리막·고도차 + 거리별 높이 그래프. **출발점 = 0m 상대 높이**(안드로이드 GPS 고도는 타원체 기준이라 해발보다 20~30m 높음)
- 계산(`lib/utils/elevation_profile.dart`): 11점 이동평균, 3m 미만 방향 전환 무시, 그래프 세로 최소 10m. **세 값 모두 임의로 정한 값 — 사용자 확인 필요**
- 한계: GPS 고도 오차가 천천히 흘러가면 평지(옥상 트랙)에서도 오르막이 잡힐 수 있음. 정확도를 올리려면 기압계(sensors_plus 6.x 이상 필요 → 가속도계 코드 영향 검토 필요) 또는 지형 고도 API 검토
- 이전 기록에는 고도가 없어 안내 문구만 표시. 실제 폰 실측 검증 전

## 기압계 고도 시험 (2026-11-26, **v39로 정식 앱에 포함** — 사용자가 "혼자 쓰는 단계라 미리보기와 구별할 필요 없다"고 결정. 폰 실측 확인 전)
- 계기: 11/26 원본 고도 1,818개를 보니 평평한 운동장에서 GPS 고도가 108 → 112 → 114 → 115m로 계단식으로 흘러감(정밀 구간에서도). 다듬는 계산으로는 못 고침
- 방식: `MainActivity.kt`의 `snail_running/pressure` 통로로 안드로이드 기압 센서(hPa)를 직접 읽음. sensors_plus는 올리지 않음(걸음 측정 코드 보호). `lib/services/barometer.dart`가 지수평균(계수 0.1) 후 러닝 시작 시점 기압을 기준으로 상대 높이 계산
- 저장: 경로 점마다 `routeBaroHeights`(DB v11 `route_baro_json`), GPS 고도(`routeAltitudes`)도 그대로 함께 저장 → 내보내기 파일로 둘을 비교
- 표시: 기압계 값이 있으면 고도 카드를 그것으로 그림(이동평균 5점, 오르내림 1.5m 이상). **0.1·5점·1.5m 모두 임의로 정한 시험값**
- **12/2 첫 실측(v42)**: 1,164개 점 전부 값이 들어옴, 튐 없음, 마지막 언덕 +9.7m(GPS +8.2m). 다만 평평한 운동장 27분 동안 -1.5m로 천천히 흘러가 화면에 "내리막 -2m"로 보임 → 사용자가 "내려간 적 없다"고 지적
- **v44 흘러감 보정**(`removeDriftAtStart`, 표시할 때만 적용·저장값은 그대로): 출발 자리(반경 8m)를 다시 지날 때마다 높이가 출발 때와 같아지도록 그 사이에서 고르게 뺌. 12/2 기록으로 계산하면 운동장 -0.3~+0.5m, 끝 +9.0m. 출발 자리로 돌아오지 않는 코스에서는 보정 없음. 반경 8m·최소 30점 간격은 임의로 정한 값
- **12/22 고도 그래프 수정 (`lap-and-dance` 브랜치, 배포 전)**: 제주에서는 7층 집에서 시작 버튼을 누르고 11층 옥상(삼각형 코스)을 돈 뒤 7층으로 내려와 정지함. 기압계는 +12m를 정확히 쟀으나, 첫 위치가 폰에 남아 있던 지난번 위치(4일 모두 GPS 고도 145.7m)라 흘러감 보정이 옥상의 +12m를 날씨로 보고 빼서 V자 그래프·오르내림 20m대가 나왔음. **사용자 결정(가): 시작 버튼을 누른 곳 = 0m, 층 이동도 그대로 보여 줌.** 수정: ①직전 기준점보다 3m 넘게 벌어진 통과는 기준점으로 안 씀(`maxJumpM`, 임의 값) ②기압계 그래프는 첫 점으로 다시 맞추지 않고 양 끝은 덜 다듬음(`relativeToRunStart`). 기록으로 다시 계산: 12/22 오르막·내리막 23.4/21.1 → 12.5/12.5, 12/19 20.7/24.4 → 12.9/13.0, 12/2~12/4 언덕 기록은 거의 그대로(±0.3m). **남은 것**: 옥상 바람으로 보이는 2~3m 순간 하강(12/20) 때문에 합계가 부풀 수 있음 — 별도 검토
- 확인할 것: 운동장에서 평평하게 나오는지, 계단·언덕이 구분되는지, 화면이 꺼져도 값이 들어오는지, 30분 동안 날씨로 흘러가는 양

## 테두리 달리기 (2026-12-01, v40 — 폰 확인 전)
- 사용자 요청: 주행 화면 가운데의 작은 달팽이 대신, 달팽이가 화면 테두리를 목표거리만큼 실제로 달리게. 시안 v1~v5(`docs/captures/테두리달리기_*`)로 하나씩 확정함
- 확정 내용: **시계 반대 방향**, **한 바퀴 = 목표 전체**(시간 목표면 달린 시간 기준), **아래쪽 가운데에서 출발·도착**(깃발 바로 왼쪽이 가슴줄), 가는 방향을 보도록 **옆모습 달리기 그림을 길을 따라 돌려 씀**(위쪽 면에서는 거꾸로, 좌우 면에서는 옆으로 누움 — 사용자가 시안을 보고 선택), 목표를 넘기면 **가슴줄 앞에서 제자리 달리기**
- 큰 장면: 시작 직후 달팽이가 가운데에서 크게 튀어나왔다가 출발 자리로(`StartPopScene`, 터치 안 막음). 목표 달성 후 정지하면 크게 달려와 가슴줄을 끊고 크게 춤(`FinishScene`, 누르면 건너뜀) → 기존 결과 팝업. **목표 전 정지는 큰 장면 없이 바로 팝업**
- **v47 도착 뒤 춤 교체**: 사용자가 "춤은 안 추고 손만 들고 뛰기만 한다, 궁둥이 흔드는 듯한 익살스러운 춤이면 좋겠다"고 해 춤도 힉스필드 영상으로 새로 만듦(`assets/snail/snail_finish_dance.webp`, 75장·5초) — 도착 영상의 마지막 장에서 그대로 이어져 뒤돌아 엉덩이를 흔들고 다시 정면으로 두 팔 번쩍. 기둥·끊어진 줄이 그대로 있어 겹침 없이 바로 바뀜. 예전 응원 그림(`snail_cheer.webp`)은 도착 장면에서는 안 씀. 힉스필드 7.5크레딧. 도착 장면 전체는 5초+5초(누르면 건너뜀). **폰 확인 전**
- **v46 도착 장면 교체**: 사용자가 코드로 그린 도착 장면을 "너무 이상하다"고 해 힉스필드 영상으로 새로 만듦 — 옆에서 달려 들어옴 → 정면으로 돌아 가슴줄을 끊음 → 두 팔 번쩍(`assets/snail/snail_finish.webp`, 75장·5초, 배경을 앱 배경색 #FCF9F3에 맞춘 불투명 그림) → 기존 춤 그림으로 0.35초 겹쳐 넘어감. 춤 그림은 영상 마지막 장의 달팽이 자리·크기에 맞춤(`meta.json`의 finish 값). 힉스필드 9.5크레딧 사용(그림 2장 + Wan 2.7 영상 1개). 원본은 `Documents\달팽이_디자인_이미지\영상시험\도착`. **"도착!"이 뜨는 때(2.9초), 겹침 0.35초, 영상 세로 한도(화면의 62%)는 임의로 정한 값. 폰 확인 전**
- **v45 조정**: 사용자가 "너무 작다, 숫자·글자 위로 떠서 다니면 좋겠다"고 해 시안 v6에서 "많이 크게"를 고름 → 몸 높이 120(모든 화면 폭), 달팽이 중심선을 화면 가장자리에서 64 안쪽으로(`snailLine`), 모퉁이 반지름 16, 출발·멈춤 거리 80·80(가로 320 화면에서 아래쪽 면에 설 수 있는 한계). 달팽이는 안쪽 내용 위에 그려지고 터치는 막지 않음. 길 띠·깃발·가슴줄은 그대로
- **v42 조정**: 시간 목표에서 서 있어도 달팽이가 혼자 가던 것 수정 — 시간 목표는 거리가 늘고 있던 시간만 세어(`lib/utils/moving_clock.dart`, 마지막으로 거리가 는 뒤 5초까지는 움직이는 중으로 봄 — 임의로 정한 값) 달팽이를 움직임(`_snailProgress`). 목표 달성 판정(`_goalProgress`)은 그대로 실제 시간 기준이고, 달성하면 달팽이는 가슴줄 앞으로 감
- **v41 조정**: 폰에서 "뚝뚝 끊기며 이동한다, 너무 작다"는 의견 → 진행률이 바뀔 때 1.1초에 걸쳐 이어서 움직이게 하고(`BorderTrack.glide`), 달팽이 몸 높이를 38 → 58(좁은 화면 50)로 키움. 길 폭은 46(좁은 화면 38)
- 코드: `lib/widgets/run/border_path.dart`(길 위 위치·각도 계산), `border_track.dart`(길·깃발·가슴줄·달팽이), `run_scenes.dart`(큰 장면). 주행 화면 내용은 길 폭+여백 8만큼 안으로 들어가고, 가운데 숫자 묶음은 `FittedBox`로 줄어듦. 지도 출처 글은 버튼 아래로 옮김
- 새 그림은 만들지 않음(지금 있는 홈·달리기·응원 그림을 키워 씀). **장면 길이(1.9초 / 1.5초+3.2초), "도착!"·"목표 달성!"·"목표 달성! 계속 달리는 중" 문구, 길 색·폭, 깃발·가슴줄 모양은 임의로 정한 값**

## 측정 수정 병합 (2026-12-01, v41 — `measurement-fix` 브랜치를 합침, 폰 확인 전)
- 계기: v40 확인 중 "걷지도 달리지도 않는데 거리가 늘어난다"는 신고. 원인은 걸음이 없을 때(`_stepsAlive` 거짓) 걸음 기반 계산도, 걸음 수 상한도 적용되지 않아 GPS 흔들림(1m 이상 움직였다고 올 때마다)이 그대로 거리로 더해진 것
- 이 문제의 수정은 10/27 `measurement-fix` 브랜치에 이미 있었으나 합쳐지지 않은 채였음(사용자가 "디자인 업데이트와 한 번에 받겠다"고 했던 것). 이번에 합침
- 들어온 것: **제자리 필터**(가속도계는 살아 있는데 걸음이 10초 넘게 없으면 거리 미반영, 로그 `[GPS] 제자리(걸음 없음)`), **보폭 모델 저장**(`stride_model.dart`, 케이던스별 보폭을 러닝 사이에 기억해 시작부터 걸음 기반 거리 가능), **한 바퀴 거리 저장**(`lap_memory.dart`, 같은 출발점이면 지난 러닝의 한 바퀴 거리를 씨앗으로), **GPS 튐 제외**(`measurement_filters.dart`)
- **v48 코스 밖에서는 바퀴를 세지 않음 (2026-12-04, 폰 확인 전)**: 12/3 낮 기록(코스를 떠나 차로 3km 이동)에서 바퀴가 12개 세어짐 — 위치가 부정확할 때 쓰는 "한 바퀴 거리마다 한 바퀴"(`_checkDistanceLap`)가 코스 안인지를 보지 않았기 때문. 사용자가 "그렇게 자동으로 세면 안 된다"고 지적, "코스 안에 있을 때만"으로 결정. 출발점에서 `한 바퀴 거리 ÷ 2`보다(위치 오차를 빼고도) 멀면 코스 밖(`canBeOnLapCourse` — 닫힌 길에서는 반 바퀴 길이보다 멀어질 수 없다는 계산, 임의 값 아님). 코스 밖에서 간 거리는 바퀴 거리에 넣지 않고(`_lastLapDistanceKm`을 계속 당김), 돌아오면 그때부터 다시 잼. 로그 `[LAP] 코스 벗어남` / `코스로 돌아옴`. **남는 약점**: 코스 근처에서 돌지 않고 왔다 갔다 해도 위치가 흐리면 셀 수 있음. 위치가 정확할 때도 코스 밖을 다녀오면 그 직후의 출발점 통과는 거리 미달로 세지 않을 수 있음
- **v49 탈것을 타는 동안에는 거리·바퀴를 세지 않음 (2026-12-07, 폰 확인 전)**: 12/5(기차 61km)·12/6(기차 80km+택시 5km) 기록에서 거리가 2.1km·3.1km 들어감. 원인은 걸음이 잡히면(입석으로 서서 움직임) 그 뒤 10초 동안 GPS 이동을 `걸음 수×보폭×1.6 + 1.5m`까지 매 콜백 인정하는 규칙 — 운동장에서는 GPS 튐을 자르는 한도지만 기차에서는 한도가 그대로 거리로 들어감(수치는 코드와 기록으로 계산한 것, 로그로 확인한 것은 아님). 사용자가 "기차·택시에서는 거리가 늘면 안 된다, 고쳐 줘"라고 함. `VehicleDetector`(`measurement_filters.dart`): 정확한 좌표(≤20m)만으로 최근 6~12초의 직선 속도를 보고 시속 25km 초과가 3번 이어지면 탈것, 15km 미만이 3번 이어지면 내림, 판정을 90초 못 내면 내린 것으로 봄. 탈것 중에는 튐 필터·위치 바퀴 판정을 건너뛰고 거리·바퀴 거리 기준을 그대로 둔 채 기준점만 따라감(경로선은 계속 그림). 시작·재개 때 초기화. **6~12초·15km·3번·90초는 임의로 정한 값**(25km는 기존 `_maxPlausibleSpeedKmh`와 같음). **남는 약점**: 정확도가 계속 20m를 넘는 차 안에서는 감지 못 함, 출발·재출발 직후 10여 초와 시속 25km 아래로 서행하는 동안은 예전처럼 쌓일 수 있음, 걸음 수 자체는 탈것 안에서도 계속 세어짐, 90초 넘는 터널에서는 판정이 풀림. 별도 검사(code-checker)에서 나온 4건(내린 뒤 멈춤·재개 시 초기화·느린 택시 미감지·빠른 달리기 오감지)을 반영함
- **바퀴: 출발점 통과는 항상 1바퀴 + 한 바퀴 거리는 비슷한 바퀴 2개 이상일 때만 학습 (2026-12-21, `lap-and-dance` 브랜치 — 아직 main 미병합·배포 전)**: 12/15 제주에서 코스 밖(581m)에 다녀온 1,384m 바퀴가 한 바퀴 거리로 학습·저장되어, 12/15~12/19 동안 240m마다 지나간 출발점 통과가 "학습 거리 60% 미달"로 버려짐(경로 재계산 기준 실제 통과 7·10회 → 기록 2·4바퀴, 12/15 둘째 바퀴 831m = 1,384×0.6). **사용자 원칙: "어디서든 출발한 지점에 도착하면 1바퀴"**(12/20). 수정(사용자 선택 "다"): ①60% 규칙은 직전 바퀴 이후 위치가 부정확했던 구간(`_lapIntervalHadUnreliableGps`)에만 적용, ②`consistentLapMeters` — ±20% 안의 바퀴가 2개 이상일 때 그 중앙값만 한 바퀴 거리·저장값으로 씀. ±20%·2개는 임의로 정한 값. **남는 약점**: 출발 직후 출발점 근처에서 GPS가 흔들리면 짧은 가짜 바퀴가 생길 수 있음(60초 간격 규칙만 막음). 12/16은 13분 동안 정확한 위치가 11개뿐이라 원인 미확인(로그 필요)
- **층 이동 뒤 바퀴 기준점 다시 잡기 (2026-12-29, `lap-and-dance` 브랜치 — 배포 전)**: 12/22·12/28 기록에서 바퀴가 12·15개(실제 약 10개, 한 바퀴 91~183m로 찍힘). 원인: 바퀴 기준점이 7층 집 안(삼각형 옥상 코스 한가운데 아래)에서 잡혀, 옥상을 한 바퀴 도는 동안 32m 접근 범위에 여러 번 들어옴. 수정: 첫 바퀴 전·기준점 근처(40m 안)에서 기압계 높이가 2.5m 이상 바뀌면 10초 뒤 정확한 측위(≤20m)로 기준점을 다시 잡음. 기록 시뮬레이션: 12/22 17→10, 12/28 15→10, 12/19 12→10, 7월~12/15 기록은 바뀌지 않음. 2.5m·10초는 임의로 정한 값. 확인 항목은 `TEST_CHECKLIST.md`
- **도착 춤 교체 진행 중 (2026-12-21)**: 사용자가 "엉덩이를 옆으로 흔드는 우스운 춤"을 원함(지금은 위아래로만 움직임). 시안 4개 중 **1번 실룩실룩 좌우**(다리 고정, 엉덩이만 좌·우, 끝에 빠르게) 선택, 힉스필드로 제작 승인. Wan 2.7 영상 1개 생성(7.5크레딧, job `000e227c-f8de-4e7d-8c6e-f3cb5b25040f`, 시작·끝 장면 = 도착 영상 마지막 장 `docs/captures/춤_시작장면_정사각.png`). 사용자 확인 후 `snail_finish_dance.webp`(75장·15fps·480×465, 배경 #FCF9F3)로 바꿔 넣을 것. 특정 만화 캐릭터 춤은 따라 하지 않음
  - 12/22 사용자 평가(1차 영상): ①껍질이 엉덩이를 가림 ②엉덩이만 흔들어 기쁨이 안 느껴짐 ③너무 빠름. 원인: 정면 장면에서 시작해 모델이 뒷모습을 지어냄(껍질을 등 가운데에 크게), 지시문에 팔·표정 없음, "빠르게" 지시
  - **2차**: 시안 **3번 통통 실룩**(뛸 때마다 엉덩이가 번갈아 옆으로) + 두 팔 흔들기 + 어깨 너머로 돌아보며 웃기 + 정면 두 팔 번쩍. 빠르기 1초에 좌우 1번 왕복. **Wan 3.0**(생각 기능 켬, 7.5크레딧) job `1eaad6ae-1815-416a-b63a-465e669d6fe0`. 시작 장면 = 지금 춤 28번째 장(뒷모습, 껍질 옆·엉덩이 보임, `docs/captures/춤_시작장면_뒷모습.png`), 끝 장면 = 도착 영상 마지막 장. 앱에서는 지금 춤 0~28장(뒤돌기) 뒤에 이어 붙일 계획. 힉스필드 잔액 7.26(영상 1개 7.5라 추가 생성 불가, 월 충전 전까지)
  - **12/22~29 코드 시안(크레딧 0)**: 사용자가 "앱에 있는 뒷모습 그대로 엉덩이만 흔들라"고 함 → ①조각 3개로 잘라 움직임: 이음매가 깨짐(사용자 지적) ②한 장을 부드럽게 휘기: 깨짐은 없으나 사용자 평가 "사진이 이그러져 보이는 동영상, 실제처럼 자연스러워야 함" → **코드로 휘는 방식은 폐기, 영상 생성으로 감**. 시안 페이지: https://claude.ai/artifact/Y5MvLV1pED2NZLc3D3x95v
  - **12/29 결정: 춤을 고친 뒤 바퀴·고도 수정과 함께 한 번에 배포(v50). 힉스필드 잔액 4.26이라 1월 1일(월 충전 후, 충전량·날짜 확인 필요)에 작업.** 계획: 영상 1개씩 만들고 사용자 확인 후 다음. 시작·끝 장면 = 앱 지금 춤의 똑바른 뒷모습(26번째 장, 껍질은 왼쪽 엉덩이). 지시: 껍질은 왼쪽 엉덩이에 붙은 채, 엉덩이만 좌우로(1초 1왕복), 무릎 살짝 통통, 머리·발 거의 고정, 카메라 고정, 크림 배경. 대안: 무료 동작 옮기기(Genjutsu Lite, 무료 5회) — 사람이 뒤에서 엉덩이 흔드는 참고 영상이 필요
  - 이 작업 환경(클라우드)에서는 힉스필드 결과 파일을 내려받을 수 없음 — 사용자가 mp4를 `Documents\달팽이_디자인_이미지`에 넣어 주면 가져와 변환
- 확인 절차는 `docs/measurement_test_plan.md`. 11/26 러닝에서 보인 "시작 직후 화면이 꺼지면 첫 바퀴가 잘못 세어짐"이 줄어드는지도 볼 것

## UI 디자인 기준 (2026-10-02 확정, UI 개편용) — 일부는 위 최신 결정으로 대체됨

이번 개편은 **UI 디자인만** 바꾼다. 기능·설정 값·계산 로직(GPS·바퀴·걸음·메트로놈·DB)은 건드리지 않는다.
근거: 2026-10-02 v36 화면 진단(393×852 캡처, 대비 16개 요소 중 11개 미달) — https://claude.ai/artifact/EaEhiQNuiNc3jXp1fGJmtD

### 화면별 성격
- **정확**: 카운트다운·주행·일시정지 — 숫자가 화면을 지배, 캐릭터 없음
- **귀여움**: 홈·이력(빈 화면 포함)·운동 완료 팝업·성취 — 달팽이 캐릭터를 여기에 몰아줌
- 설정: 정돈된 목록, 장식 최소

### 수치 기준
| | 주행·일시정지·카운트다운 | 홈·이력·설정·팝업 |
|---|---|---|
| 글자 대비 | 7:1 이상 | 4.5:1 이상 |
| 버튼 최소 크기 | 56px | 48px |
| 핵심 숫자 | 48px 이상 | 28px |
- 버튼 사이 간격 16px 이상
- 글자 크기는 6단계 이내 (현재 19종 → 정리)
- 숫자가 세로로 정렬되는 곳은 고정폭 숫자(tabular figures)
- 아이콘만 있는 버튼 금지 — 아이콘 + 글자 라벨

### 밝기 모드
- 주행 외 화면: **폰의 다크 모드 설정을 따름** (밝은 화면·어두운 화면 둘 다 디자인하고 둘 다 대비 검수)
- 주행 화면: **지도 배경 유지 + 해 뜨고 지는 시각 기준 자동 전환**
  - 낮: 밝은 지도 + 흰 덮개, 숫자 뒤 흰 판, 검정 숫자 / 밤: 어두운 지도 + 검정 덮개, 흰 숫자
  - 지도 무늬 위에서 7:1을 숫자 뒤 판으로 보장 — **햇빛 아래 가독성은 실제 폰 확인 필요**

### 색·글꼴·테마
- 글꼴: **Pretendard** (앱에 파일로 포함)
- 대표색·상태색: **시안에서 2~3개 방향을 비교해 결정**
- 테마: 현재 5종은 모두 교체. **기본 색 체계 1종 + 사용자가 고르는 포인트 색 2~3종**
- 색은 테마 파일 한 곳에서만 정의하고 화면 파일에 색 값을 직접 쓰지 않음

### 달팽이 캐릭터
- **새로 디자인** (이미지 생성 도구로 후보를 만들어 선택, 비용이 드는 도구는 사용 전 승인)
- 쓰는 자리: 홈, 빈 이력, 운동 완료 팝업, 성취 뱃지

### 조작·표시
- 주행 종료: **정지 버튼 2초 길게 누르기 + 진동** (누르는 동안 진행 표시)
- 화면 용어: 메트로놈은 **"박자"**, 실측 케이던스는 **"걸음"** — 같은 줄에 나란히 (예: 박자 175 · 걸음 156)
- 날씨: 현재 항목 그대로 (기온·습도·강수확률·풍속), 보이는 방식만 다듬음
- 성취 화면: 누적 거리·꾸준함(연속 러닝)만 우선. 성취 지표는 아래 별도 과제 확정 후 결정

### 작업 방식
1. 화면을 바꾸기 전에 시안을 보여주고 승인받기
2. UI 뷰 코드만 수정, 끝나면 바뀐 파일 목록 보고
3. 웹 빌드 캡처로 대비·크기 수치 검수 (추정으로 "통과" 판정 금지)
4. 마지막에 실제 폰으로 확인

### UI 개편 밖 별도 과제 (개편 후 진행)
- **기록 학습으로 박자 자동 설정**: 최근 실측 걸음(예: 156)에서 시작해 박자를 잘 따라가면
  다음 러닝에 +5씩 올림. v22의 "슬로우 조깅 표준 보폭표" 방식과 바뀌는 지점이므로 착수 전 재논의

## 재발 시 먼저 볼 것

과거 결정과 실외 테스트 로그는 `docs/history.md`에 있음. **버그가 재발하면 거기서 먼저 검색할 것.**

- "OS 표준 동작이라 어쩔 수 없다"고 하기 전에 git 이력에서 우리가 바꾼 게 아닌지 확인할 것. 사용자의 "예전엔 됐는데"는 증거로 다룰 것 (v29)
- 설치 실패 신고가 오면 먼저 받은 파일 크기를 최신 릴리스 크기와 비교할 것. 폰의 MB 표시는 십진(÷1,000,000)임 (v25)
- 거리·바퀴 이상은 화면 켬 구간과 화면 끔 구간을 나눠 보고, 걸음 수 × 보폭으로 교차 확인할 것 (v31)
- 버그를 고친 뒤에는 실외에서 확인할 항목을 `TEST_CHECKLIST.md`에 추가할 것

## 코딩 행동 원칙 (Karpathy Guidelines)

LLM 코딩의 흔한 실수를 줄이기 위한 4원칙. 속도보다 신중함을 우선하되, 사소한 작업은 판단에 따름.

### 1. 코딩 전에 생각하기
가정하지 말고, 혼란을 숨기지 말고, 트레이드오프를 드러낼 것.
- 가정은 명시하고, 불확실하면 질문한다
- 해석이 여러 개면 조용히 하나를 고르지 말고 제시한다
- 더 단순한 방법이 있으면 말하고, 필요하면 반론한다
- 불분명한 것이 있으면 멈추고 무엇이 불분명한지 밝힌 뒤 묻는다

### 2. 단순함 우선
문제를 푸는 최소한의 코드만. 추측성 코드 금지.
- 요청하지 않은 기능 추가 금지
- 한 번만 쓰는 코드에 추상화 금지
- 요청하지 않은 "유연성"·"설정 가능성" 금지
- 일어날 수 없는 상황의 에러 처리 금지
- 200줄을 50줄로 줄일 수 있으면 다시 쓴다

### 3. 외과적 변경
꼭 필요한 곳만 건드리고, 자기가 만든 잔해만 치울 것.
- 인접한 코드·주석·서식을 "개선"하지 않는다
- 망가지지 않은 것을 리팩터링하지 않는다
- 내가 다르게 쓰더라도 기존 스타일에 맞춘다
- 무관한 죽은 코드를 발견하면 삭제하지 말고 알린다
- 내 변경 때문에 안 쓰이게 된 import·변수·함수만 제거한다
- 기준: 바뀐 모든 줄이 사용자의 요청에 직접 연결되어야 한다

### 4. 목표 중심 실행
성공 기준을 정하고, 검증될 때까지 반복할 것.
- "검증 추가" → 잘못된 입력 테스트를 먼저 쓰고 통과시킨다
- "버그 수정" → 재현 테스트를 먼저 쓰고 통과시킨다
- "리팩터링" → 전후로 테스트가 통과하는지 확인한다
- 여러 단계 작업은 `1. [단계] → 검증: [확인 방법]` 형식으로 짧은 계획을 먼저 밝힌다
