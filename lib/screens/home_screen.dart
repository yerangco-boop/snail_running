import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/tokens.dart';
import '../models/app_settings.dart';
import '../models/workout_record.dart';
import '../services/metronome_service.dart';
import '../services/database_service.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../services/weather_service.dart';
import '../services/file_logger.dart';
import '../services/location_settings_factory.dart';
import '../services/background_permissions.dart';
import '../services/barometer.dart';
import '../services/workout_snapshot.dart';
import '../services/update_checker.dart';
import '../services/stride_model.dart';
import '../services/lap_memory.dart';
import '../utils/route_utils.dart';
import '../utils/streak.dart';
import '../widgets/clay/clay_card.dart';
import '../widgets/clay/clay_image_button.dart';
import '../widgets/clay/clay_style.dart';
import '../widgets/home/pre_run_view.dart';
import '../widgets/run/border_track.dart';
import '../widgets/run/run_scenes.dart';
import '../widgets/snail_animation.dart';
import '../utils/measurement_filters.dart';
import '../utils/moving_clock.dart';

enum WorkoutState { idle, countdown, running, paused }

class HomeScreen extends StatefulWidget {
  final AppSettings settings;
  final VoidCallback onSettingsChanged;

  const HomeScreen({
    super.key,
    required this.settings,
    required this.onSettingsChanged,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  WorkoutState _workoutState = WorkoutState.idle;
  int _streakDays = 0; // 홈 화면 '연속 러닝' 카드용 (이력 DB에서 계산)
  double _distanceKm = 0.0;
  int _seconds = 0;
  int _countdownValue = 3;

  // 운동 중 중앙 큰 숫자 표시 모드: 0=거리, 1=시간, 2=케이던스, 3=kcal (탭할 때마다 순환)
  int _mainDisplayMode = 0;
  static const List<String> _mainDisplayLabels = ['km', '시간', '케이던스', 'kcal', '바퀴', '걸음'];

  void _cycleMainDisplay() {
    setState(() => _mainDisplayMode = (_mainDisplayMode + 1) % _mainDisplayLabels.length);
  }

  int _lastAnnouncedKm = 0;
  int _lapStartSeconds = 0;
  bool _halfAnnounced = false;
  bool _goalAnnounced = false;

  Timer? _workoutTimer;
  Timer? _countdownTimer;
  // 비정상 종료 대비 주기 저장
  Timer? _snapshotTimer;
  DateTime? _workoutStartedAt;
  static const int _snapshotIntervalSeconds = 30;
  final FlutterTts _tts = FlutterTts();
  final MetronomeService _metronome = MetronomeService();
  final MapController _mapController = MapController();

  LatLng _mapCenter = const LatLng(37.5665, 126.9780); // 서울 기본값
  bool _hasLocation = false;
  // 시작 직후 달팽이가 크게 튀어나오는 장면을 보여 주는 동안 true
  bool _showStartPop = false;

  StreamSubscription<Position>? _positionSub;
  LatLng? _lastGpsPoint; // 마지막으로 거리 누적에 반영된 지점 (원시 좌표)
  DateTime? _lastGpsTime;
  // ── 정확도 등급 (2026-09-06 실측 로그로 전면 재설계) ───────────────────────
  // 9/6 로그에서 확정된 사실: 화면이 꺼져도 위치 콜백은 초당 1회로 멀쩡히 들어온다.
  // 대신 정확도가 3m → 6 → 15 → 30 → 40 → 116m로 계단식으로 나빠지는데(OS가 화면
  // 꺼짐 상태에서 GNSS 듀티를 낮추고 저전력 측위로 내려감), 예전 코드는 35m를 넘는
  // 순간부터 **모든 포인트를 통째로 버려서** 거리와 바퀴가 그대로 얼어붙었다.
  // 즉 OS가 위치를 끊은 게 아니라 우리 필터가 스스로 버리고 있었던 것.
  //   - 화면 끔 5분 구간: 실제 약 460m를 달렸는데 292m만 누적 (168m 유실)
  //   - 화면 끔 3분 구간: 실제 약 290m인데 33m만 누적 (257m 유실)
  // 그래서 "정밀 / 저정밀 / 폐기" 3단계로 나눠, 저정밀 구간도 버리지 않고
  // 더 긴 간격으로 묶어서 누적한다(잡음이 거리로 부풀지 않는 선에서).
  static const int _gpsAccuracyThresholdMeters = 35; // 이보다 좋으면 매 콜백 누적
  static const double _gpsDegradedAccuracyMeters = 100; // 35~100m는 저정밀 모드로 누적
  // 저정밀 구간에서는 1초짜리 이동(약 1.7m)이 측위 잡음에 완전히 묻히므로,
  // 이 정도 시간·거리가 쌓였을 때만 직선거리로 한 번에 반영한다.
  // (실제 주행 경로보다 약간 짧게 잡히지만, 통째로 버려서 0이 되는 것보다 훨씬 정확)
  static const double _degradedMinIntervalSec = 12.0;
  static const double _degradedMinMeters = 10.0;
  // 저정밀 구간에서 허용할 속도 배수 — 최근 정밀 구간 실측 속도의 이 배를 넘는
  // 이동은 잡음으로 보고 잘라낸다 (9/7 실측에서 17~24km/h짜리 잡음 세그먼트가
  // 거리를 48% 부풀렸음. 25km/h 고정 상한은 슬로우 조깅에 너무 헐거웠음)
  static const double _degradedSpeedTolerance = 1.5;
  // 기준속도 산출용 — 정확도가 확실히 좋은(이 값 이하) 구간의 이동거리/시간만 누적해
  // 평균을 낸다. 10~35m 구간은 "정밀"로 분류되지만 이미 잡음이 커서 초당 속도가
  // 9~24km/h로 튀므로, 기준속도 입력으로는 쓰지 않는다 (9/9 실측에서 이것 때문에
  // 기준속도가 9.8km/h로 부풀어 저정밀 상한이 14.7km/h까지 열렸음)
  static const double _speedRefMaxAccuracyMeters = 12.0;
  double _goodSpeedMeters = 0.0;
  double _goodSpeedSeconds = 0.0;
  // 충분한 표본이 쌓이기 전 기본값은 슬로우 조깅 기준 7.2km/h
  static const double _defaultReferenceSpeedMps = 2.0;
  static const double _minSpeedRefSeconds = 30.0;
  double get _referenceSpeedMps => _goodSpeedSeconds >= _minSpeedRefSeconds
      ? _goodSpeedMeters / _goodSpeedSeconds
      : _defaultReferenceSpeedMps;
  // 바퀴 기준점은 이보다 정확한 측위로만 잡는다 (9/9에 acc=98.4m 첫 측위가 기준점이
  // 되면서 모든 바퀴의 최근접이 30m씩 밀렸음)
  static const double _lapAnchorMaxAccuracyMeters = 20.0;
  // 첫 바퀴 전, 기준점에서 기압계 높이가 이만큼 바뀌면 층을 옮긴 것으로 보고 기준점을 다시 잡는다
  // (2026-12-29). 제주: 7층 집에서 시작 → 11층 옥상 코스라 기준점이 집 안(삼각형 코스 한가운데
  // 아래)에 잡혀, 옥상을 한 바퀴 도는 동안 32m 접근 범위에 여러 번 들어와 바퀴가 더 세어졌음
  // (12/22 12바퀴·12/28 15바퀴, 실제 약 10바퀴). 2.5m(한 층 약 3m)·10초는 임의로 정한 값
  static const double _lapFloorChangeMeters = 2.5;
  static const int _lapReanchorWaitSeconds = 10;
  double? _lapAnchorBaroH;
  int _lapReanchorAfterSeconds = 0;
  static const double _maxPlausibleSpeedKmh = 25.0; // 이보다 빠른 순간 속도는 GPS 튐으로 간주 (아래 "캡" 참고)
  // 연속으로 정확도 기준을 못 넘는 상태가 몇 초나 지속되는지 진단하기 위한 카운터
  int _gpsRejectStreak = 0;
  DateTime? _gpsRejectStreakStart;
  double _lastGpsAccuracyMeters = 20.0;
  // 이번 운동 전체 누적 거부 포인트 수 — 나이키런 대비 거리 과소측정 진단용.
  // 매 accepted 포인트 로그에도 함께 남겨, "지금까지 몇 개나 버려졌는지"를
  // 특정 구간만 보지 않고도 로그 파일 전체에서 추적할 수 있게 함
  int _gpsRejectedTotal = 0;
  int _gpsAcceptedTotal = 0;
  // ── GPS 스트림 워치독 (2026-09-05) ────────────────────────────────────────
  // 9/5 실측에서 화면을 끄자 가속도계는 계속 들어오는데(= 프로세스는 살아 있는데)
  // 위치 콜백만 4분 넘게 끊겼고, 다시 켰을 때 그 구간이 직선 103m 한 방으로 합쳐져
  // 실제 주행 경로만큼의 거리가 통째로 사라졌음. 콜백이 일정 시간 이상 없으면
  // 스트림을 다시 걸어 복구를 시도하고, 그 사실을 로그에 남긴다.
  DateTime? _lastGpsCallbackAt;
  // 콜백은 들어오는데 전부 버려지는 상황(9/6에 실제로 발생)을 구분하려면 "마지막으로
  // 실제 채택한 측위" 시각을 따로 봐야 함 — 워치독은 이쪽을 기준으로 판단한다
  DateTime? _lastAcceptedGpsAt;
  bool _inDegradedGpsMode = false;
  Timer? _gpsWatchdogTimer;
  int _gpsStreamRestarts = 0;
  // 9/9 로그에서 화면 꺼짐 중 콜백이 55초간 완전히 끊겨 그 사이 한 바퀴가 통째로
  // 누락됐음(랩3이 391초). 재시작은 비용이 작으므로 더 일찍 개입하도록 45→30초
  static const int _gpsStaleSeconds = 30;
  // 콜백 간격이 이보다 짧으면 순간속도 계산을 건너뜀 — distanceFilter가 촘촘해서(1m)
  // 아주 짧은 시간차에 콜백이 몰릴 때는 정상적인 GPS 잡음(2~5m)만으로도 순간속도가
  // 크게 튀어 오탐하기 쉬움
  static const double _minGpsIntervalSec = 0.5;

  // 최근 스무딩된 좌표(지수이동평균, EMA) — 고정 구간 박스평균과 달리 지연이 적어
  // 곡선(트랙 등)에서 경로가 안쪽으로 당겨지며 실제보다 짧게 잡히는 현상을 줄여줌
  LatLng? _emaPoint;
  static const double _emaAlpha = 0.4;

  // ── 바퀴 수 자동 감지 (루프 코스용) ────────────────────────────────────────
  // 운동 시작 지점에서 일정 거리 이상 멀어졌다가 다시 근처로 돌아오면 1바퀴로 카운트.
  // 편도 코스(A→B)에서는 시작 지점으로 돌아올 일이 없으니 그냥 0(또는 1)에 머물 뿐,
  // 별도 처리 없이도 안전하게 무해함.
  LatLng? _lapStartPoint;
  int _lapCount = 0;
  bool _hasLeftLapZone = false;
  // ── 임계값 재산정 (2026-08-10) ──────────────────────────────────────────────
  // 실측 트랙 둘레 240~250m를 정삼각형으로 근사하면 한 변이 80~83m.
  // 시작점(꼭짓점)에서 코스상 가장 먼 지점까지의 직선거리는 "반대편 꼭짓점 = 한 변(80m)"이고
  // 반대편 변의 중점까지는 삼각형 높이(69m)임. 즉 기존 임계값 80m는 둘레 240m에서
  // 물리적으로 초과 불가(정확히 80.0m가 최대)라 "충분히 멀어짐" 조건이 영영 안 걸렸음
  // → 랩이 항상 0으로 나오던 근본 원인. 여유를 두고 40m로 하향.
  static const double _lapMinAwayMeters = 40.0;
  // ── 복귀 판정을 "고정 반경"에서 "최근접 통과(CPA)"로 변경 (2026-09-05) ─────────
  // 기존에는 시작점 반경 18m 안에 들어와야 1바퀴로 인정했는데, 9/4 실측에서 바퀴별
  // 복귀 이격거리가 17.2m → 13.4m → 16.2m → 17.0m로 18m 경계에 붙어 있다가 5바퀴째에
  // 넘어가 버렸고, 그 뒤로는 25분을 더 돌았는데도 바퀴가 하나도 안 잡혔음(총 4바퀴로 종료).
  // GPS 산포(정확도 5~15m)가 고정 반경보다 크기 때문에 구조적으로 언젠가 반드시 실패함.
  //
  // 이제는 반경 안에 들어왔는지를 보지 않고, 시작점에 가장 가까워졌다가(최근접점)
  // 다시 멀어지는 순간을 "지나갔다"로 판정한다. 기준점이 상대값(최근접 대비 얼마나
  // 다시 멀어졌는가)이라 GPS가 몇 미터 밀려 있어도 그대로 성립함.
  static const double _lapApproachMeters = 32.0;      // 이 안까지 들어와야 "복귀 시도"로 인정
  static const double _lapDepartConfirmMeters = 8.0;  // 최근접점보다 이만큼 다시 멀어지면 통과 확정
  // 같은 지점을 GPS 잡음으로 여러 번 스쳐도 중복 카운트되지 않도록 하는 최소 랩 간격
  static const int _lapMinIntervalSeconds = 60;

  // 바퀴가 카운트된 지점들 — 지도에 마커로 표시하고 기록 저장 시 함께 보존
  final List<LatLng> _lapCompletionPoints = [];
  // 각 랩이 완료된 시점의 누적 경과초 — 이력 상세에서 랩별 구간 기록으로 표시
  final List<int> _lapSplitSeconds = [];
  // 각 랩이 완료된 시점의 실제 GPS 누적 거리(km).
  // 예전에는 설정에 사용자가 입력한 "코스 1바퀴 거리"를 곱해 표시했는데, 그 값이 실제와
  // 다르면 랩 표의 누적거리·구간페이스가 통째로 틀어졌음 → 실측값을 그대로 저장해서 씀
  final List<double> _lapSplitDistanceKm = [];
  // 이번 랩에서 시작점으로부터 실제로 도달한 최대 이격거리(진단 로그용 — 임계값이
  // 코스 크기에 맞는지 로그만 보고 판단할 수 있게 함)
  double _lapMaxAwayMeters = 0.0;
  int _lastLapSeconds = 0;
  // 아웃존을 벗어난 뒤 시작점에 가장 가까이 접근했던 지점의 스냅샷 (CPA 판정용)
  double _lapClosestSinceLeft = double.infinity;
  LatLng? _lapClosestPoint;
  int _lapClosestSeconds = 0;
  double _lapClosestDistanceKm = 0.0;

  // ── 위치가 부정확할 때는 "걸음 수 × 실측 보폭"으로 거리를 잰다 (2026-09-14, v31) ──
  // 9/10·12·13 세 번의 로그로 확정: 화면이 꺼지면 측위가 3m → 40~98m로 무너지고
  // (12초에 한 번꼴, 와이파이/기지국 수준), 그 좌표로 거리·바퀴·경로를 계산하니
  //   - 경로가 지그재그로 튐 (지도 스크린샷)
  //   - 화면 끔 구간 거리 +17% (9/10: 걸음 1,805보 × 66.5cm = 1.20km인데 1.40km 누적)
  //   - 가짜 바퀴 (9/10 랩10~16이 62~119초 간격 — 정상 랩은 160~175초)
  // 반면 걸음 수는 화면이 꺼져도 150~160spm으로 흔들림 없이 들어오고, 화면 켬 구간의
  // 보폭은 세 날 모두 65~67cm로 일정했음. 그래서 GPS가 좋을 때 보폭을 배워두고,
  // GPS가 나쁠 때는 그 보폭으로 거리를 채운다 (러닝워치의 풋팟 보정과 같은 방식).
  // geolocator의 forceLocationManager는 안드로이드 12+에서 결국 fused 프로바이더를
  // 다시 쓰기 때문에 "GPS 칩을 강제로 켜는" 설정으로는 해결되지 않음(소스 확인).
  static const double _gpsReliableAccuracyMeters = 20.0; // 이보다 나쁘면 좌표를 거리/경로에 안 씀
  static const double _gpsReliableMaxGapSec = 5.0;       // 콜백 간격이 이보다 길면 직선거리를 안 믿음
  static const double _strideCalMaxAccuracyMeters = 12.0;
  static const int _strideCalWarmupSeconds = 30; // 시작 직후 GPS 튐(120~245km/h)을 보폭 학습에서 제외
  static const int _minStrideCalSteps = 150;
  int _stepsAtLastGpsFix = 0;
  double _lastGpsFixAccuracy = 999.0;
  bool _prevCallbackReliable = false;
  double _strideCalMeters = 0.0;
  int _strideCalSteps = 0;
  // 보폭 우선순위: ①이번 러닝에서 GPS가 좋을 때 배운 값 ②지난 러닝들에서 저장해 둔
  // 케이던스별 보폭(StrideModel). ②가 있어서 화면이 처음부터 꺼져 GPS가 나빠도
  // 시작부터 걸음 기반으로 거리를 잴 수 있다(10/23: 보폭을 못 배워 거리가 부풀었음).
  StrideModel _strideModel = StrideModel();
  double? get _calibratedStrideMeters {
    if (_strideCalSteps >= _minStrideCalSteps) return _strideCalMeters / _strideCalSteps;
    final cadence = _liveCadenceSpm > 0 ? _liveCadenceSpm : _avgCadenceSpm;
    return _strideModel.strideFor(cadence.toDouble());
  }

  // 화면이 꺼져도 가속도 센서는 계속 들어온다(로그: 초당 약 52개). 센서가 살아 있는데
  // 걸음이 10초 넘게 없으면 제자리로 보고 GPS 흔들림을 거리로 쌓지 않는다.
  DateTime? _lastAccelEventAt;
  bool get _accelAlive => _lastAccelEventAt != null &&
      DateTime.now().difference(_lastAccelEventAt!).inSeconds <= 3;
  DateTime _lastStationaryLogAt = DateTime.fromMillisecondsSinceEpoch(0);
  // GPS 튐 필터: 연속으로 이 횟수까지만 버리고, 그 이상 계속되면 실제 이동으로 받아들임
  static const int _maxSpikeStreak = 3;
  int _gpsSpikeStreak = 0;
  // 보폭 모델로 시작하지 못하는(걷기처럼 아직 표본이 없는) 구간의 걸음당 최대 거리
  static const double _maxStrideBoundMeters = 1.2;
  // 걷는 케이던스(130spm 미만)에서는 걸음당 1m를 넘기 어렵다
  double get _strideBoundForCadence =>
      (_liveCadenceSpm > 0 && _liveCadenceSpm < 130) ? 1.0 : _maxStrideBoundMeters;
  // 저장된 한 바퀴 거리(같은 코스에서 시작할 때만 사용)
  LapMemory? _lapMemory;
  double? _seededLapMeters;
  bool get _stepsAlive => _lastStepAt != null &&
      DateTime.now().difference(_lastStepAt!).inSeconds <= 10;
  // 바퀴: GPS가 좋았던 랩에서 실측한 한 바퀴 거리 — 위치가 나쁠 때는 이 거리를
  // 채울 때마다 한 바퀴로 센다 (40~98m 오차 좌표로는 시작점 통과를 판단할 수 없음)
  final List<double> _reliableLapMeters = [];
  double _lastLapDistanceKm = 0.0;
  bool _lapIntervalHadUnreliableGps = false;
  bool _offLapCourse = false;
  // 탈것을 타는 동안에는 걸음이 있어도 거리·바퀴를 세지 않는다 (12/5·12/6 기차 기록)
  final VehicleDetector _vehicle = VehicleDetector();
  // 비슷한 바퀴가 2개 이상 모였을 때만 그 중앙값을 믿는다(12/20, consistentLapMeters 참고).
  // 아직 없으면 저장된 값(같은 출발점일 때)을 쓴다
  double? get _learnedLapMeters =>
      consistentLapMeters(_reliableLapMeters) ?? _seededLapMeters;

  LatLng _applyEma(LatLng raw) {
    final prev = _emaPoint;
    if (prev == null) return raw;
    return LatLng(
      prev.latitude + _emaAlpha * (raw.latitude - prev.latitude),
      prev.longitude + _emaAlpha * (raw.longitude - prev.longitude),
    );
  }

  // 지도에 그릴 주행 경로
  final List<LatLng> _routePoints = [];
  // _routePoints와 같은 순서의 GPS 고도(m). 이력 상세의 고도 그래프용 (2026-11-15).
  // 안드로이드는 고도가 없는 측위에 0.0을 주므로 그 경우 null로 둠
  final List<double?> _routeAltitudes = [];

  // _routePoints와 같은 순서의 기압계 높이(m, 러닝 시작 = 0). 센서가 없으면 전부 null
  final List<double?> _routeBaroHeights = [];
  final Barometer _barometer = Barometer();
  // 거리가 늘고 있던 시간만 셈 — 시간 목표일 때 테두리 달팽이를 움직이는 기준
  final MovingClock _movingClock = MovingClock();

  void _addRoutePoint(LatLng point, double altitude) {
    _routePoints.add(point);
    _routeAltitudes.add(altitude == 0.0 || !altitude.isFinite ? null : altitude);
    _routeBaroHeights.add(_barometer.relativeHeightM);
  }

  // ── 케이던스(걸음수/분) — 가속도계 피크 감지 방식 ─────────────────────────
  StreamSubscription<UserAccelerometerEvent>? _accelSub;
  int _totalSteps = 0;
  int _lapStepsAtLastKm = 0;
  DateTime? _lastStepAt;
  bool _belowStepThreshold = true; // 상승 엣지 감지용: 직전 샘플이 임계값 이하였는지
  // ── 걸음 감지: 절대 임계값이 아니라 "기준선 대비 진폭"으로 판정 ─────────────
  // 2026-08-11 구조 변경. sqrt(x²+y²+z²)로 만든 크기는 항상 0 이상인 "정류된" 신호라
  // 뛰는 동안 평균 1~3 m/s² 부근에서 진동할 뿐 0 근처로 내려오지 않음. 그래서 절대
  // 임계값(v16의 1.2, v18의 0.35)을 쓰면 한 번 참이 된 뒤 계속 참으로 유지되고,
  // 상승 엣지 방식이라 그 뒤로는 걸음이 영영 안 잡혔음(실측 5spm vs 나이키 134spm).
  // 임계값을 낮출수록 오히려 악화되는 구조라 값 조정으로는 해결 불가였음.
  //
  // 이제 빠른 필터(3Hz)에서 느린 필터(0.5Hz, 기준선)를 빼 0을 중심으로 진동하는
  // 밴드패스 신호를 만들고 거기에 임계값을 적용 — 폰을 어떻게 들든 기준선이 따라가므로
  // 걸음마다 상승 엣지가 정상적으로 발생함. 러닝 134spm=2.23Hz는 통과대역 안이고,
  // 자세 변화 같은 0.5Hz 미만 성분은 기준선에 흡수되어 제거됨.
  static const double _stepFastAlpha = 0.2738; // 3Hz   @50Hz
  static const double _stepSlowAlpha = 0.0591; // 0.5Hz @50Hz
  double _fastMag = 0.0;
  double _slowMag = 0.0;
  // 기준선 대비 진폭 임계값 (0을 중심으로 진동하는 신호에 적용하므로 절대 임계값보다
  // 훨씬 덜 민감함 — 실측 로그의 ac 진폭 범위를 보고 필요하면 조정)
  static const double _stepMagnitudeThreshold = 0.20; // m/s²
  static const int _minStepIntervalMs = 250; // 분당 최대 240보 한도로 노이즈 중복 감지 방지

  // 평균 케이던스 계산용 — 스트림이 끊기거나 정지해 있던 0spm 구간을 분모에서 빼야
  // 실제로 뛴 구간의 평균이 나옴(예전엔 이 구간들이 평균을 27spm까지 끌어내렸음)
  int _cadenceActiveSeconds = 0;

  // 진단용: 실제로 들어온 가속도계 이벤트 수 vs 임계값을 넘은 수를 구분해서 남겨야
  // "스트림 자체가 죽었다"와 "임계값이 너무 높아 걸음을 못 잡는다"를 로그로 구별할 수 있음
  int _accelEventCount = 0;
  double _windowMagMin = double.infinity;
  double _windowMagMax = double.negativeInfinity;
  Timer? _cadenceDiagnosticTimer;

  // 최근 걸음 시각(실시간 케이던스 롤링 윈도우 계산용)
  final List<DateTime> _recentStepTimestamps = [];
  static const int _cadenceWindowSeconds = 12; // 10~15초 롤링 윈도우

  // 최근 윈도우 기준 실시간 케이던스(분당 걸음수)
  int get _liveCadenceSpm {
    final cutoff = DateTime.now().subtract(const Duration(seconds: _cadenceWindowSeconds));
    _recentStepTimestamps.removeWhere((t) => t.isBefore(cutoff));
    if (_recentStepTimestamps.isEmpty) return 0;
    final spanSeconds =
        DateTime.now().difference(_recentStepTimestamps.first).inMilliseconds / 1000.0;
    final effectiveSpan = spanSeconds < 1 ? 1.0 : spanSeconds;
    return (_recentStepTimestamps.length / (effectiveSpan / 60.0)).round();
  }

  AppSettings get _s => widget.settings;

  String? _appliedTtsVoiceName;
  bool? _appliedMixSetting;
  double? _appliedMetronomeVolume;
  // 설정 화면에서 BPM/사용여부를 바꿨을 때 러닝 중에도 즉시 반영하기 위한 비교값.
  // (AppSettings는 같은 인스턴스가 계속 전달되므로 didUpdateWidget의 oldWidget으로는
  //  변경을 알 수 없음 — 마지막으로 "적용한" 값을 State에 따로 들고 비교해야 함)
  int? _appliedBpm;
  bool? _appliedMetronomeEnabled;
  bool? _appliedDuringCall;

  // ── 날씨 ─────────────────────────────────────────────────────────────────
  final WeatherService _weatherService = WeatherService();
  WeatherSnapshot? _weather;
  bool _weatherLoading = true;
  WeatherSnapshot? _workoutStartWeather; // 운동 시작 시점 스냅샷 (기록 저장용)

  // 날씨가 실제로 "지금 있는 위치" 기준인지 확인할 수 있도록 역지오코딩한 지명
  String? _locationName;

  Future<void> _fetchWeather() async {
    setState(() => _weatherLoading = true);
    // 위치를 이미 구했다면(_fetchLocation 완료) 그 좌표를 그대로 사용 —
    // 제주도는 해안/중산간/산간 기상차가 커서 실제 뛰는 위치 기준이어야 함
    final snapshot = await _weatherService.fetchCurrentWeather(
      lat: _hasLocation ? _mapCenter.latitude : null,
      lon: _hasLocation ? _mapCenter.longitude : null,
    );
    if (!mounted) return;
    setState(() {
      _weather = snapshot;
      _weatherLoading = false;
    });
  }

  // 좌표 → 지명(시/동) 역지오코딩. 웹/플랫폼 미지원이거나 실패하면 조용히 무시
  Future<void> _reverseGeocode() async {
    if (!_hasLocation) return;
    try {
      final placemarks =
          await placemarkFromCoordinates(_mapCenter.latitude, _mapCenter.longitude);
      if (placemarks.isEmpty || !mounted) return;
      setState(() => _locationName = _buildLocationName(placemarks.first));
    } catch (e) {
      debugPrint('[Geocode] 역지오코딩 실패: $e');
    }
  }

  // 시/동(subLocality)이 비어있는 기기가 있어, locality 기준으로 단계적으로
  // 폴백해서 최대한 구체적인 지명을 구성 (예: "충주시 목행동", 안 되면 "충주시 OO로")
  String? _buildLocationName(Placemark p) {
    final locality = p.locality?.trim();
    final subLocality = p.subLocality?.trim();
    final thoroughfare = p.thoroughfare?.trim();
    final admin = p.administrativeArea?.trim();

    if (locality != null && locality.isNotEmpty) {
      if (subLocality != null && subLocality.isNotEmpty) return '$locality $subLocality';
      if (thoroughfare != null && thoroughfare.isNotEmpty) return '$locality $thoroughfare';
      return locality;
    }
    return (admin != null && admin.isNotEmpty) ? admin : null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FileLogger.instance.init();
    _loadMeasurementMemory();
    _tts.setLanguage("ko-KR");
    _applyTtsVoice();
    _appliedMixSetting = _s.mixWithOtherAudio;
    _appliedMetronomeVolume = _s.metronomeVolume;
    _appliedBpm = _s.bpm;
    _appliedMetronomeEnabled = _s.metronomeEnabled;
    _appliedDuringCall = _s.metronomeDuringCall;
    _metronome.init(
      mixWithOtherAudio: _s.mixWithOtherAudio,
      volume: _s.metronomeVolume,
      audibleDuringCall: _s.metronomeDuringCall,
    );
    // 비정상 종료로 남은 러닝 스냅샷이 있으면 복구 여부를 물어봄
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerCrashRecovery());
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerUpdate());
    // 위치를 먼저 구한 뒤 그 좌표로 날씨를 조회 (위치 조회 실패해도 fetchLocation이
    // 내부에서 예외를 삼키므로 이어서 항상 폴백 좌표로 날씨 조회가 진행됨)
    _fetchLocation().then((_) {
      _reverseGeocode();
      _fetchWeather();
    });
    _loadStreak();
  }

