import 'package:flutter_test/flutter_test.dart';
import 'package:snail_running/utils/moving_clock.dart';

void main() {
  test('거리가 늘지 않으면 시간이 가도 세지 않는다', () {
    final c = MovingClock();
    for (var i = 0; i < 60; i++) {
      c.tick(0);
    }
    expect(c.seconds, 0);
  });

  test('거리가 늘고 있으면 매초 센다', () {
    final c = MovingClock();
    for (var i = 1; i <= 60; i++) {
      c.tick(i * 0.002);
    }
    expect(c.seconds, 60);
  });

  test('위치 값이 몇 초 건너뛰어 들어와도 끊기지 않는다', () {
    final c = MovingClock();
    for (var i = 1; i <= 60; i++) {
      c.tick((i ~/ 3) * 0.006); // 3초에 한 번만 거리가 늚
    }
    expect(c.seconds, greaterThanOrEqualTo(58));
  });

  test('달리다 멈추면 여유 시간 뒤에 멈추고, 다시 달리면 이어서 센다', () {
    final c = MovingClock();
    for (var i = 1; i <= 10; i++) {
      c.tick(i * 0.002);
    }
    for (var i = 0; i < 30; i++) {
      c.tick(0.02);
    }
    expect(c.seconds, 10 + MovingClock.graceSeconds - 1);
    c.tick(0.022);
    expect(c.seconds, 10 + MovingClock.graceSeconds);
  });

  test('초기화하면 처음으로 돌아간다', () {
    final c = MovingClock()..tick(0.01);
    c.reset();
    c.tick(0);
    expect(c.seconds, 0);
  });
}
