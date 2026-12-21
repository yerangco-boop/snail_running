// 화면 켬/끔과 무관하게 같은 측정값을 내기 위한 순수 판정 함수 모음 (2026-10-27).
// 화면 상태·GPS 상태에 의존하지 않도록 입력값만으로 판정하게 분리해 단위 테스트가 가능하다.

import 'dart:math' as math;

/// 이전 좌표 → 이번 좌표 이동이 GPS 튐인지 판정한다.
/// - 순간 속도가 [maxSpeedKmh]를 넘거나
/// - 보폭을 아는 상태에서, 그 사이 걸음 수(+초당 1.5m 여유+3m)로 설명되지 않는 이동이면 튐.
/// 2026-10-27 로그: 화면을 켠 러닝에서도 정확도 5~15m인데 1초에 10~27m(시속 37~74km)
/// 이동으로 찍히는 값이 러닝당 5~9번 있었고, 거리는 상한으로 막았지만 지도 경로선에는 그대로 그려졌다.
bool isGpsSpike({
  required double meters,
  required double elapsedSec,
  required int stepsDelta,
  double? strideMeters,
  double maxSpeedKmh = 25.0,
}) {
  if (elapsedSec <= 0) return false;
  final speedKmh = meters / elapsedSec * 3.6;
  if (speedKmh > maxSpeedKmh) return true;
  if (strideMeters != null) {
    final explained = stepsDelta * strideMeters * 1.6 + 1.5 * elapsedSec + 3.0;
    if (meters > explained) return true;
  }
  return false;
}

/// 가속도 센서는 살아 있는데 걸음이 한동안 없으면 "제자리"로 본다.
/// 제자리의 GPS 흔들림(수 m)이 거리로 쌓이는 것을 막는다 (책상 위 0.01km).
bool isStationary({required bool accelAlive, required bool stepsAlive}) =>
    accelAlive && !stepsAlive;

/// 걸음 수로 설명할 수 있는 최대 이동거리(m). 보폭을 모를 때 GPS 값이
/// 걸음 수에 비해 터무니없이 부풀지 않도록 거는 상한.
/// 2026-10-27 10/23 로그: 걸음당 1.1~1.5m(케이던스 105spm)로 부풀었음.
double stepBoundMeters(int stepsDelta, {double maxStrideMeters = 1.2}) =>
    stepsDelta * maxStrideMeters + 2.0;

/// 출발점에서 이만큼 떨어진 곳이 한 바퀴 [lapMeters]짜리 코스 위일 수 있는지.
/// 출발점을 지나는 닫힌 길에서는 출발점에서 직선으로 반 바퀴 길이보다 멀어질 수 없으므로,
/// 위치 오차([accuracyMeters])를 빼고도 그보다 멀면 코스를 벗어난 것이다.
/// 2026-12-03 기록: 코스를 떠나 차로 3km를 가는 동안 "한 바퀴 거리(309m)마다 한 바퀴"가 12번 세어졌음.
bool canBeOnLapCourse({
  required double distFromStartMeters,
  required double accuracyMeters,
  required double lapMeters,
}) =>
    distFromStartMeters - accuracyMeters <= lapMeters / 2;

/// 여러 바퀴 거리 중 서로 비슷한(±[tolerance]) 것이 [minCount]개 이상 모인 묶음의 중앙값.
/// 그런 묶음이 없으면 null — 한 번뿐인 거리는 "이 코스의 한 바퀴"로 믿지 않는다.
/// 2026-12-15 기록: 코스 밖에 다녀온 1,384m짜리 바퀴 하나가 한 바퀴 거리로 학습·저장되어,
/// 그 뒤 사흘 동안 240m마다 지나간 출발점 통과가 "60% 미달"로 버려졌다(실제 7→2, 10→4바퀴).
double? consistentLapMeters(List<double> laps, {double tolerance = 0.2, int minCount = 2}) {
  List<double> best = const [];
  for (final c in laps) {
    final group = laps.where((x) => (x - c).abs() <= c * tolerance).toList();
    if (group.length > best.length) best = group;
  }
  if (best.length < minCount) return null;
  final sorted = List<double>.from(best)..sort();
  return sorted[sorted.length ~/ 2];
}

/// 탈것(기차·차)을 타고 있는지 정확한 좌표의 흐름만으로 판정한다.
/// 2026-12-05·06 기록: 기차 61km·85km를 타는 동안 서서 움직인 걸음이 "달린 것"으로 받아들여져
/// 2.1km·3.1km가 거리로 들어갔다(걸음이 있으면 GPS 이동을 걸음당 보폭×1.6 + 초당 1.5m까지 인정하므로).
/// - 최근 [minWindowSec]~[maxWindowSec]초 동안의 직선 속도가 [enterKmh]를 넘는 판정이
///   [confirmCount]번 이어지면 탈것. 튄 좌표 하나는 판정을 한두 번만 흔들므로 걸리지 않는다.
/// - 같은 식으로 [exitKmh] 아래가 [confirmCount]번 이어지면 내린 것.
/// - 정확한 좌표가 [holdSec]초 넘게 판정을 못 내면(내려서 건물 안·화면 끔 등) 내린 것으로 본다.
///   그보다 짧은 끊김(터널)에서는 직전 판정을 유지한다.
class VehicleDetector {
  VehicleDetector({
    this.enterKmh = 25.0,
    this.exitKmh = 15.0,
    this.minWindowSec = 6.0,
    this.maxWindowSec = 12.0,
    this.confirmCount = 3,
    this.holdSec = 90.0,
  });

  final double enterKmh;
  final double exitKmh;
  final double minWindowSec;
  final double maxWindowSec;
  final int confirmCount;
  final double holdSec;

  final List<List<double>> _fixes = []; // [초, 위도, 경도]
  int _streak = 0;
  double? _lastJudgedSec;
  bool inVehicle = false;

  void reset() {
    _fixes.clear();
    _streak = 0;
    _lastJudgedSec = null;
    inVehicle = false;
  }

  /// 좌표가 올 때마다(정확하든 아니든) 부른다. 판정을 오래 못 내면 내린 것으로 돌린다.
  bool expire(double timeSec) {
    final last = _lastJudgedSec;
    if (inVehicle && last != null && timeSec - last > holdSec) reset();
    return inVehicle;
  }

  /// 정확한 좌표가 올 때마다 부른다. [timeSec]은 어떤 기준이든 초 단위로 늘어나는 시각.
  bool add({required double timeSec, required double latitude, required double longitude}) {
    _fixes.removeWhere((f) => timeSec - f[0] > maxWindowSec || f[0] > timeSec);
    _fixes.add([timeSec, latitude, longitude]);
    final oldest = _fixes.first;
    final dt = timeSec - oldest[0];
    if (dt < minWindowSec) return inVehicle;
    _lastJudgedSec = timeSec;
    final kmh = _haversineMeters(oldest[1], oldest[2], latitude, longitude) / dt * 3.6;
    final flip = inVehicle ? kmh < exitKmh : kmh > enterKmh;
    _streak = flip ? _streak + 1 : 0;
    if (_streak >= confirmCount) {
      inVehicle = !inVehicle;
      _streak = 0;
    }
    return inVehicle;
  }

  static double _haversineMeters(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final p1 = lat1 * math.pi / 180, p2 = lat2 * math.pi / 180;
    final dp = p2 - p1, dl = (lon2 - lon1) * math.pi / 180;
    final h = math.sin(dp / 2) * math.sin(dp / 2) +
        math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
    return 2 * r * math.asin(math.sqrt(h));
  }
}