  Future<void> _loadStreak() async {
    try {
      final records = await DatabaseService.instance.getWorkouts();
      final days = computeStreakDays(records.map((r) => r.date), DateTime.now());
      if (mounted && days != _streakDays) setState(() => _streakDays = days);
    } catch (_) {
      // 웹처럼 DB가 없는 환경에서는 연속 카드를 그냥 숨김
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // 화면을 끈 구간을 로그에서 정확히 짚어낼 수 있게 기록 — "GPS가 안 들어온 시간대"와
    // "화면이 꺼져 있던 시간대"를 대조해야 백그라운드 억제 여부를 확정할 수 있음
    FileLogger.instance.log('[LIFECYCLE] $state (러닝=${_workoutState.name})');
    if (state != AppLifecycleState.resumed) return;
    // 설정 앱에서 "항상 허용"으로 바꾸고 돌아오면 경고 배너가 즉시 사라지도록
    _refreshPermissionStatus();
    // 전화 수신 등으로 오디오를 뺏기면 메트로놈이 조용해진 채 돌아오지 않음 —
    // 지금 구성은 다른 앱과 겹쳐 재생하려고 오디오 포커스를 요청하지 않기(AudioFocus.none)
    // 때문에 "다시 재생해도 된다"는 통지도 못 받음. 그래서 앱이 다시 활성화되는 시점에
    // 러닝 중이면 플레이어를 새로 만들어 복구시킴
    if (_workoutState == WorkoutState.running && _s.metronomeEnabled) {
      _restartMetronome();
    }
  }

  // 메트로놈을 완전히 재초기화한 뒤 다시 시작 — 오디오 세션이 깨진 뒤에는 start()만으로
  // 살아나지 않는 경우가 있어 init()부터 다시 함
  Future<void> _restartMetronome() async {
    // await 사이에 didUpdateWidget이 또 들어와 중복 재초기화하지 않도록 먼저 표시
    _appliedMixSetting = _s.mixWithOtherAudio;
    _appliedMetronomeVolume = _s.metronomeVolume;
    _appliedBpm = _s.bpm;
    _appliedDuringCall = _s.metronomeDuringCall;
    try {
      _metronome.stop();
      await _metronome.init(
        mixWithOtherAudio: _s.mixWithOtherAudio,
        volume: _s.metronomeVolume,
        audibleDuringCall: _s.metronomeDuringCall,
      );
      if (_workoutState == WorkoutState.running && _s.metronomeEnabled) {
        await _metronome.start(_s.bpm);
      }
      FileLogger.instance.log('[Metro] 재초기화 완료 (bpm=${_s.bpm}, vol=${_s.metronomeVolume})');
    } catch (e) {
      FileLogger.instance.log('[Metro] 재초기화 실패: $e');
    }
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_appliedTtsVoiceName != _s.ttsVoiceName) {
      _applyTtsVoice();
    }
    // 통화 중 재생 스위치는 오디오 스트림 종류 자체를 바꾸므로 재초기화가 필요함.
    // 통화 중에 스위치를 켜도 그 자리에서 반영되도록 mix 설정과 같은 경로로 처리
    if (_appliedMixSetting != _s.mixWithOtherAudio ||
        _appliedDuringCall != _s.metronomeDuringCall) {
      // init은 플레이어를 새로 만들면서 박자를 멈추므로, 러닝 중이면 다시 시작까지
      // 해주는 _restartMetronome을 거쳐야 한다
      _restartMetronome();
    } else if (_appliedMetronomeVolume != _s.metronomeVolume) {
      // 음량만 바뀐 경우엔 재초기화 없이 즉시 반영
      _appliedMetronomeVolume = _s.metronomeVolume;
      _metronome.setVolume(_s.metronomeVolume);
    }
    // BPM 변경 즉시 반영 — 설정 화면에서 BPM을 바꾸거나 "권장 BPM 적용"을 눌러도
    // 러닝 중인 메트로놈 타이머는 그대로였음(2026-09-05 실측에서 175→150/190으로
    // 바꿔도 박자가 안 변한 원인). updateBpm은 재생 중일 때만 타이머를 다시 건다.
    if (_appliedBpm != _s.bpm) {
      _appliedBpm = _s.bpm;
      _metronome.updateBpm(_s.bpm);
    }
    // 설정 화면의 "메트로놈 사용" 스위치도 러닝 중 즉시 반영
    if (_appliedMetronomeEnabled != _s.metronomeEnabled) {
      _appliedMetronomeEnabled = _s.metronomeEnabled;
      if (_s.metronomeEnabled) {
        if (_workoutState == WorkoutState.running) _restartMetronome();
      } else {
        _metronome.stop();
      }
    }
  }

