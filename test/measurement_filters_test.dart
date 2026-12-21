import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:snail_running/services/lap_memory.dart';
import 'package:snail_running/utils/measurement_filters.dart';

void main() {
  group('isGpsSpike', () {
    test('1초에 20m(72km/h)는 튐', () {
      expect(isGpsSpike(meters: 20, elapsedSec: 1, stepsDelta: 2, strideMeters: 0.65), isTrue);
    });
    test('정상 러닝 1초 1.9m는 튐이 아님', () {
      expect(isGpsSpike(meters: 1.9, elapsedSec: 1, stepsDelta: 2, strideMeters: 0.65), isFalse);
    });
    test('시속 25km/h 초과는 보폭을 몰라도 튐', () {
      expect(isGpsSpike(meters: 8, elapsedSec: 1, stepsDelta: 2), isTrue);
    });
    test('걸음으로 설명 안 되는 6m 이동(시속 21.6)은 튐', () {
      expect(isGpsSpike(meters: 6, elapsedSec: 1, stepsDelta: 0, strideMeters: 0.65), isTrue);
    });
    test('보폭을 모르면 속도 상한 이하는 통과', () {
      expect(isGpsSpike(meters: 6, elapsedSec: 1, stepsDelta: 0), isFalse);
    });
    test('시간차가 0이면 판정하지 않음', () {
      expect(isGpsSpike(meters: 50, elapsedSec: 0, stepsDelta: 0), isFalse);
    });
  });

  group('isStationary', () {
    test('센서 살아있고 걸음 없음 → 제자리', () {
      expect(isStationary(accelAlive: true, stepsAlive: false), isTrue);
    });
    test('걸음이 있으면 제자리 아님', () {
      expect(isStationary(accelAlive: true, stepsAlive: true), isFalse);
    });
    test('센서가 죽어 있으면 판단하지 않음(거리를 잃지 않기 위해)', () {
      expect(isStationary(accelAlive: false, stepsAlive: false), isFalse);
    });
  });

  group('stepBoundMeters', () {
    test('걸음 수에 비례한 상한', () {
      expect(stepBoundMeters(10), closeTo(14.0, 1e-9));
    });
    test('10/23 사례: 55걸음인데 GPS 80m는 상한으로 잘린다', () {
      expect(80 > stepBoundMeters(55), isTrue);
      expect(stepBoundMeters(55), closeTo(68.0, 1e-9));
    });
  });

  group('LapMemory', () {
    const mem = LapMemory(lat: 36.9700, lon: 127.9300, lapMeters: 340);
    test('같은 코스 시작점(100m 이내)이면 저장된 한 바퀴 거리', () {
      expect(mem.seedFor(const LatLng(36.9705, 127.9303)), 340);
    });
    test('멀리 떨어진 곳이면 쓰지 않음', () {
      expect(mem.seedFor(const LatLng(36.9800, 127.9300)), isNull);
    });
    test('이상한 저장값은 거부', () {
      expect(LapMemory.fromJson({'lat': 1, 'lon': 2, 'lap': 50}), isNull);
      expect(LapMemory.fromJson({'lat': 'a'}), isNull);
      final ok = LapMemory.fromJson(mem.toJson());
      expect(ok!.lapMeters, 340);
    });
  });

  group('canBeOnLapCourse', () {
    test('한 바퀴 309m 운동장 안(가장 먼 곳 약 100m)은 코스 위', () {
      expect(canBeOnLapCourse(distFromStartMeters: 100, accuracyMeters: 25, lapMeters: 309), isTrue);
      expect(canBeOnLapCourse(distFromStartMeters: 0, accuracyMeters: 60, lapMeters: 309), isTrue);
    });
    test('반 바퀴 길이를 넘어도 위치 오차 안이면 코스 위로 봄', () {
      expect(canBeOnLapCourse(distFromStartMeters: 190, accuracyMeters: 40, lapMeters: 309), isTrue);
    });
    test('차로 3km 떨어진 곳은 코스 밖', () {
      expect(canBeOnLapCourse(distFromStartMeters: 2996, accuracyMeters: 30, lapMeters: 309), isFalse);
    });
    test('운동장을 나와 170m 떨어진 언덕도 오차가 작으면 코스 밖', () {
      expect(canBeOnLapCourse(distFromStartMeters: 170, accuracyMeters: 8, lapMeters: 309), isFalse);
    });
    test('큰 코스(한 바퀴 800m)는 그만큼 멀리까지 코스 위', () {
      expect(canBeOnLapCourse(distFromStartMeters: 350, accuracyMeters: 25, lapMeters: 800), isTrue);
    });
  });

  group('VehicleDetector', () {
    // 위도 1도 ≈ 111,195m. 북쪽으로 초당 [mps] m씩 가는 좌표를 [everySec]초마다 넣는다
    bool feed(VehicleDetector d, double fromSec, int seconds, double mps,
        {double startLat = 37.0, int everySec = 1, Map<int, double> spikeAt = const {}}) {
      for (var i = 0; i <= seconds; i += everySec) {
        d.expire(fromSec + i);
        d.add(
          timeSec: fromSec + i,
          latitude: startLat + (mps * i + (spikeAt[i] ?? 0)) / 111195.0,
          longitude: 127.9,
        );
      }
      return d.inVehicle;
    }

    test('슬로우 조깅(시속 7km)은 탈것이 아니다', () {
      expect(feed(VehicleDetector(), 0, 120, 7 / 3.6), isFalse);
    });

    test('빠른 달리기(시속 20km)에 GPS 튐이 섞여도 탈것이 아니다', () {
      for (final at in [3, 6, 7, 30, 60]) {
        final d = VehicleDetector();
        var entered = false;
        for (var i = 0; i <= 120; i++) {
          d.add(
            timeSec: i.toDouble(),
            latitude: 37.0 + (20 / 3.6 * i + (i == at ? 27 : 0)) / 111195.0,
            longitude: 127.9,
          );
          entered = entered || d.inVehicle;
        }
        expect(entered, isFalse, reason: '튐 위치 $at초');
      }
    });

    test('연달아 두 번 튀어도(각 27m) 탈것이 아니다', () {
      final d = VehicleDetector();
      var entered = false;
      for (var i = 0; i <= 60; i++) {
        d.add(
          timeSec: i.toDouble(),
          latitude: 37.0 + (7 / 3.6 * i + (i == 30 || i == 31 ? 27 : 0)) / 111195.0,
          longitude: 127.9,
        );
        entered = entered || d.inVehicle;
      }
      expect(entered, isFalse);
    });

    test('기차(시속 100km)는 10초 안에 탈것으로 본다', () {
      expect(feed(VehicleDetector(), 0, 9, 100 / 3.6), isTrue);
    });

    test('느린 시내 택시(시속 28km)도 탈것으로 본다', () {
      expect(feed(VehicleDetector(), 0, 20, 28 / 3.6), isTrue);
    });

    test('차가 서면 내린 것으로 보고, 다시 달리면 다시 탈것으로 본다', () {
      final d = VehicleDetector();
      expect(feed(d, 0, 20, 60 / 3.6), isTrue);
      const lat = 37.0 + 60 / 3.6 * 20 / 111195.0;
      expect(feed(d, 21, 25, 1.2, startLat: lat), isFalse);
      expect(feed(d, 47, 20, 60 / 3.6, startLat: lat), isTrue);
    });

    test('좌표가 잠깐 끊겨도(터널 60초) 직전 판정을 유지한다', () {
      final d = VehicleDetector();
      expect(feed(d, 0, 20, 80 / 3.6), isTrue);
      expect(d.expire(80), isTrue);
    });

    test('내린 뒤 정확한 좌표가 드물게만 와도 90초가 지나면 풀린다', () {
      final d = VehicleDetector();
      expect(feed(d, 0, 20, 80 / 3.6), isTrue);
      const lat = 37.0 + 80 / 3.6 * 20 / 111195.0;
      // 13초에 한 번만 정확한 좌표 — 창(12초)에 두 점이 들어가지 않아 판정을 못 냄
      expect(feed(d, 21, 130, 7 / 3.6, startLat: lat, everySec: 13), isFalse);
    });

    test('내린 뒤 정확한 좌표가 아예 없어도 90초가 지나면 풀린다', () {
      final d = VehicleDetector();
      expect(feed(d, 0, 20, 80 / 3.6), isTrue);
      expect(d.expire(20 + 91), isFalse);
    });

    test('reset하면 처음 상태로 돌아간다', () {
      final d = VehicleDetector();
      feed(d, 0, 20, 80 / 3.6);
      d.reset();
      expect(d.inVehicle, isFalse);
    });
  });

  group('consistentLapMeters (12/20)', () {
    test('한 번뿐인 거리는 믿지 않음 — 12/15 코스 밖 1,384m', () {
      expect(consistentLapMeters([1384]), isNull);
      expect(consistentLapMeters([1384, 831]), isNull);
    });
    test('비슷한 바퀴 2개면 그 중앙값', () {
      expect(consistentLapMeters([240, 250]), 250);
    });
    test('튀는 바퀴가 섞여도 비슷한 묶음을 고름', () {
      expect(consistentLapMeters([1384, 241, 246, 239, 248]), 246);
    });
    test('빈 목록은 null', () {
      expect(consistentLapMeters([]), isNull);
    });
  });
}
