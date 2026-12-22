import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:snail_running/utils/elevation_profile.dart';

// 둘레 약 300m 원을 도는 경로. 출발 자리는 원 위의 한 점이고 한 바퀴에 [perLap]개 점
List<LatLng> _loops(int laps, {int perLap = 150}) {
  const r = 0.00043; // 약 48m
  return List.generate(laps * perLap + 1, (i) {
    final a = 2 * math.pi * i / perLap;
    return LatLng(r * math.sin(a), r * (1 - math.cos(a)));
  });
}

void main() {
  test('평평한 곳을 여러 바퀴 도는 동안 흘러간 높이는 평평하게 돌아온다', () {
    final pts = _loops(6);
    // 끝까지 -1.5m로 천천히 흘러감
    final raw = List<double?>.generate(pts.length, (i) => -1.5 * i / (pts.length - 1));
    final fixed = removeDriftAtStart(pts, raw);
    for (final h in fixed) {
      expect(h!.abs(), lessThan(0.05));
    }
  });

  test('운동장을 돈 뒤 떠나서 오른 언덕은 그대로 남는다', () {
    final loop = _loops(4);
    // 마지막 바퀴 뒤 출발 자리에서 동쪽으로 멀어지며 10m 오름
    final climb = List.generate(100, (i) => LatLng(0, -0.0002 - i * 0.00001));
    final pts = [...loop, ...climb];
    final raw = <double?>[
      for (var i = 0; i < loop.length; i++) -1.2 * i / (loop.length - 1),
      for (var i = 0; i < climb.length; i++) -1.2 + 10.0 * (i + 1) / climb.length,
    ];
    final fixed = removeDriftAtStart(pts, raw);
    expect(fixed[loop.length - 1]!.abs(), lessThan(0.05));
    expect(fixed.last!, closeTo(10.0, 0.05));
    final minH = fixed.map((h) => h!).reduce(math.min);
    expect(minH, greaterThan(-0.1));
  });

  test('출발 자리로 돌아오지 않으면 아무것도 바꾸지 않는다', () {
    final pts = List.generate(200, (i) => LatLng(0, i * 0.0001));
    final raw = List<double?>.generate(200, (i) => -i * 0.1);
    expect(removeDriftAtStart(pts, raw), raw);
  });

  test('출발 자리 근처에서 서성이는 것만으로는 기준점이 생기지 않는다', () {
    // 출발 뒤 10m 나갔다가 바로 돌아옴(20점) — 바퀴가 아님
    final pts = [
      for (var i = 0; i <= 10; i++) LatLng(0, i * 0.00001),
      for (var i = 9; i >= 0; i--) LatLng(0, i * 0.00001),
    ];
    final raw = List<double?>.generate(pts.length, (i) => -i * 0.05);
    expect(removeDriftAtStart(pts, raw), raw);
  });

  test('값이 없는 점은 없는 채로 둔다', () {
    final pts = _loops(3);
    final raw = List<double?>.generate(pts.length, (i) => i % 7 == 3 ? null : -1.0 * i / (pts.length - 1));
    final fixed = removeDriftAtStart(pts, raw);
    for (var i = 0; i < raw.length; i++) {
      expect(fixed[i] == null, raw[i] == null);
    }
  });

  test('집(7층)에서 시작해 옥상(11층)을 돌면 +12m는 흘러간 양으로 빼지 않는다 (12/22)', () {
    // 첫 점은 폰에 남아 있던 지난번 위치(옥상 위 한 점) — 높이는 시작 버튼을 누른 집 높이 0m
    final pts = _loops(5);
    final raw = <double?>[
      for (var i = 0; i < pts.length; i++) i < 3 ? 0.0 : 12.0,
    ];
    expect(removeDriftAtStart(pts, raw), raw);
  });
}