  // ttsVoiceName(설정에서 직접 고른 음성)에 맞는 음성을 적용. 선택된 음성이 없거나
  // 더 이상 목록에 없으면 Google 계열 우선, 없으면 첫 한국어 음성으로 폴백
  Future<void> _applyTtsVoice() async {
    try {
      // 크롬은 speechSynthesis 음성 목록을 비동기로 늦게 채우는 경우가 있어
      // 빈 목록이 오면 잠깐 기다렸다가 다시 시도
      var voices = await _tts.getVoices;
      for (var i = 0; i < 5 && (voices as List).isEmpty; i++) {
        await Future.delayed(const Duration(milliseconds: 300));
        voices = await _tts.getVoices;
      }
      final koreanVoices = (voices as List)
          .whereType<Map>()
          .where((v) => (v['locale']?.toString() ?? '').toLowerCase().startsWith('ko'))
          .toList();
      debugPrint('[TTS] 한국어 음성 목록: $koreanVoices');

      _appliedTtsVoiceName = _s.ttsVoiceName;
      Map? match;
      if (_s.ttsVoiceName != null) {
        match = koreanVoices.firstWhere(
          (v) => v['name']?.toString() == _s.ttsVoiceName,
          orElse: () => {},
        );
        if (match.isEmpty) match = null;
      }
      match ??= koreanVoices.firstWhere(
        (v) => (v['name']?.toString() ?? '').toLowerCase().contains('google'),
        orElse: () => koreanVoices.isNotEmpty ? koreanVoices.first : {},
      );
      if (match.isEmpty) match = null;
      if (match != null) {
        await _tts.setVoice({
          'name': match['name'].toString(),
          'locale': match['locale'].toString(),
        });
        debugPrint('[TTS] 적용된 음성: ${match['name']} (${match['locale']})');
      }
    } catch (e) {
      debugPrint('[TTS] 음성 설정 실패: $e');
    }
  }

  @override
  void dispose() {
    _workoutTimer?.cancel();
    _countdownTimer?.cancel();
    _positionSub?.cancel();
    _gpsWatchdogTimer?.cancel();
    _accelSub?.cancel();
    _cadenceDiagnosticTimer?.cancel();
    _snapshotTimer?.cancel();
    _barometer.stop();
    _metronome.dispose();
    _mapController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    WakelockPlus.disable();
    super.dispose();
  }

  // ── 측정 기억(보폭 모델·한 바퀴 거리) ─────────────────────────────────────
  Future<void> _loadMeasurementMemory() async {
    _strideModel = await StrideModel.load();
    _lapMemory = await LapMemory.load();
    if (_strideModel.isEmpty) {
      // 처음 한 번: 지난 기록 중 걸음이 충분하고 보폭이 그럴듯한 러닝(케이던스 120 이상)으로 채움
      try {
        final records = await DatabaseService.instance.getWorkouts();
        for (final r in records.take(30)) {
          if (r.avgCadence < 120 || r.totalSteps < 1000) continue;
          final meters = r.distanceKm * 1000.0;
          final stride = meters / r.totalSteps;
          if (stride < 0.45 || stride > 1.0) continue;
          _strideModel.observe(r.avgCadence.toDouble(), meters, r.totalSteps);
        }
        if (!_strideModel.isEmpty) {
          await _strideModel.save();
          FileLogger.instance.log('[STRIDE] 지난 기록 ${records.length > 30 ? 30 : records.length}건으로 보폭 모델 초기화 '
              '(150spm 기준 ${_strideModel.strideFor(150)?.toStringAsFixed(3) ?? "표본부족"}m)');
        }
      } catch (e) {
        FileLogger.instance.log('[STRIDE] 지난 기록으로 초기화 실패: $e');
      }
    }
  }

  // 시작 위치가 저장된 코스 근처면 그때 배운 한 바퀴 거리를 처음부터 쓴다
  void _seedLapFromMemory(LatLng start, String from) {
    if (_seededLapMeters != null || _reliableLapMeters.isNotEmpty) return;
    final seed = _lapMemory?.seedFor(start);
    if (seed == null) return;
    _seededLapMeters = seed;
    FileLogger.instance.log('[LAP] 저장된 한 바퀴 거리 ${seed.toStringAsFixed(0)}m 적용 ($from)');
  }

  void _saveLapMemory() {
    final start = _lapStartPoint;
    final lap = consistentLapMeters(_reliableLapMeters);
    if (start == null || lap == null) return;
    _lapMemory = LapMemory(lat: start.latitude, lon: start.longitude, lapMeters: lap);
    _lapMemory!.save();
  }

  // ── 비정상 종료 대비 스냅샷 ────────────────────────────────────────────────
  void _startSnapshotTimer() {
    _snapshotTimer?.cancel();
    _snapshotTimer = Timer.periodic(
      const Duration(seconds: _snapshotIntervalSeconds),
      (_) => _saveSnapshot(),
    );
  }

  Future<void> _saveSnapshot() async {
    if (_workoutStartedAt == null) return;
    _strideModel.save();
    await WorkoutSnapshot(
      savedAt: DateTime.now(),
      startedAt: _workoutStartedAt!,
      distanceKm: _distanceKm,
      seconds: _seconds,
      totalSteps: _totalSteps,
      avgCadence: _avgCadenceSpm,
      cadenceActiveSeconds: _cadenceActiveSeconds,
      lapCount: _lapCount,
      caloriesBurned: _calculateCalories(),
      routePoints: List<LatLng>.from(_routePoints),
      lapCompletionPoints: List<LatLng>.from(_lapCompletionPoints),
      lapSplitSeconds: List<int>.from(_lapSplitSeconds),
      lapSplitDistanceKm: List<double>.from(_lapSplitDistanceKm),
      routeAltitudes: List<double?>.from(_routeAltitudes),
      routeBaroHeights: List<double?>.from(_routeBaroHeights),
    ).save();
  }

  // 앱 시작 시 남아있는 스냅샷이 있으면 이력으로 저장할지 물어봄
  Future<void> _offerCrashRecovery() async {
    final snap = await WorkoutSnapshot.load();
    if (snap == null || !mounted) return;

    final km = snap.distanceKm.toStringAsFixed(2);
    final min = snap.seconds ~/ 60;
    final sec = snap.seconds % 60;
    final restore = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        backgroundColor: _s.preset.background,
        title: Text('이전 러닝 기록을 복구할까요?',
            style: TextStyle(color: _s.preset.onBackground, fontSize: 18)),
        content: Text(
          '앱이 예기치 않게 종료되어 저장되지 않은 기록이 있습니다.\n\n'
          '$km km · $min분 ${sec}초 · ${snap.lapCount}바퀴\n\n'
          '이력에 저장할까요?',
          style: TextStyle(color: _s.preset.onBackground.withValues(alpha: 0.8), height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('삭제', style: TextStyle(color: _s.preset.grey)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('복구', style: TextStyle(color: Tokens.coralText, fontSize: 16)),
          ),
        ],
      ),
    );

    if (restore == true) {
      await DatabaseService.instance.insertWorkout(WorkoutRecord(
        date: snap.startedAt,
        distanceKm: snap.distanceKm,
        durationSeconds: snap.seconds,
        avgPaceSecPerKm:
            snap.distanceKm > 0.01 ? snap.seconds / snap.distanceKm : 0,
        avgCadence: snap.avgCadence,
        totalSteps: snap.totalSteps,
        lapCount: snap.lapCount,
        caloriesBurned: snap.caloriesBurned,
        routePoints: snap.routePoints,
        lapCompletionPoints: snap.lapCompletionPoints,
        lapSplitSeconds: snap.lapSplitSeconds,
        routeAltitudes: snap.routeAltitudes,
        routeBaroHeights: snap.routeBaroHeights,
      ));
      FileLogger.instance.log('[Recovery] 스냅샷에서 기록 복구: ${snap.distanceKm}km ${snap.seconds}s');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('이력에 저장했습니다.')),
        );
      }
    }
    await WorkoutSnapshot.clear();
  }

  // 앱 시작 시 GitHub 최신 릴리스가 설치된 버전보다 높으면 업데이트 안내.
  // 러닝 중이거나 다른 다이얼로그(기록 복구 등)가 떠 있으면 이번 실행에서는 건너뜀
  Future<void> _offerUpdate() async {
    final info = await UpdateChecker.check();
    if (info == null || !mounted) return;
    if (_workoutState != WorkoutState.idle) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;

    final go = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: _s.preset.background,
        title: Text('새 버전이 있습니다',
            style: TextStyle(color: _s.preset.onBackground, fontSize: 18)),
        content: Text(
          '최신 버전 ${info.tag}이 나왔습니다. (현재 v${info.currentCode})\n\n'
          '[업데이트]를 누르면 다운로드가 시작됩니다. 끝나면 알림이나 다운로드 폴더의 '
          '파일을 눌러 설치하세요. 기존 기록과 설정은 그대로 유지됩니다.',
          style: TextStyle(color: _s.preset.onBackground.withValues(alpha: 0.8), height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('나중에', style: TextStyle(color: _s.preset.grey)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('업데이트', style: TextStyle(color: Tokens.coralText, fontSize: 16)),
          ),
        ],
      ),
    );
    if (go == true) {
      await launchUrl(Uri.parse(kLatestApkUrl), mode: LaunchMode.externalApplication);
    }
  }

  // 러닝 중 뒤로가기를 눌렀을 때 확인 다이얼로그. 확인 시 앱 종료
  Future<void> _confirmExitDuringWorkout() async {
    final exit = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: _s.preset.background,
        title: Text('러닝을 종료할까요?',
            style: TextStyle(color: _s.preset.onBackground, fontSize: 18)),
        content: Text(
          '기록이 저장되지 않습니다.',
          style: TextStyle(color: _s.preset.onBackground.withValues(alpha: 0.8)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('계속 달리기', style: TextStyle(color: Tokens.coralText, fontSize: 16)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('종료', style: TextStyle(color: Tokens.danger)),
          ),
        ],
      ),
    );
    if (exit == true) {
      // 나가기 직전 스냅샷을 남겨, 다음 실행 때 복구를 제안할 수 있게 함
      await _saveSnapshot();
      await FileLogger.instance.flushNow();
      await SystemNavigator.pop();
    }
  }

  // 러닝 중에도 즉시 메트로놈을 껐다 켤 수 있게 함 (설정 화면까지 안 들어가도 되도록).
  // 값은 AppSettings에 저장되므로 다음 러닝에도 그대로 유지됨
  // 켤 때는 단순 start가 아니라 재초기화까지 하므로, 통화 등으로 소리가 끊겼을 때
  // "껐다 켜면 되살아나는" 수동 복구 버튼 역할도 함
  void _toggleMetronome() {
    setState(() => _s.metronomeEnabled = !_s.metronomeEnabled);
    // didUpdateWidget이 같은 변경을 한 번 더 처리하지 않도록 여기서 적용값을 맞춰둠
    _appliedMetronomeEnabled = _s.metronomeEnabled;
    if (_s.metronomeEnabled) {
      _restartMetronome();
    } else {
      _metronome.stop();
    }
    widget.onSettingsChanged();
  }

  // 러닝 중 화면 꺼짐 방지 — 설정에서 끌 수 있게 하되 기본은 ON
  Future<void> _applyWakelock(bool enable) async {
    try {
      if (enable && _s.keepScreenOn) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (e) {
      debugPrint('[Wakelock] 적용 실패: $e');
    }
  }

  // ── 위치 권한 ─────────────────────────────────────────────────────────────
  // Android 11+는 "항상 허용"(always)을 한 번의 다이얼로그로 못 받음 — 먼저 whileInUse를
  // 받은 뒤 별도 요청을 해야 하고, 그마저도 대부분 기기에서 시스템이 다이얼로그 대신
  // 앱 설정으로 유도함. 그래서 "단계적 요청 시도 + 실패 시 설정 딥링크 배너" 두 경로를 모두 둠.
  LocationPermission? _locationPermission;
  bool get _hasAlwaysLocation => _locationPermission == LocationPermission.always;

  Future<LocationPermission> _ensureLocationPermission({bool wantAlways = false}) async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission(); // 1단계: whileInUse
    }
    // 2단계: whileInUse가 승인된 뒤에만 always 승격 요청이 의미 있음(Android 11+ 요구 순서)
    if (wantAlways && perm == LocationPermission.whileInUse) {
      final upgraded = await Geolocator.requestPermission();
      if (upgraded == LocationPermission.always) perm = upgraded;
    }
    if (mounted) setState(() => _locationPermission = perm);
    FileLogger.instance.log('[Perm] 위치 권한 상태: $perm (wantAlways=$wantAlways)');
    return perm;
  }

  Future<void> _refreshPermissionStatus() async {
    final perm = await Geolocator.checkPermission();
    if (mounted) setState(() => _locationPermission = perm);
  }

  Future<void> _fetchLocation() async {
    try {
      final perm = await _ensureLocationPermission();
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) return;
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 10),
      );
      if (!mounted) return;
      setState(() {
        _mapCenter = LatLng(pos.latitude, pos.longitude);
        _hasLocation = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          try { _mapController.move(_mapCenter, 15.5); } catch (_) {}
        }
      });
    } catch (_) {}
  }

  // ── 운동 제어 ─────────────────────────────────────────────────────────────────

  void _startCountdown() {
    setState(() {
      _workoutState = WorkoutState.countdown;
      _countdownValue = 3;
    });
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) { timer.cancel(); return; }
      if (_countdownValue <= 1) {
        timer.cancel();
        _countdownTimer = null;
        _doStartWorkout();
      } else {
        setState(() => _countdownValue--);
      }
    });
  }

  Future<void> _doStartWorkout() async {
    setState(() {
      _workoutState = WorkoutState.running;
      _showStartPop = true;
    });
    _applyWakelock(true);
    _workoutStartWeather = _weather;
    _announceWorkoutStart();
    if (_s.metronomeEnabled) _metronome.start(_s.bpm);
    _lastGpsPoint = null;
    _lastGpsTime = null;
    _emaPoint = null;
    _gpsRejectStreak = 0;
    _gpsRejectStreakStart = null;
    _gpsRejectedTotal = 0;
    _gpsAcceptedTotal = 0;
    _lastAcceptedGpsAt = null;
    _inDegradedGpsMode = false;
    _goodSpeedMeters = 0.0;
    _goodSpeedSeconds = 0.0;
    _lapStartPoint = null;
    _lapAnchorBaroH = null;
    _lapReanchorAfterSeconds = 0;
    _lapCount = 0;
    _hasLeftLapZone = false;
    _lapCompletionPoints.clear();
    _lapSplitSeconds.clear();
    _lapSplitDistanceKm.clear();
    _lapMaxAwayMeters = 0.0;
    _lastLapSeconds = 0;
    _lapClosestSinceLeft = double.infinity;
    _lapClosestPoint = null;
    _lapClosestSeconds = 0;
    _lapClosestDistanceKm = 0.0;
    _stepsAtLastGpsFix = 0;
    _lastGpsFixAccuracy = 999.0;
    _prevCallbackReliable = false;
    _strideCalMeters = 0.0;
    _strideCalSteps = 0;
    _gpsSpikeStreak = 0;
    _seededLapMeters = null;
    _reliableLapMeters.clear();
    _lastLapDistanceKm = 0.0;
    _lapIntervalHadUnreliableGps = false;
    _offLapCourse = false;
    _vehicle.reset();
    _workoutStartedAt = DateTime.now();
    // 러닝 전 위치가 저장된 코스 근처면 한 바퀴 거리를 처음부터 쓴다
    if (_hasLocation) _seedLapFromMemory(_mapCenter, '시작 위치');
    // 화면이 꺼진 뒤에도 위치 콜백이 살아있으려면 알림 권한 + 배터리 최적화 예외가 필요
    await BackgroundPermissions.ensureForBackgroundTracking();
    // 기압계 기준(0m)은 러닝을 시작할 때 한 번만 잡고, 일시정지·재개에서는 유지함
    _barometer.start();
    await _startGpsTracking();
    _startStepDetection();
    _launchTimer();
    _startSnapshotTimer();
  }

  void _startStepDetection() {
    _accelSub?.cancel();
    _cadenceDiagnosticTimer?.cancel();
    _lastStepAt = null;
    _belowStepThreshold = true;
    _accelEventCount = 0;
    _windowMagMin = double.infinity;
    _windowMagMax = double.negativeInfinity;
    _fastMag = 0.0;
    _slowMag = 0.0;

    // 10초마다 진단 요약. 기록하는 ac 범위는 "기준선을 뺀" 진폭이라 0을 중심으로
    // 대칭이어야 정상 — 만약 min이 계속 양수면 기준선 추적이 안 되는 것이고,
    // 수신이벤트=0이면 스트림이 죽은 것, 진폭은 충분한데 통과=0이면 임계값 문제
    var lastLoggedEventCount = 0;
    var lastLoggedSteps = _totalSteps;
    _cadenceDiagnosticTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final eventsInWindow = _accelEventCount - lastLoggedEventCount;
      final stepsInWindow = _totalSteps - lastLoggedSteps;
      final acRange = _windowMagMin.isFinite
          ? '${_windowMagMin.toStringAsFixed(3)}~${_windowMagMax.toStringAsFixed(3)}'
          : '(이벤트 없음)';
      FileLogger.instance.log(
        '[CADENCE] 10초 요약 | 수신이벤트=$eventsInWindow개 임계값통과=$stepsInWindow개 '
        'ac진폭범위=${acRange}m/s² (임계값=$_stepMagnitudeThreshold) '
        '기준선=${_slowMag.toStringAsFixed(3)}m/s² '
        '실시간=${_liveCadenceSpm}spm 누적걸음=$_totalSteps 활성구간=${_cadenceActiveSeconds}s',
      );
      lastLoggedEventCount = _accelEventCount;
      lastLoggedSteps = _totalSteps;
      _windowMagMin = double.infinity;
      _windowMagMax = double.negativeInfinity;
    });

    _accelSub = userAccelerometerEventStream(
      samplingPeriod: SensorInterval.gameInterval, // 50Hz(20ms) — 상승 엣지 감지에 충분한 해상도
    ).listen(
      (e) {
        _accelEventCount++;
        _lastAccelEventAt = DateTime.now();
        final rawMag = math.sqrt(e.x * e.x + e.y * e.y + e.z * e.z);
        // 빠른 필터(잡음 제거) - 느린 필터(기준선) = 0을 중심으로 진동하는 밴드패스 신호.
        // 이렇게 해야 "정류된 크기 신호가 임계값 위에 눌러앉아 상승 엣지가 사라지는" 문제
        // 없이 걸음마다 엣지가 발생함
        _fastMag += _stepFastAlpha * (rawMag - _fastMag);
        _slowMag += _stepSlowAlpha * (rawMag - _slowMag);
        final ac = _fastMag - _slowMag;
        if (ac < _windowMagMin) _windowMagMin = ac;
        if (ac > _windowMagMax) _windowMagMax = ac;
        final now = DateTime.now();
        final isAbove = ac > _stepMagnitudeThreshold;
        // 임계값을 "넘는 순간"(상승 엣지)에만 걸음으로 카운트 — 신호가 임계값 위에
        // 머무는 동안 여러 샘플이 들어와도 한 걸음으로만 잡히도록 함(디바운스만으로는
        // 임계값 근처에서 값이 미세하게 떨릴 때 중복 카운트될 여지가 있었음)
        if (isAbove &&
            _belowStepThreshold &&
            (_lastStepAt == null ||
                now.difference(_lastStepAt!).inMilliseconds > _minStepIntervalMs)) {
          _lastStepAt = now;
          _totalSteps++;
          _recentStepTimestamps.add(now);
        }
        _belowStepThreshold = !isAbove;
      },
      onError: (Object error, StackTrace stack) {
        FileLogger.instance.log('[CADENCE] 가속도계 스트림 에러: $error');
      },
      onDone: () {
        FileLogger.instance.log('[CADENCE] 가속도계 스트림 종료(onDone) — totalSteps=$_totalSteps 시점에 중단됨');
      },
      cancelOnError: false,
    );
  }

  // lapSteps 이후의 시간(초) 동안의 케이던스(분당 걸음수)
  int _cadenceSpm(int steps, int elapsedSeconds) {
    if (elapsedSeconds <= 0) return 0;
    return (steps / (elapsedSeconds / 60.0)).round();
  }

  // 평균 케이던스 — 걸음이 전혀 안 잡힌 구간(스트림 중단/정지)을 분모에서 제외.
  // 활성 구간이 아예 없으면 전체 시간 기준으로 폴백
  int get _avgCadenceSpm => _cadenceActiveSeconds > 0
      ? _cadenceSpm(_totalSteps, _cadenceActiveSeconds)
      : _cadenceSpm(_totalSteps, _seconds);

  String _fmtMinSec(num totalSeconds) {
    final s = totalSeconds.toInt();
    final m = s ~/ 60, sec = s % 60;
    return '$m분 $sec초';
  }

  // 페이스 구간별 MET.
  // v18에서 선형 보간(6~7 고정 수렴 버그)을 구간표로 바꿔 페이스 반영은 되게 했지만,
  // 2026-08-12 실측에서 137kcal/25.3분 = 5.42 kcal/분(역산 MET 4.6)으로 "보통 걷기"
  // 수준까지 떨어지는 게 확인됨. 슬로우 조깅은 같은 속도의 걷기보다 상하 운동이 커서
  // 실제 MET가 더 높으므로 느린 구간(8분/km 이상)을 중심으로 상향 조정.
  // 검산: 10'38"/km · 25분17초 · 70kg → MET 6.2 → 183kcal
  double _metForPace(double paceMinPerKm) {
    if (paceMinPerKm <= 6) return 10.0;
    if (paceMinPerKm <= 8) return 8.8;
    if (paceMinPerKm <= 10) return 7.5;
    if (paceMinPerKm <= 13) return 6.2;
    return 5.0;
  }

  // MET × 체중(kg) × 시간(h) 공식 기반 칼로리 소모량
  double _calculateCalories() {
    if (_distanceKm < 0.01 || _seconds < 1) return 0.0;
    final paceMinPerKm = (_seconds / 60.0) / _distanceKm;
    final met = _metForPace(paceMinPerKm);
    final hours = _seconds / 3600.0;
    return met * _s.weightKg * hours;
  }

  Future<void> _startGpsTracking() async {
    try {
      // 러닝 시작 시점에는 always(백그라운드)까지 시도 — 화면이 꺼져도 스트림이 살아있어야 함
      final perm = await _ensureLocationPermission(wantAlways: true);
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) return;

      _positionSub?.cancel();
      _positionSub = Geolocator.getPositionStream(
        // 안드로이드에서는 포그라운드 서비스 알림이 붙은 설정이 반환됨(웹은 기본 설정)
        locationSettings: buildTrackingLocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 1,
        ),
      ).listen((pos) {
        if (!mounted) return;
        _lastGpsCallbackAt = DateTime.now();
        // 100m를 넘는 측위만 진짜로 버린다 (그 아래는 저정밀이라도 살려 쓴다)
        if (pos.accuracy > _gpsDegradedAccuracyMeters) {
          _gpsRejectStreak++;
          _gpsRejectedTotal++;
          _gpsRejectStreakStart ??= DateTime.now();
          if (_gpsRejectStreak >= 3) {
            final badSec = DateTime.now().difference(_gpsRejectStreakStart!).inSeconds;
            FileLogger.instance.log(
              '[GPS] 신호불량 $badSec초 지속 (acc=${pos.accuracy.toStringAsFixed(1)}m, '
              '연속거부=$_gpsRejectStreak회, 누적거부=$_gpsRejectedTotal개)',
            );
          }
          return;
        }
        _gpsRejectStreak = 0;
        _gpsRejectStreakStart = null;
        _lastGpsAccuracyMeters = pos.accuracy;
        _gpsAcceptedTotal++;
        _lastAcceptedGpsAt = DateTime.now();
        // 정확도가 기준을 못 넘으면 "저정밀 모드" — 버리지 않고 더 긴 간격으로 묶어 누적
        final degraded = pos.accuracy > _gpsAccuracyThresholdMeters;
        if (degraded != _inDegradedGpsMode) {
          _inDegradedGpsMode = degraded;
          FileLogger.instance.log(
            '[GPS] ${degraded ? "저정밀 모드 진입" : "정밀 모드 복귀"} '
            '(acc=${pos.accuracy.toStringAsFixed(1)}m)',
          );
        }

        final rawPoint = LatLng(pos.latitude, pos.longitude);
        final now = pos.timestamp;
        final fixReliable = pos.accuracy <= _gpsReliableAccuracyMeters;
        final wasInVehicle = _vehicle.inVehicle;
        final vehicleSec = now.millisecondsSinceEpoch / 1000.0;
        _vehicle.expire(vehicleSec);
        if (fixReliable) {
          _vehicle.add(timeSec: vehicleSec, latitude: pos.latitude, longitude: pos.longitude);
        }
        if (_vehicle.inVehicle != wasInVehicle) {
          FileLogger.instance.log(_vehicle.inVehicle
              ? '[GPS] 탈것 감지(걷거나 달릴 수 없는 속도가 이어짐) → 거리·바퀴 멈춤'
              : '[GPS] 탈것에서 내림 → 거리·바퀴 다시 셈');
        }
        // ── GPS 튐 걸러내기 (화면을 켠 러닝에서도 러닝당 5~9번, 1초에 10~27m 점프) ──
        // 거리는 상한으로 막았지만 그 점이 지도 경로선·스무딩·바퀴 판정에 그대로 섞였다.
        // 직전 좌표가 정확했고 간격이 짧은 정밀 구간에서, 속도나 걸음 수로 설명 안 되는
        // 점프면 이 점을 통째로 버린다(기준점도 그대로 둠). 3번 연속이면 실제 이동으로 받아들임.
        if (!_vehicle.inVehicle &&
            fixReliable && !degraded && _lastGpsPoint != null && _lastGpsTime != null &&
            _lastGpsFixAccuracy <= _gpsReliableAccuracyMeters) {
          final preElapsed = now.difference(_lastGpsTime!).inMilliseconds / 1000.0;
          if (preElapsed >= _minGpsIntervalSec && preElapsed <= _gpsReliableMaxGapSec) {
            final preMeters = Geolocator.distanceBetween(
              _lastGpsPoint!.latitude, _lastGpsPoint!.longitude,
              rawPoint.latitude, rawPoint.longitude,
            );
            final preSteps = math.max(0, _totalSteps - _stepsAtLastGpsFix);
            if (isGpsSpike(
                  meters: preMeters,
                  elapsedSec: preElapsed,
                  stepsDelta: preSteps,
                  strideMeters: _stepsAlive ? _calibratedStrideMeters : null,
                  maxSpeedKmh: _maxPlausibleSpeedKmh,
                ) &&
                _gpsSpikeStreak < _maxSpikeStreak) {
              _gpsSpikeStreak++;
              FileLogger.instance.log(
                '[GPS] 튐 제외 acc=${pos.accuracy.toStringAsFixed(1)}m '
                '${preMeters.toStringAsFixed(1)}m/${preElapsed.toStringAsFixed(1)}s '
                '(${(preMeters / preElapsed * 3.6).toStringAsFixed(0)}km/h) 걸음=$preSteps '
                '연속=$_gpsSpikeStreak',
              );
              return;
            }
          }
        }
        _gpsSpikeStreak = 0;
        if (!fixReliable) _lapIntervalHadUnreliableGps = true;
        // EMA 스무딩 좌표는 경로 표시(_routePoints)와 지도 마커 전용 — 거리 계산은
        // 원시 좌표로 되돌려, 스무딩이 곡선 구간에서 경로를 안쪽으로 당겨 실제보다
        // 짧게 잡히게 하는 효과가 거리 수치에 섞이지 않도록 함.
        // v31: 부정확한 좌표(>20m)는 스무딩·경로에 아예 섞지 않는다 — 지도 경로가
        // 들쭉날쭉하던 원인. 부정확 구간에서 복귀하면 새 좌표에서 스무딩을 다시 시작
        final LatLng smoothed;
        if (fixReliable) {
          smoothed = _prevCallbackReliable ? _applyEma(rawPoint) : rawPoint;
          _emaPoint = smoothed;
        } else {
          smoothed = _emaPoint ?? rawPoint;
        }
        _prevCallbackReliable = fixReliable;
        // 바퀴 판정: 좌표가 믿을 만하면 시작점 통과(CPA)로 센다. 좌표가 나쁠 때는
        // 이미 한 바퀴 거리를 배웠다면 거리로 세고(_checkDistanceLap), 아직 못 배웠으면
        // 예전처럼 판정 반경을 넓혀서라도 위치로 판단한다
        final learnedLap = _learnedLapMeters;
        // 한 바퀴 거리도 모르고 GPS도 나쁘면(저정밀) 위치로 판정하지 않는다 — 오차만큼
        // 반경을 넓혀 세면 가짜 바퀴가 생김(10/19: 21바퀴, 실제 12~13). 못 세는 쪽이 안전.
        if (!_vehicle.inVehicle && (fixReliable || (learnedLap == null && !degraded))) {
          _checkLapCompletion(
            fixReliable ? smoothed : rawPoint,
            approachMeters: math.max(_lapApproachMeters, pos.accuracy),
            departMeters: math.max(_lapDepartConfirmMeters, pos.accuracy * 0.25),
            accuracyMeters: pos.accuracy,
          );
        }

        if (_lastGpsPoint != null && _lastGpsTime != null) {
          final elapsedSec = now.difference(_lastGpsTime!).inMilliseconds / 1000.0;
          // 탈것을 타는 동안: 거리는 그대로 두고 기준점만 따라가게 한다(경로선은 계속 그림).
          // 그 사이 간 거리가 바퀴 거리에 들어가지 않도록 바퀴 기준도 함께 당긴다
          if (_vehicle.inVehicle) {
            _lastGpsPoint = rawPoint;
            _lastGpsTime = now;
            _stepsAtLastGpsFix = _totalSteps;
            _lastGpsFixAccuracy = pos.accuracy;
            _lastLapDistanceKm = _distanceKm;
            _lapIntervalHadUnreliableGps = true;
            setState(() {
              if (fixReliable) _addRoutePoint(smoothed, pos.altitude);
              _mapCenter = smoothed;
              _hasLocation = true;
            });
            return;
          }
          // 센서는 살아 있는데 걸음이 없으면 제자리 — GPS가 몇 m 흔들려도 거리는 그대로.
          // 기준점은 계속 갱신해 흔들림이 쌓이지 않게 한다 (책상 위에서 0.01km가 나오던 문제)
          if (isStationary(accelAlive: _accelAlive, stepsAlive: _stepsAlive)) {
            final nowWall = DateTime.now();
            if (nowWall.difference(_lastStationaryLogAt).inSeconds >= 15) {
              _lastStationaryLogAt = nowWall;
              FileLogger.instance.log(
                '[GPS] 제자리(걸음 없음) acc=${pos.accuracy.toStringAsFixed(1)}m → 거리 미반영',
              );
            }
            _lastGpsPoint = rawPoint;
            _lastGpsTime = now;
            _stepsAtLastGpsFix = _totalSteps;
            _lastGpsFixAccuracy = pos.accuracy;
            setState(() {
              _mapCenter = smoothed;
              _hasLocation = true;
            });
            return;
          }
          final stride = _calibratedStrideMeters;
          // 이 구간의 직선거리를 믿으려면 양 끝 좌표가 모두 정확하고 간격이 짧아야 함
          // (9/12 19:11:43: 저정밀 좌표 다음 정밀 좌표가 오자 "2초에 90m"로 계산됐음)
          final segmentReliable = fixReliable &&
              _lastGpsFixAccuracy <= _gpsReliableAccuracyMeters &&
              elapsedSec <= _gpsReliableMaxGapSec;
          final useSteps = !segmentReliable && stride != null && _stepsAlive;
          // 저정밀 구간: 매 콜백마다 누적하면 측위 잡음이 그대로 거리로 부풀어 오르므로,
          // 충분한 시간과 이동거리가 쌓일 때까지 기준점을 유지했다가 한 번에 반영
          // (걸음 기반으로 잴 수 있으면 잡음 문제가 없으므로 기다리지 않음)
          if (degraded && !useSteps) {
            final movedSoFar = Geolocator.distanceBetween(
              _lastGpsPoint!.latitude, _lastGpsPoint!.longitude,
              rawPoint.latitude, rawPoint.longitude,
            );
            if (elapsedSec < _degradedMinIntervalSec || movedSoFar < _degradedMinMeters) {
              setState(() {
                _mapCenter = smoothed;
                _hasLocation = true;
              });
              return;
            }
          }
          if (!degraded && elapsedSec < _minGpsIntervalSec) {
            // 콜백 간격이 너무 짧으면 순간속도가 잡음만으로 튈 수 있으니 위치 표시만 갱신하고
            // 거리 누적은 다음 콜백(충분한 시간차가 쌓였을 때)으로 미룸
            setState(() {
              _mapCenter = smoothed;
              _hasLocation = true;
            });
            return;
          }

          final meters = Geolocator.distanceBetween(
            _lastGpsPoint!.latitude, _lastGpsPoint!.longitude,
            rawPoint.latitude, rawPoint.longitude,
          );
          final speedKmh = (meters / elapsedSec) * 3.6;
          // 비현실적인 순간속도는 "버리지" 않고 최대 그럴듯한 속도로 상한만 적용.
          // (예전엔 구간을 통째로 버리고 기준점도 갱신 안 해서, 다음 정상 구간이 왔을 때
          //  옛 기준점→새 지점을 직선으로 건너뛰어 버렸음. 트랙처럼 계속 곡선을 도는
          //  코스에서는 이 직선이 실제 호 경로보다 훨씬 짧아서 바퀴를 돌수록 오차가
          //  누적되는 원인이었음 — 기준점은 항상 갱신해 이 "코너 지름길" 자체를 없앰)
          var cappedMeters = speedKmh > _maxPlausibleSpeedKmh
              ? (_maxPlausibleSpeedKmh / 3.6) * elapsedSec
              : meters;
          // ── 저정밀 구간은 "최근 실제 속도"로 한 번 더 조인다 (2026-09-07) ───────
          // 9/7 실측: 저정밀 구간 세그먼트가 17~24km/h로 찍혀 거리가 48% 부풀었음
          // (정상 구간 296m/랩 → 저정밀 포함 438m/랩). 슬로우 조깅 실제 속도는 6~8km/h라
          // 이건 달린 게 아니라 측위 잡음이 그대로 거리로 들어간 것. 25km/h 상한은
          // 잡음을 거르기에 너무 헐거웠음 → 최근 정밀 구간에서 측정된 속도의 1.5배를
          // 넘지 못하게 한다(멈춰 있으면 짧은 값이 그대로 쓰이므로 과소 위험은 없음).
          // ── 기준속도 산출 방식 교체 (2026-09-09) ────────────────────────────
          // v28의 EMA는 "정확도 35m 이하"면 전부 입력으로 받았는데, 10~35m 구간은
          // 이미 잡음이 커서 초당 속도가 9~24km/h로 튄다. 9/9 로그에서 화면이 꺼지기
          // 직전 정확도가 3→14m로 나빠지며 그 튄 값들이 EMA를 끌어올려
          // `기준속도=9.8km/h`가 됐고(실제 6~7km/h), 상한이 14.7km/h까지 열려
          // 저정밀 구간 과다 계상이 +8% 남았음.
          // → EMA 대신 **정확도가 확실히 좋은 구간의 누적 평균**으로 바꾼다.
          //   한두 개의 튄 값이 평균을 못 흔들고, 데이터가 쌓일수록 실제 페이스에 수렴함.
          final stepsDelta = math.max(0, _totalSteps - _stepsAtLastGpsFix);
          if (useSteps) {
            // 좌표가 부정확 → 그 사이 걸음 수 × GPS 좋을 때 배운 보폭
            cappedMeters = stepsDelta * stride!;
          } else if (degraded) {
            final plausible = _referenceSpeedMps * _degradedSpeedTolerance * elapsedSec;
            if (cappedMeters > plausible) cappedMeters = plausible;
            // 보폭을 아직 모를 때는 걸음 수로 설명 가능한 거리까지만 인정
            // (10/23: 걸음당 1.1~1.5m로 부풀었음)
            final bound = stepBoundMeters(stepsDelta, maxStrideMeters: _strideBoundForCadence);
            if (cappedMeters > bound) cappedMeters = bound;
          } else {
            // 정밀 구간이라도 걸음 수로 설명되지 않는 튐은 자른다 (보폭의 1.6배 + 1.5m 여유)
            if (stride != null && _stepsAlive) {
              final stepCap = stepsDelta * stride * 1.6 + 1.5;
              if (cappedMeters > stepCap) cappedMeters = stepCap;
            } else if (stride == null) {
              final bound = stepBoundMeters(stepsDelta, maxStrideMeters: _strideBoundForCadence);
              if (cappedMeters > bound) cappedMeters = bound;
            }
            if (pos.accuracy <= _speedRefMaxAccuracyMeters) {
              final mps = meters / elapsedSec;
              if (mps > 0.3 && mps < _maxPlausibleSpeedKmh / 3.6) {
                _goodSpeedMeters += meters;
                _goodSpeedSeconds += elapsedSec;
              }
            }
            // 보폭 학습: 정확도 12m 이하 + 짧은 간격 + 시작 30초 이후 + 한 걸음당 0.3~1.6m
            if (segmentReliable &&
                pos.accuracy <= _strideCalMaxAccuracyMeters &&
                _seconds >= _strideCalWarmupSeconds &&
                stepsDelta > 0) {
              final perStep = meters / stepsDelta;
              if (perStep >= 0.3 && perStep <= 1.6) {
                _strideCalMeters += meters;
                _strideCalSteps += stepsDelta;
                // 케이던스별로 저장해 다음 러닝은 시작부터 이 보폭을 쓴다
                _strideModel.observe(_liveCadenceSpm.toDouble(), meters, stepsDelta);
              }
            }
          }
          final calStride = _calibratedStrideMeters;
          FileLogger.instance.log(
            '[GPS]${degraded ? "(저정밀)" : ""} acc=${pos.accuracy.toStringAsFixed(1)}m '
            'speed=${speedKmh.toStringAsFixed(1)}km/h '
            '${useSteps ? "걸음기반 ${stepsDelta}보->${cappedMeters.toStringAsFixed(1)}m (gps=${meters.toStringAsFixed(1)}m)" : cappedMeters < meters - 0.05 ? "capped ${meters.toStringAsFixed(1)}m->${cappedMeters.toStringAsFixed(1)}m" : "meters=${meters.toStringAsFixed(1)}m"} '
            '${degraded && !useSteps ? "기준속도=${(_referenceSpeedMps * 3.6).toStringAsFixed(1)}km/h " : ""}'
            '보폭=${calStride == null ? "학습중($_strideCalSteps보)" : "${(calStride * 100).toStringAsFixed(1)}cm${_strideCalSteps >= _minStrideCalSteps ? "" : "(저장값)"}"} '
            '누적거리=${_distanceKm.toStringAsFixed(3)}km 수락=$_gpsAcceptedTotal개 거부=$_gpsRejectedTotal개',
          );

          setState(() {
            _distanceKm += cappedMeters / 1000.0;
            if (fixReliable) _addRoutePoint(smoothed, pos.altitude);
            _checkAudioGuide();
          });
          if (learnedLap != null) {
            // 코스를 벗어난 동안 간 거리는 바퀴로 치지 않는다 (12/3: 코스를 떠나 차로 가는 동안
            // 한 바퀴 거리마다 바퀴가 올라감). 돌아오면 그때부터 다시 한 바퀴 거리를 잰다
            final lapStart = _lapStartPoint;
            final onCourse = lapStart == null ||
                canBeOnLapCourse(
                  distFromStartMeters: Geolocator.distanceBetween(
                      lapStart.latitude, lapStart.longitude, rawPoint.latitude, rawPoint.longitude),
                  accuracyMeters: pos.accuracy,
                  lapMeters: learnedLap,
                );
            if (!onCourse) {
              if (!_offLapCourse) {
                FileLogger.instance.log(
                    '[LAP] 코스 벗어남(한 바퀴 ${learnedLap.toStringAsFixed(0)}m의 절반보다 멀리) → 바퀴 세기 멈춤');
              }
              _lastLapDistanceKm = _distanceKm;
              _lapIntervalHadUnreliableGps = true;
            } else {
              if (_offLapCourse) FileLogger.instance.log('[LAP] 코스로 돌아옴 → 바퀴 세기 다시 시작');
              if (!fixReliable) _checkDistanceLap(learnedLap);
            }
            _offLapCourse = !onCourse;
          }
          _lastGpsPoint = rawPoint;
          _lastGpsTime = now;
          _stepsAtLastGpsFix = _totalSteps;
          _lastGpsFixAccuracy = pos.accuracy;
        } else {
          if (fixReliable) _addRoutePoint(smoothed, pos.altitude);
          _lastGpsPoint = rawPoint;
          _lastGpsTime = now;
          _stepsAtLastGpsFix = _totalSteps;
          _lastGpsFixAccuracy = pos.accuracy;
        }
        setState(() {
          _mapCenter = smoothed;
          _hasLocation = true;
        });
      },
        // 스트림이 에러/종료로 조용히 끊기면 그 뒤로는 거리가 한 걸음도 안 쌓이는데,
        // 예전엔 핸들러가 없어 로그조차 남지 않았음 (케이던스 스트림에서 같은 문제를
        // 2026-07-14에 겪음). 워치독이 곧바로 다시 걸도록 시각을 비워둔다.
        onError: (Object e) {
          FileLogger.instance.log('[GPS] 스트림 에러: $e');
          _lastGpsCallbackAt = null;
        },
        onDone: () {
          FileLogger.instance.log('[GPS] 스트림 종료됨(onDone)');
          _lastGpsCallbackAt = null;
        },
        cancelOnError: false,
      );
      _lastGpsCallbackAt = DateTime.now();
      _startGpsWatchdog();
    } catch (e) {
      FileLogger.instance.log('[GPS] 스트림 시작 실패: $e');
    }
  }

  // 위치 콜백이 _gpsStaleSeconds 이상 끊기면 스트림을 다시 건다.
  // (화면 꺼짐/백그라운드 억제로 콜백이 멎었을 때의 자동 복구 + 진단 기록)
  void _startGpsWatchdog() {
    _gpsWatchdogTimer?.cancel();
    _gpsWatchdogTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      if (!mounted || _workoutState != WorkoutState.running) return;
      // "콜백이 아예 없다"와 "콜백은 오는데 전부 버려진다"를 구분해서 기록
      final lastAccepted = _lastAcceptedGpsAt;
      final lastCallback = _lastGpsCallbackAt;
      final staleSec = lastAccepted == null
          ? _gpsStaleSeconds
          : DateTime.now().difference(lastAccepted).inSeconds;
      if (staleSec < _gpsStaleSeconds) return;
      final callbackSilentSec = lastCallback == null
          ? -1
          : DateTime.now().difference(lastCallback).inSeconds;
      _gpsStreamRestarts++;
      FileLogger.instance.log(
        '[GPS] 워치독: ${staleSec}초째 쓸만한 측위 없음 '
        '(마지막 콜백은 ${callbackSilentSec}초 전 = ${callbackSilentSec < 5 ? "콜백은 오는데 정확도 미달" : "콜백 자체가 끊김"}) '
        '→ 스트림 재시작 (누적 재시작=$_gpsStreamRestarts회)',
      );
      _lastAcceptedGpsAt = DateTime.now(); // 재시작 직후 연쇄 재시작 방지
      _lastGpsCallbackAt = DateTime.now();
      await _startGpsTracking();
    });
  }

  // 바퀴 판정: 시작 지점에서 40m 이상 멀어졌다가(아웃존) 다시 돌아와 "가장 가까워진
  // 지점(최근접점)을 지나 멀어지는" 순간을 1바퀴로 센다. 시작 지점은 이번 운동의 첫
  // GPS 픽스로 고정(일시정지/재개에도 유지).
  //
  // 고정 반경(18m) 방식이 아닌 이유는 위 _lapApproachMeters 주석 참고 — GPS 산포가
  // 반경보다 커지는 순간 바퀴가 통째로 멈춰버리는 구조적 문제가 있었음.
  // v17의 "방향전환(베어링) 확인" 게이트는 여전히 쓰지 않음(저속 조깅에서 베어링 잡음이
  // 실제 랩을 억제할 위험이 더 컸음). 중복 방지는 60초 최소 랩 간격이 담당.
  void _checkLapCompletion(
    LatLng point, {
    required double approachMeters,
    required double departMeters,
    required double accuracyMeters,
  }) {
    // ── 기준점은 "정확한 측위"로만 잡을 것 (2026-09-09) ─────────────────────
    // 9/9 로그: 러닝 시작 첫 측위가 acc=98.4m였는데 v28에서 랩 판정의 정확도
    // 게이트를 없애면서 그 포인트가 그대로 기준점이 됐음. 기준점이 실제 출발선에서
    // 약 30m 어긋난 채 고정되니, 매 바퀴 "최근접"이 실제로는 몇 m를 스쳐 지나가는데도
    // 30.4 / 30.5 / 29.0 / 30.5 / 29.8m로 일정하게 찍혔음(= 고정 오프셋의 증거).
    // 기준점만 정확도 게이트를 두고, 일단 잡힌 뒤의 판정에는 모든 포인트를 그대로 쓴다.
    final baroH = _barometer.relativeHeightM;
    // 층 이동(엘리베이터·계단): 첫 바퀴 전이고 아직 기준점 근처일 때만, 도착 10초 뒤
    // 정확한 측위로 기준점을 다시 잡는다 — 엘리베이터에서 내린 직후 좌표는 아직 집 쪽에 끌려 있음
    if (_lapStartPoint != null &&
        _lapCount == 0 &&
        !_hasLeftLapZone &&
        baroH != null &&
        _lapAnchorBaroH != null &&
        (baroH - _lapAnchorBaroH!).abs() >= _lapFloorChangeMeters) {
      FileLogger.instance.log(
        '[LAP] 층 이동 감지(${(baroH - _lapAnchorBaroH!).toStringAsFixed(1)}m) → '
        '${_lapReanchorWaitSeconds}초 뒤 기준점 다시 설정',
      );
      _lapStartPoint = null;
      _lapAnchorBaroH = baroH;
      _lapReanchorAfterSeconds = _seconds + _lapReanchorWaitSeconds;
    }
    if (_lapStartPoint == null) {
      if (_seconds < _lapReanchorAfterSeconds) return;
      if (accuracyMeters > _lapAnchorMaxAccuracyMeters) return;
      _lapStartPoint = point;
      _lapAnchorBaroH = baroH;
      _lapMaxAwayMeters = 0.0;
      FileLogger.instance.log(
        '[LAP] 기준점 설정 (acc=${accuracyMeters.toStringAsFixed(1)}m)',
      );
      _seedLapFromMemory(point, '기준점');
    }
    final distFromStart = Geolocator.distanceBetween(
      _lapStartPoint!.latitude, _lapStartPoint!.longitude,
      point.latitude, point.longitude,
    );
    if (distFromStart > _lapMaxAwayMeters) _lapMaxAwayMeters = distFromStart;

    // 1단계: 아직 시작점 근처라면, 충분히 멀어질 때까지 기다린다
    if (!_hasLeftLapZone) {
      if (distFromStart > _lapMinAwayMeters) {
        _hasLeftLapZone = true;
        _lapClosestSinceLeft = double.infinity;
        FileLogger.instance.log(
          '[LAP] 아웃존 진입 | 현재이격=${distFromStart.toStringAsFixed(1)}m '
          '최대이격=${_lapMaxAwayMeters.toStringAsFixed(1)}m '
          '경과=${_seconds - _lastLapSeconds}s 판정=대기',
        );
      }
      return;
    }

    // 2단계: 시작점 쪽으로 되돌아오는 중 — 가장 가까웠던 지점을 계속 갱신
    if (distFromStart <= approachMeters && distFromStart < _lapClosestSinceLeft) {
      _lapClosestSinceLeft = distFromStart;
      _lapClosestPoint = point;
      _lapClosestSeconds = _seconds;
      _lapClosestDistanceKm = _distanceKm;
      return;
    }

    // 아직 한 번도 접근 범위 안에 못 들어왔으면 계속 대기
    if (_lapClosestSinceLeft == double.infinity) return;
    // 최근접점에서 확실히 멀어지기 전까지는 아직 통과로 보지 않음
    if (distFromStart < _lapClosestSinceLeft + departMeters) return;

    // 3단계: 최근접점을 지나 다시 멀어짐 → 그 최근접 시점을 바퀴 완료로 기록
    final sinceLastLap = _lapClosestSeconds - _lastLapSeconds;
    final sinceLapMeters = (_lapClosestDistanceKm - _lastLapDistanceKm) * 1000.0;
    // 한 바퀴 거리를 배운 뒤에는 그 60%도 안 달렸는데 시작점을 "지나간" 것은 잡음으로 본다
    // (특히 부정확 구간에서 거리로 센 바퀴 직후 GPS가 돌아왔을 때의 중복 카운트 방지)
    // 2026-12-20: 직전 바퀴 이후 위치가 계속 정확했다면 이 규칙을 쓰지 않는다 — 사용자 원칙
    // "어디서든 출발한 지점에 도착하면 1바퀴". 잘못 배운 거리(1,384m)로 실제 통과를 버리던 문제
    final learned = _learnedLapMeters;
    if (learned != null && _lapIntervalHadUnreliableGps && sinceLapMeters < learned * 0.6) {
      FileLogger.instance.log(
        '[LAP] 통과 감지했으나 보류(거리 미달) | 최근접=${_lapClosestSinceLeft.toStringAsFixed(1)}m '
        '이번랩=${sinceLapMeters.toStringAsFixed(0)}m 학습랩=${learned.toStringAsFixed(0)}m',
      );
      _lapClosestSinceLeft = double.infinity;
      return;
    }
    if (sinceLastLap < _lapMinIntervalSeconds) {
      FileLogger.instance.log(
        '[LAP] 통과 감지했으나 보류(최소 랩 간격 미달) | '
        '최근접=${_lapClosestSinceLeft.toStringAsFixed(1)}m '
        '최대이격=${_lapMaxAwayMeters.toStringAsFixed(1)}m 경과=${sinceLastLap}s '
        '판정=보류(${_lapMinIntervalSeconds}s 필요)',
      );
      _lapClosestSinceLeft = double.infinity; // 이번 접근은 버리고 다음 접근을 다시 노림
      return;
    }

    FileLogger.instance.log(
      '[LAP] 바퀴 완료 | 최근접=${_lapClosestSinceLeft.toStringAsFixed(1)}m '
      '(현재이격=${distFromStart.toStringAsFixed(1)}m) '
      '최대이격=${_lapMaxAwayMeters.toStringAsFixed(1)}m 경과=${sinceLastLap}s '
      '판정=카운트(총 ${_lapCount + 1}바퀴)',
    );
    final lapPoint = _lapClosestPoint ?? point;
    final lapSeconds = _lapClosestSeconds;
    final lapDistanceKm = _lapClosestDistanceKm;
    setState(() {
      _lapCount++;
      _lapCompletionPoints.add(lapPoint);
      _lapSplitSeconds.add(lapSeconds);
      _lapSplitDistanceKm.add(lapDistanceKm);
    });
    // 첫 바퀴(출발~기준점 오차 포함)를 뺀, 구간 전체가 정확했던 랩만 한 바퀴 거리로 학습
    if (!_lapIntervalHadUnreliableGps &&
        _lapCount >= 2 &&
        sinceLapMeters > 100 &&
        sinceLapMeters < 2000) {
      _reliableLapMeters.add(sinceLapMeters);
      _saveLapMemory();
      FileLogger.instance.log(
        '[LAP] 한 바퀴 거리 학습 ${sinceLapMeters.toStringAsFixed(0)}m '
        '(비슷한 바퀴 중앙값=${consistentLapMeters(_reliableLapMeters)?.toStringAsFixed(0) ?? "아직 없음"}, '
        '표본 ${_reliableLapMeters.length}개)',
      );
    }
    _lastLapSeconds = lapSeconds;
    _lastLapDistanceKm = lapDistanceKm;
    _lapIntervalHadUnreliableGps = accuracyMeters > _gpsReliableAccuracyMeters;
    _lapMaxAwayMeters = distFromStart;
    _lapClosestSinceLeft = double.infinity;
    // 이미 시작점에서 멀어지는 중이므로, 아웃존 판정을 다시 거치게 두면 된다
    _hasLeftLapZone = distFromStart > _lapMinAwayMeters;
  }

  // 좌표가 부정확한 동안의 바퀴 판정 — 40~98m 오차 좌표로는 시작점을 지났는지 알 수 없어
  // 9/10에 62~119초 간격의 가짜 바퀴가 7개 찍혔음. 대신 GPS가 좋던 랩에서 배운 한 바퀴
  // 거리를 (걸음 기반으로 정확해진) 누적거리가 채울 때마다 한 바퀴로 센다.
  void _checkDistanceLap(double lapMeters) {
    final sinceMeters = (_distanceKm - _lastLapDistanceKm) * 1000.0;
    if (sinceMeters < lapMeters) return;
    // 남는 거리는 다음 바퀴로 넘겨 누적 오차가 쌓이지 않게 함
    final lapDistanceKm = _lastLapDistanceKm + lapMeters / 1000.0;
    final lapSeconds = _seconds;
    FileLogger.instance.log(
      '[LAP] 바퀴 완료(거리 기반, 위치 부정확) | 이번랩=${sinceMeters.toStringAsFixed(0)}m '
      '학습랩=${lapMeters.toStringAsFixed(0)}m 경과=${lapSeconds - _lastLapSeconds}s '
      '판정=카운트(총 ${_lapCount + 1}바퀴)',
    );
    setState(() {
      _lapCount++;
      _lapCompletionPoints.add(_lapStartPoint ?? _emaPoint ?? _mapCenter);
      _lapSplitSeconds.add(lapSeconds);
      _lapSplitDistanceKm.add(lapDistanceKm);
    });
    _lastLapSeconds = lapSeconds;
    _lastLapDistanceKm = lapDistanceKm;
    _lapIntervalHadUnreliableGps = true;
    _lapMaxAwayMeters = 0.0;
    _lapClosestSinceLeft = double.infinity;
    // 위치가 돌아오면 다시 40m 아웃존부터 거치게 함 (중복은 위의 거리 60% 조건이 막음)
    _hasLeftLapZone = false;
  }

  void _announceWorkoutStart() {
    final goalPart = _s.goalType == GoalType.distance
        ? '목표 거리 ${_s.targetDistanceKm.toStringAsFixed(1)}킬로미터'
        : '목표 시간 ${_s.targetTimeMinutes}분';
    _tts.speak(
        '$goalPart, 페이스 ${_s.paceMinutes}분 ${_s.paceSeconds}초로 슬로우 조깅을 시작합니다.');
  }

  void _pauseWorkout() {
    _workoutTimer?.cancel();
    _workoutTimer = null;
    _positionSub?.cancel();
    _positionSub = null;
    _gpsWatchdogTimer?.cancel();
    _gpsWatchdogTimer = null;
    _accelSub?.cancel();
    _accelSub = null;
    _cadenceDiagnosticTimer?.cancel();
    _snapshotTimer?.cancel();
    _metronome.stop();
    _applyWakelock(false);
    // 일시정지 상태로 앱이 죽어도 복구되도록 이 시점 상태를 저장
    _saveSnapshot();
    setState(() => _workoutState = WorkoutState.paused);
  }

  void _resumeWorkout() {
    setState(() => _workoutState = WorkoutState.running);
    _applyWakelock(true);
    if (_s.metronomeEnabled) _metronome.start(_s.bpm, playImmediately: false);
    _lastGpsPoint = null;
    _lastGpsTime = null;
    _emaPoint = null;
    _prevCallbackReliable = false;
    _lastGpsFixAccuracy = 999.0;
    _gpsRejectStreak = 0;
    _gpsRejectStreakStart = null;
    _vehicle.reset();
    _startGpsTracking();
    _startStepDetection();
    _launchTimer();
    _startSnapshotTimer();
  }

  void _stopWorkout() {
    _workoutTimer?.cancel();
    _workoutTimer = null;
    _positionSub?.cancel();
    _positionSub = null;
    _gpsWatchdogTimer?.cancel();
    _gpsWatchdogTimer = null;
    _accelSub?.cancel();
    _accelSub = null;
    _cadenceDiagnosticTimer?.cancel();
    _snapshotTimer?.cancel();
    _metronome.stop();
    _applyWakelock(false);
    _barometer.stop();
    _strideModel.save();
    setState(() => _workoutState = WorkoutState.idle);
    _announceWorkoutSummary();
    // 정상 종료로 DB에 저장되므로 복구용 스냅샷은 더 이상 필요 없음
    _workoutStartedAt = null;
    WorkoutSnapshot.clear();
    _saveToDb();
    _showFinishThenSummary();
    // 운동 종료 직후 로그가 파일에 확실히 반영되도록 즉시 flush
    // (평소엔 3초 주기 버퍼링이라, 종료 직후 바로 공유하면 최신 로그가 누락될 수 있음)
    FileLogger.instance.flushNow();
  }

  // 목표 대비 진행률 (0 = 출발, 1 이상 = 달성). 테두리 달리기의 달팽이 위치에 씀
  double get _goalProgress {
    if (_s.goalType == GoalType.distance) {
      return _s.targetDistanceKm > 0 ? _distanceKm / _s.targetDistanceKm : 0;
    }
    final goalSeconds = _s.targetTimeMinutes * 60;
    return goalSeconds > 0 ? _seconds / goalSeconds : 0;
  }

  // 테두리 달팽이가 간 정도. 거리 목표는 거리 그대로라 서 있으면 저절로 멈춤.
  // 시간 목표는 거리가 늘고 있던 시간만 세어, 서 있는 동안에는 제자리 달리기를 함.
  // 목표 시간이 다 되면(달성) 서 있었더라도 가슴줄 앞으로 감.
  double get _snailProgress {
    if (_s.goalType == GoalType.distance || _goalProgress >= 1) return _goalProgress;
    final goalSeconds = _s.targetTimeMinutes * 60;
    return goalSeconds > 0 ? _movingClock.seconds / goalSeconds : 0;
  }

  // 목표를 달성했으면 가슴줄을 끊고 크게 춤추는 장면을 먼저 보여 준 뒤 결과 팝업을 띄움.
  // 달성하지 못했으면 큰 장면 없이 바로 결과 팝업(아쉬워하는 모습을 화면 가득 보이지 않게)
  Future<void> _showFinishThenSummary() async {
    if (_goalProgress >= 1 && mounted) {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (ctx, _, __) => FinishScene(onDone: () => Navigator.of(ctx).pop()),
      );
    }
    if (mounted) _showSummaryDialog();
  }

  void _announceWorkoutSummary() {
    _tts.speak(_buildFullSummary(prefix: '운동을 종료합니다. '));
  }

  Future<void> _saveToDb() async {
    if (_distanceKm < 0.01 || _seconds < 5) return;
    final record = WorkoutRecord(
      date: DateTime.now(),
      distanceKm: _distanceKm,
      durationSeconds: _seconds,
      avgPaceSecPerKm: _seconds / _distanceKm,
      avgCadence: _avgCadenceSpm,
      totalSteps: _totalSteps,
      lapCount: _lapCount,
      caloriesBurned: _calculateCalories(),
      weatherTempC: _workoutStartWeather?.tempC,
      weatherHumidity: _workoutStartWeather?.humidity,
      weatherPrecipitationPercent: _workoutStartWeather?.precipitationPercent,
      routePoints: List<LatLng>.from(_routePoints),
      lapCompletionPoints: List<LatLng>.from(_lapCompletionPoints),
      lapSplitSeconds: List<int>.from(_lapSplitSeconds),
      lapSplitDistanceKm: List<double>.from(_lapSplitDistanceKm),
      routeAltitudes: List<double?>.from(_routeAltitudes),
      routeBaroHeights: List<double?>.from(_routeBaroHeights),
    );
    await DatabaseService.instance.insertWorkout(record);
    _loadStreak();
  }

  void _launchTimer() {
    _workoutTimer?.cancel();
    _workoutTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() {
        _seconds++;
        _movingClock.tick(_distanceKm);
        // 이 1초 구간에 실제로 걸음이 감지되고 있었는지 기록 — 평균 케이던스의 분모로 씀
        if (_liveCadenceSpm > 0) _cadenceActiveSeconds++;
      });
    });
  }

  static const _stretchParts = ['종아리', '허벅지', '무릎', '허리', '발목'];

  Future<void> _openStretchYoutube(List<String> parts) async {
    final query = Uri.encodeComponent('김병곤 ${parts.join(' ')} 스트레칭');
    final uri = Uri.parse('https://www.youtube.com/results?search_query=$query');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _resetWorkout() {
    setState(() {
      _distanceKm = 0.0;
      _seconds = 0;
      _movingClock.reset();
      _lastAnnouncedKm = 0;
      _lapStartSeconds = 0;
      _halfAnnounced = false;
      _goalAnnounced = false;
      _mainDisplayMode = 0;
      _totalSteps = 0;
      _lapStepsAtLastKm = 0;
      _lastStepAt = null;
      _recentStepTimestamps.clear();
      _routePoints.clear();
      _routeAltitudes.clear();
      _routeBaroHeights.clear();
      _emaPoint = null;
      _lapStartPoint = null;
      _lapAnchorBaroH = null;
      _lapReanchorAfterSeconds = 0;
      _lapCount = 0;
      _hasLeftLapZone = false;
      _lapCompletionPoints.clear();
      _lapSplitSeconds.clear();
      _lapSplitDistanceKm.clear();
      _lapMaxAwayMeters = 0.0;
      _lastLapSeconds = 0;
      _gpsRejectedTotal = 0;
      _gpsAcceptedTotal = 0;
      _cadenceActiveSeconds = 0;
    });
  }

  void _checkAudioGuide() {
    final km = _distanceKm.floor();
    if (km > 0 && km > _lastAnnouncedKm) {
      final lapSec = _seconds - _lapStartSeconds;
      final lapSteps = _totalSteps - _lapStepsAtLastKm;
      _lapStartSeconds = _seconds;
      _lapStepsAtLastKm = _totalSteps;
      _lastAnnouncedKm = km;
      final cadence = _cadenceSpm(lapSteps, lapSec);
      _tts.speak(
        '$km킬로미터 지점입니다. '
        '총 거리 ${_distanceKm.toStringAsFixed(2)}킬로미터, '
        '총 시간 ${_fmtMinSec(_seconds)}, '
        '이번 1킬로미터 구간 시간 ${_fmtMinSec(lapSec)}, '
        '케이던스 분당 $cadence걸음.',
      );
    }
    if (!_halfAnnounced && _distanceKm >= _s.targetDistanceKm * 0.5) {
      _halfAnnounced = true;
      _tts.speak(_buildFullSummary(
        prefix: '목표의 절반인 ${(_s.targetDistanceKm / 2).toStringAsFixed(1)}킬로미터를 지났습니다. ',
      ));
    }
    if (!_goalAnnounced && _distanceKm >= _s.targetDistanceKm) {
      _goalAnnounced = true;
      _tts.speak(_buildFullSummary(prefix: '목표 거리에 도달했습니다. 운동은 계속됩니다. '));
    }
  }

  // 누적 거리/시간/평균 페이스/평균 케이던스를 종합한 안내 문구
  String _buildFullSummary({String prefix = ''}) {
    final cadence = _avgCadenceSpm;
    final paceStr = _distanceKm >= 0.01
        ? ', 평균 페이스 ${_fmtMinSec(_seconds / _distanceKm)}'
        : '';
    return '$prefix'
        '총 거리 ${_distanceKm.toStringAsFixed(2)}킬로미터, '
        '총 시간 ${_fmtMinSec(_seconds)}$paceStr, '
        '평균 케이던스 분당 $cadence걸음이었습니다.';
  }

  // ── 다이얼로그 ────────────────────────────────────────────────────────────────

  void _showGoalSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _GoalSheet(
        settings: _s,
        onConfirm: () {
          widget.onSettingsChanged();
          Navigator.pop(context);
          setState(() {});
        },
      ),
    );
  }

  void _showSummaryDialog() {
    final dist = _distanceKm.toStringAsFixed(2);
    final time = _formattedTime;
    final pace = _avgPaceDisplay;
    final selected = <String>{};
    // 목표 달성 여부: 응원 / 아쉬워함 달팽이 선택용
    final achieved = _s.goalType == GoalType.distance
        ? _distanceKm >= _s.targetDistanceKm
        : _seconds >= _s.targetTimeMinutes * 60;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setDlgState) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: ClayCard(
            radius: 32,
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 14),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: SnailAnimation(
                      kind: achieved ? SnailKind.cheer : SnailKind.fail,
                      bodyHeight: 96,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    achieved ? "목표 달성!" : "오늘도 수고했어요",
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 22, fontWeight: FontWeight.w800, color: Tokens.ink),
                  ),
                  if (!achieved)
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text(
                        "내일 또 같이 달려요",
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, color: Tokens.inkMuted),
                      ),
                    ),
                  const SizedBox(height: 14),
                  _summaryRow("거리", "$dist km"),
                  _summaryRow("시간", time),
                  _summaryRow("평균 페이스", "$pace /km"),
                  const SizedBox(height: 12),
                  Divider(color: Tokens.ink.withValues(alpha: 0.12)),
                  const SizedBox(height: 8),
                  const Text(
                    "불편한 부위가 있나요?",
                    style: TextStyle(fontSize: 13, color: Tokens.inkMuted),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _stretchParts.map((part) {
                      final on = selected.contains(part);
                      return GestureDetector(
                        onTap: () => setDlgState(() {
                          if (on) { selected.remove(part); } else { selected.add(part); }
                        }),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                          decoration: BoxDecoration(
                            color: on ? Tokens.coralFace : Colors.transparent,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                                color: on ? Tokens.coralFace : Tokens.ink.withValues(alpha: 0.24)),
                          ),
                          child: Text(
                            part,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: on ? FontWeight.w700 : FontWeight.w400,
                              color: on ? Tokens.ink : Tokens.inkMuted,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  if (selected.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        side: const BorderSide(color: Tokens.coralFace, width: 1.5),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: () => _openStretchYoutube(selected.toList()),
                      icon: const Icon(Icons.play_circle_outline, size: 18, color: Tokens.coralText),
                      label: const Text("김병곤 스트레칭 보기",
                          style: TextStyle(color: Tokens.coralText)),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Center(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        Navigator.pop(context);
                        _resetWorkout();
                      },
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          gradient: ClayStyle.coralFace,
                          boxShadow: ClayStyle.coralShadow,
                          border: Border.all(color: const Color(0x8CFFFFFF), width: 1.2),
                        ),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 48, vertical: 14),
                          child: Text("확인",
                              style: TextStyle(
                                  fontSize: 17, fontWeight: FontWeight.w800, color: Tokens.ink)),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── 헬퍼 ─────────────────────────────────────────────────────────────────────

  // 운동 중 중앙 큰 숫자에 표시할 값 (탭으로 순환되는 모드에 따라 결정)
  String get _mainDisplayValue {
    switch (_mainDisplayMode) {
      case 1:
        return _formattedTime;
      case 2:
        return '$_liveCadenceSpm';
      case 3:
        return _calculateCalories().toStringAsFixed(0);
      case 4:
        return '$_lapCount';
      case 5:
        return _formatSteps(_totalSteps);
      default:
        return _distanceKm.toStringAsFixed(2);
    }
  }

  String get _formattedTime {
    final m = _seconds ~/ 60, s = _seconds % 60;
    return "${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}";
  }

  // 2860 -> "2,860" (천 단위 구분) — 큰 숫자를 한눈에 읽히게
  static String _formatSteps(int steps) {
    final digits = steps.toString();
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
      buf.write(digits[i]);
    }
    return buf.toString();
  }

  String get _avgPaceDisplay {
    if (_distanceKm < 0.01) return "--'--\"";
    final ps = _seconds / _distanceKm;
    final m = ps ~/ 60, s = ps.toInt() % 60;
    return "$m'${s.toString().padLeft(2, '0')}\"";
  }

  // ── build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final Widget screen;
    switch (_workoutState) {
      case WorkoutState.idle:
        screen = _buildPreRunScreen();
        break;
      case WorkoutState.countdown:
        screen = _buildCountdownScreen();
        break;
      case WorkoutState.running:
      case WorkoutState.paused:
        screen = _buildRunningScreen();
        break;
    }

    // 운동이 진행 중일 때만 뒤로가기를 가로챔 — 예전엔 뒤로가기 한 번에 앱이 즉시
    // 종료되면서 그때까지의 세션이 통째로 사라졌음. 대기 상태에서는 기존 동작 유지.
    // IndexedStack이라 이력/설정 탭을 보고 있어도 이 위젯이 트리에 남아 있어 함께 보호됨
    final workoutActive = _workoutState != WorkoutState.idle;
    return PopScope(
      canPop: !workoutActive,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _confirmExitDuringWorkout();
      },
      child: screen,
    );
  }

  // ┌────────────────────────────────────────────────────────┐
  // │  1. 시작 전 화면 — 테마 배경색, 지도 없음               │
  // └────────────────────────────────────────────────────────┘
  Widget _buildPreRunScreen() {
    return PreRunView(
      placeText: _weatherLoading
          ? '위치 확인 중...'
          : '${_weather?.fetchedAtText ?? ''}${_locationName != null ? ' · $_locationName' : ''}',
      weather: _weatherLoading ? null : _weather,
      weatherFallbackText: _weatherLoading ? '날씨 확인 중...' : '날씨 정보 없음',
      isDistanceGoal: _s.goalType == GoalType.distance,
      goalValueText: _s.goalType == GoalType.distance
          ? _s.targetDistanceKm.toStringAsFixed(1)
          : '${_s.targetTimeMinutes}',
      paceText: (_s.paceMinutes == 0 && _s.paceSeconds == 0)
          ? '--'
          : "${_s.paceMinutes}'${_s.paceSeconds.toString().padLeft(2, '0')}\"/km",
      bpm: _s.bpm,
      streakDays: _streakDays,
      onGoalTap: _showGoalSheet,
      onStart: _startCountdown,
      // 백그라운드 위치 권한 경고 — 이게 "항상 허용"이 아니면 화면이 꺼지는 순간
      // 위치 스트림이 끊겨 거리가 통째로 유실됨(v17까지의 -7.9~-54.7% 오차 원인)
      permissionBanner: _hasAlwaysLocation ? null : _buildPermissionBanner(),
    );
  }

  // ┌────────────────────────────────────────────────────────┐
  // │  2. 카운트다운 화면 — 검정 배경, 3·2·1                   │
  // └────────────────────────────────────────────────────────┘
  Widget _buildCountdownScreen() {
    return Scaffold(
      backgroundColor: _s.preset.background,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (child, anim) => ScaleTransition(
                scale: Tween<double>(begin: 0.4, end: 1.0).animate(
                  CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
                ),
                child: FadeTransition(opacity: anim, child: child),
              ),
              child: Text(
                '$_countdownValue',
                key: ValueKey(_countdownValue),
                style: TextStyle(
                  fontSize: 200,
                  fontWeight: FontWeight.w900,
                  color: _s.preset.onBackground,
                  height: 1.0,
                ),
              ),
            ),
            const SizedBox(height: 36),
            Text(
              '준비...',
              style: TextStyle(
                fontSize: 20,
                color: _s.preset.onBackgroundMuted,
                letterSpacing: 6,
                fontWeight: FontWeight.w300,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ┌────────────────────────────────────────────────────────┐
  // │  3. 주행 중 화면 — 지도 배경 + 테마 오버레이             │
  // └────────────────────────────────────────────────────────┘
  Widget _buildRunningScreen() {
    final isPaused = _workoutState == WorkoutState.paused;

    return Scaffold(
      body: Stack(
        children: [
          // ── 배경: 다크 지도 (주행 시작 후에만 렌더링) ───────
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: _mapCenter,
              initialZoom: 15.5,
              interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
            ),
            children: [
              // 채도를 낮춰 점토 경로선이 도드라지게 함
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'snail_running',
                tileBuilder: (context, tileWidget, tile) => ColorFiltered(
                  colorFilter: kMutedMapFilter,
                  child: tileWidget,
                ),
              ),
              if (_routePoints.length > 1)
                PolylineLayer(polylines: buildClayRoutePolylines(_routePoints)),
              if (_routePoints.length > 1)
                MarkerLayer(
                  markers: [
                    for (final m in computeKmMarkers(_routePoints))
                      Marker(
                        point: m.point,
                        width: 36,
                        height: 20,
                        child: buildKmMarkerChip(m.km, _s.accent),
                      ),
                  ],
                ),
              if (_lapCompletionPoints.isNotEmpty)
                MarkerLayer(
                  markers: [
                    for (var i = 0; i < _lapCompletionPoints.length; i++)
                      Marker(
                        point: _lapCompletionPoints[i],
                        width: 34,
                        height: 20,
                        child: buildLapMarkerChip(i + 1, _s.accent),
                      ),
                  ],
                ),
              if (_hasLocation)
                MarkerLayer(
                  markers: [
                    Marker(
                      point: _mapCenter,
                      width: 28,
                      height: 28,
                      child: buildLiveLocationMarker(_s.accent),
                    ),
                  ],
                ),
            ],
          ),

          // ── 크림 덮개 (지도가 은은하게 비침, 위·아래는 글자 대비를 위해 더 진하게) ──
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Tokens.bg.withValues(alpha: 0.88),
                  Tokens.bg.withValues(alpha: 0.72),
                  Tokens.bg.withValues(alpha: 0.90),
                ],
                stops: const [0.0, 0.5, 1.0],
              ),
            ),
          ),

          // ── UI 콘텐츠 ────────────────────────────────────────
          // 화면 둘레에 길을 내고 달팽이가 목표 진행률만큼 그 길을 달림. 안쪽 내용은 길 폭만큼 들어감
          SafeArea(
            child: BorderTrack(
              progress: _snailProgress,
              paused: isPaused,
              child: Column(
              children: [
                // ── 상단 메트릭 3개 ──────────────────────────────
                _buildMetricsRow(),

                // ── 메트로놈 즉시 ON/OFF ─────────────────────────
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: _buildMetronomeToggle(),
                ),

                // ── 중앙: 거리 (가장 크고 굵게) ──────────────────
                Expanded(
                  child: Center(
                    // 길을 낸 만큼 자리가 줄어, 좁거나 짧은 화면에서는 가운데 묶음 전체를 비율로 줄임
                    child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isPaused) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
                            decoration: BoxDecoration(
                              color: _s.preset.accent.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color: _s.preset.accent.withValues(alpha: 0.35)),
                            ),
                            child: Text(
                              "일시정지",
                              style: TextStyle(
                                  color: Tokens.ink,
                                  fontSize: 12,
                                  letterSpacing: 3),
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                        GestureDetector(
                          onTap: _cycleMainDisplay,
                          behavior: HitTestBehavior.opaque,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _mainDisplayValue,
                                style: TextStyle(
                                  fontSize: 100,
                                  fontWeight: FontWeight.w800,
                                  color: Tokens.ink,
                                  letterSpacing: -5,
                                  height: 1.0,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _mainDisplayLabels[_mainDisplayMode],
                                style: TextStyle(
                                  fontSize: 22,
                                  color: Tokens.inkSoft,
                                  letterSpacing: 10,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                              const SizedBox(height: 14),
                              // 현재 표시 모드 인디케이터 (거리/시간/BPM 중 어디인지)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: List.generate(_mainDisplayLabels.length, (i) {
                                  final active = i == _mainDisplayMode;
                                  return AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    margin: const EdgeInsets.symmetric(horizontal: 3),
                                    width: active ? 16 : 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: active
                                          ? _s.preset.accent
                                          : _s.preset.onRun.withValues(alpha: 0.25),
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  );
                                }),
                              ),
                            ],
                          ),
                        ),
                        // 목표를 넘겨 달팽이가 가슴줄 앞에서 제자리로 달리는 동안의 안내
                        if (_goalProgress >= 1)
                          Container(
                            margin: const EdgeInsets.only(top: 14),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                            decoration: BoxDecoration(
                              color: Tokens.warnFace,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: const Text(
                              '목표 달성! 계속 달리는 중',
                              style: TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w600, color: Tokens.warnText),
                            ),
                          ),
                      ],
                    ),
                    ),
                  ),
                ),

                // ── 하단 컨트롤 ─────────────────────────────────
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: isPaused ? _buildPausedControls() : _buildRunningControl(),
                ),
                // ── 지도 출처 표시 ─────────────────────────────────
                // 배경 지도 타일이 OpenStreetMap 데이터라 표기가 이용 조건임.
                // FlutterMap 안에 넣으면 위의 그라디언트 오버레이(알파 0.9)에 가려지므로
                // 오버레이보다 위인 이 자리(버튼 아래, 테두리 길 바로 안쪽)에 둔다
                const Padding(
                  padding: EdgeInsets.only(bottom: 4),
                  child: Text(
                    '지도 © OpenStreetMap contributors',
                    style: TextStyle(fontSize: 10, color: Tokens.inkMuted),
                  ),
                ),
              ],
              ),
            ),
          ),

          // ── 시작 직후: 달팽이가 크게 튀어나왔다가 출발 깃발로 내려앉는 장면 ──
          if (_showStartPop)
            Positioned.fill(
              child: StartPopScene(
                onDone: () {
                  if (mounted) setState(() => _showStartPop = false);
                },
              ),
            ),
        ],
      ),
    );
  }

  // "항상 허용"이 아닐 때 시작 화면 상단에 띄우는 경고 + 설정 앱 딥링크
  Widget _buildPermissionBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: Tokens.warnFace.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Tokens.warnText.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Tokens.warnText, size: 20),
          const SizedBox(width: 8),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '위치를 "항상 허용"으로 바꿔주세요',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Tokens.ink),
                ),
                SizedBox(height: 2),
                Text(
                  '화면이 꺼지면 거리 기록이 끊깁니다',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Tokens.inkSoft),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () => Geolocator.openAppSettings(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Tokens.coralFace,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                '설정 열기',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Tokens.ink),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricsRow() {
    return Padding(
      // 테두리 길 안쪽이라 좌우 여백은 작게 둠
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
      child: ClayCard(
        radius: 24,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        child: Row(
          children: [
            Expanded(child: _metricItem('페이스', _avgPaceDisplay)),
            Container(width: 1, height: 32, color: Tokens.ink.withValues(alpha: 0.12)),
            Expanded(child: _metricItem('BPM', '${_s.bpm}')),
            Container(width: 1, height: 32, color: Tokens.ink.withValues(alpha: 0.12)),
            Expanded(child: _metricItem('시간', _formattedTime)),
          ],
        ),
      ),
    );
  }

  // 러닝 중 화면에 얹는 메트로놈 ON/OFF 칩 — 탭 한 번으로 즉시 반영
  Widget _buildMetronomeToggle() {
    final on = _s.metronomeEnabled;
    final onRun = _s.preset.onRun;
    return GestureDetector(
      onTap: _toggleMetronome,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: Tokens.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: on
                ? _s.preset.accent.withValues(alpha: 0.55)
                : onRun.withValues(alpha: 0.25),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              on ? Icons.music_note_rounded : Icons.music_off_rounded,
              size: 15,
              color: on ? Tokens.coralText : Tokens.inkSoft,
            ),
            const SizedBox(width: 6),
            Text(
              on ? '메트로놈 ${_s.bpm}' : '메트로놈 꺼짐',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: on ? Tokens.ink : Tokens.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metricItem(String label, String value) {
    return Column(
      children: [
        Text(label,
            style: TextStyle(
                fontSize: 11,
                color: Tokens.inkSoft,
                letterSpacing: 1)),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value,
              style: TextStyle(
                fontSize: 19,
                color: Tokens.ink,
                fontWeight: FontWeight.w600,
              )),
        ),
      ],
    );
  }

  // 주행 중: 일시정지 버튼만
  Widget _buildRunningControl() {
    return ClayImageButton(
      asset: 'assets/ui/btn_pause.webp',
      size: 88,
      label: '일시정지',
      onTap: _pauseWorkout,
    );
  }

  // 일시정지 중: 정지(좌) + 재개(우)
  Widget _buildPausedControls() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        ClayImageButton(
          asset: 'assets/ui/btn_stop.webp',
          size: 76,
          label: '정지',
          onTap: _stopWorkout,
        ),
        const SizedBox(width: 40),
        ClayImageButton(
          asset: 'assets/ui/btn_resume.webp',
          size: 88,
          label: '재개',
          onTap: _resumeWorkout,
        ),
      ],
    );
  }

  Widget _summaryRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(color: Tokens.inkMuted, fontSize: 15)),
        Text(value,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Tokens.ink)),
      ],
    ),
  );
}

// ┌────────────────────────────────────────────────────────────┐
// │  4. 목표 설정 바텀시트 — 거리/시간 선택, 숫자 크게           │
// └────────────────────────────────────────────────────────────┘
class _GoalSheet extends StatefulWidget {
  final AppSettings settings;
  final VoidCallback onConfirm;

  const _GoalSheet({required this.settings, required this.onConfirm});

  @override
  State<_GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends State<_GoalSheet> {
  late GoalType _goalType;
  late double _distance;
  late int _timeMinutes;

  AppSettings get _s => widget.settings;

  @override
  void initState() {
    super.initState();
    _goalType = _s.goalType;
    _distance = _s.targetDistanceKm;
    _timeMinutes = _s.targetTimeMinutes;
  }

  String get _estimatedTime {
    final totalSec = (_distance * (_s.paceMinutes * 60 + _s.paceSeconds)).round();
    final m = totalSec ~/ 60;
    return m == 0 ? '1분 미만' : '$m분';
  }

  void _confirm() {
    _s.goalType = _goalType;
    _s.targetDistanceKm = _distance;
    _s.targetTimeMinutes = _timeMinutes;
    widget.onConfirm();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: widget.settings.preset.sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        top: 16,
        left: 24,
        right: 24,
        bottom: MediaQuery.of(context).viewInsets.bottom + 36,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 드래그 핸들
          Container(
            width: 40, height: 4,
            decoration: BoxDecoration(
              color: widget.settings.preset.onBackground.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 24),

          Text(
            "목표 설정",
            style: TextStyle(
                fontSize: 20, fontWeight: FontWeight.w700, color: widget.settings.preset.onBackground),
          ),
          const SizedBox(height: 24),

          // 거리 / 시간 토글
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: widget.settings.preset.surface,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                _typeChip("거리", GoalType.distance),
                _typeChip("시간", GoalType.time),
              ],
            ),
          ),
          const SizedBox(height: 40),

          // 숫자 증감
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _adjBtn(Icons.remove_rounded, () {
                setState(() {
                  if (_goalType == GoalType.distance) {
                    _distance = ((_distance * 10 - 1) / 10).clamp(0.1, 100.0);
                  } else {
                    _timeMinutes = (_timeMinutes - 5).clamp(5, 300);
                  }
                });
              }),
              const SizedBox(width: 28),
              Column(
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 150),
                    transitionBuilder: (child, anim) =>
                        FadeTransition(opacity: anim, child: child),
                    child: Text(
                      _goalType == GoalType.distance
                          ? _distance.toStringAsFixed(1)
                          : '$_timeMinutes',
                      key: ValueKey(
                          _goalType == GoalType.distance ? _distance : _timeMinutes),
                      style: TextStyle(
                        fontSize: 80,
                        fontWeight: FontWeight.w800,
                        color: widget.settings.preset.onBackground,
                        height: 1.0,
                      ),
                    ),
                  ),
                  Text(
                    _goalType == GoalType.distance ? 'km' : '분',
                    style: TextStyle(
                      fontSize: 18,
                      color: widget.settings.preset.grey,
                      letterSpacing: 3,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 28),
              _adjBtn(Icons.add_rounded, () {
                setState(() {
                  if (_goalType == GoalType.distance) {
                    _distance = ((_distance * 10 + 1) / 10).clamp(0.1, 100.0);
                  } else {
                    _timeMinutes = (_timeMinutes + 5).clamp(5, 300);
                  }
                });
              }),
            ],
          ),
          const SizedBox(height: 16),

          // 예상 시간
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: _goalType == GoalType.distance
                ? Text(
                    "예상 운동 시간: $_estimatedTime",
                    key: const ValueKey('dist'),
                    style: TextStyle(
                        fontSize: 14, color: widget.settings.preset.grey),
                  )
                : Text(
                    "목표 시간까지 운동이 계속됩니다",
                    key: const ValueKey('time'),
                    style: TextStyle(
                        fontSize: 14, color: widget.settings.preset.grey),
                  ),
          ),
          const SizedBox(height: 32),

          // 확인 버튼
          SizedBox(
            width: double.infinity,
            height: 54,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: widget.settings.accent,
                foregroundColor: Tokens.ink,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                elevation: 0,
              ),
              onPressed: _confirm,
              child: const Text(
                "확인",
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _typeChip(String label, GoalType type) {
    final selected = _goalType == type;
    final accent = widget.settings.accent;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _goalType = type),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            color: selected ? accent : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: selected ? Tokens.ink : widget.settings.preset.grey,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
              fontSize: 15,
            ),
          ),
        ),
      ),
    );
  }

  Widget _adjBtn(IconData icon, VoidCallback onTap) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: widget.settings.preset.surface,
        shape: BoxShape.circle,
      ),
      child: Center(child: Icon(icon, color: widget.settings.preset.onSurface, size: 28)),
    ),
  );
}
