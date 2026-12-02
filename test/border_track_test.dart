import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snail_running/widgets/run/border_path.dart';
import 'package:snail_running/widgets/run/border_track.dart';
import 'package:snail_running/widgets/run/run_scenes.dart';
import 'package:snail_running/widgets/snail_animation.dart';

void main() {
  const rect = Rect.fromLTRB(20, 20, 320, 620);
  const r = 14.0;

  group('테두리 길 계산', () {
    test('아래쪽 가운데에서 출발해 오른쪽으로 떠난다', () {
      final start = borderPoseAt(rect, r, 0);
      expect(start.position.dx, closeTo(rect.center.dx, 1e-6));
      expect(start.position.dy, closeTo(rect.bottom, 1e-6));
      expect(start.angle, 0);
      expect(borderPoseAt(rect, r, 0.01).position.dx, greaterThan(start.position.dx));
    });

    test('아래 → 오른쪽 → 위 → 왼쪽 순서로 돌고, 면마다 가는 방향을 바라본다', () {
      final per = borderPerimeter(rect, r);
      double at(double meters) => meters / per;
      final w = rect.width - 2 * r, h = rect.height - 2 * r, arc = math.pi * r / 2;
      final right = borderPoseAt(rect, r, at(w / 2 + arc + h / 2));
      expect(right.position.dx, closeTo(rect.right, 1e-6));
      expect(right.angle, closeTo(-math.pi / 2, 1e-6)); // 위를 봄
      final top = borderPoseAt(rect, r, at(w / 2 + arc + h + arc + w / 2));
      expect(top.position.dy, closeTo(rect.top, 1e-6));
      expect(top.angle, closeTo(-math.pi, 1e-6)); // 왼쪽을 봄
      final left = borderPoseAt(rect, r, at(w / 2 + 2 * arc + h + w + arc + h / 2));
      expect(left.position.dx, closeTo(rect.left, 1e-6));
      expect(left.angle, closeTo(-3 * math.pi / 2, 1e-6)); // 아래를 봄
      // 마지막 구간은 아래쪽 면 왼쪽 절반: 가슴줄을 향해 오른쪽으로 들어옴
      final last = borderPoseAt(rect, r, 0.99);
      expect(last.position.dy, closeTo(rect.bottom, 1e-6));
      expect(last.position.dx, lessThan(rect.center.dx));
    });

    test('길이 끊기지 않고 사각형을 벗어나지 않으며 각도가 한 방향으로만 돈다', () {
      final per = borderPerimeter(rect, r);
      var prev = borderPoseAt(rect, r, 0);
      for (var i = 1; i < 2000; i++) {
        final p = borderPoseAt(rect, r, i / 2000);
        expect((p.position - prev.position).distance, lessThan(per / 2000 * 1.5));
        expect(rect.inflate(1e-6).contains(p.position), isTrue);
        expect(p.angle, lessThanOrEqualTo(prev.angle + 1e-9));
        prev = p;
      }
    });
  });

  group('테두리 달리기 위젯', () {
    // (가로, 세로) — 상태바·탭바를 뺀 주행 화면 크기. 폴드 접힘(320)·펼침(674) 포함
    for (final size in const [Size(393, 700), Size(320, 640), Size(360, 560), Size(674, 700)]) {
      for (final progress in [0.0, 0.2, 0.45, 0.7, 0.95, 1.0, 1.4]) {
        testWidgets('${size.width.toInt()}x${size.height.toInt()} 진행 $progress', (tester) async {
          tester.view.physicalSize = size * 2;
          tester.view.devicePixelRatio = 2;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: BorderTrack(
                progress: progress,
                paused: false,
                child: const ColoredBox(color: Colors.white, key: ValueKey('inner')),
              ),
            ),
          ));
          expect(tester.takeException(), isNull);
          final lane = BorderTrack.laneFor(size.width);
          // 안쪽 내용은 길 폭만큼 안으로 들어가 달팽이 길과 겹치지 않음
          final inner = tester.getRect(find.byKey(const ValueKey('inner')));
          expect(inner, Rect.fromLTRB(BorderTrack.margin + lane, BorderTrack.margin + lane,
              size.width - BorderTrack.margin - lane, size.height - BorderTrack.margin - lane));
          // 달팽이 중심은 화면 가장자리에서 몸 높이의 절반 넘게 떨어져 있어 잘리지 않음
          final snail = tester.getRect(find.byType(SnailAnimation));
          const half = BorderTrack.snailBody / 2;
          expect(snail.center.dx, inInclusiveRange(half, size.width - half));
          expect(snail.center.dy, inInclusiveRange(half, size.height - half));
          // 목표를 넘겨도 가슴줄(가운데 바로 왼쪽) 앞 아래쪽 면에 머묾
          if (progress >= 1) {
            expect(snail.center.dy, closeTo(size.height - half - 4, 1));
            expect(snail.center.dx, lessThan(size.width / 2 - 28 - 40));
            expect(snail.center.dx, greaterThan(size.width / 2 - 130));
          }
        });
      }
    }

    testWidgets('진행률이 바뀌면 뚝 끊겨 옮기지 않고 그 사이를 이어서 움직인다', (tester) async {
      const size = Size(393, 700);
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      Widget app(double p) => MaterialApp(
          home: Scaffold(body: BorderTrack(progress: p, paused: false, child: const SizedBox())));
      await tester.pumpWidget(app(0.10));
      final from = tester.getRect(find.byType(SnailAnimation)).center;
      await tester.pumpWidget(app(0.14));
      // 바뀐 직후에는 아직 제자리
      expect((tester.getRect(find.byType(SnailAnimation)).center - from).distance, lessThan(1));
      await tester.pump(BorderTrack.glide ~/ 2);
      final mid = tester.getRect(find.byType(SnailAnimation)).center;
      await tester.pump(BorderTrack.glide);
      final to = tester.getRect(find.byType(SnailAnimation)).center;
      expect((to - from).distance, greaterThan(20));
      // 중간 시점에는 출발 자리와 도착 자리의 가운데쯤
      expect((mid - from).distance, closeTo((to - from).distance / 2, 3));
    });

    test('진행할수록 길을 따라 앞으로만 간다', () {
      const size = Size(393, 700);
      var prev = -1.0;
      for (var i = 0; i <= 100; i++) {
        final f = BorderTrack.pathFraction(size, i / 100);
        expect(f, greaterThan(prev));
        prev = f;
      }
      expect(prev, lessThan(1));
    });
  });

  group('큰 장면', () {
    testWidgets('시작 장면은 끝나면 알리고, 터치를 막지 않는다', (tester) async {
      var done = false, tapped = false;
      await tester.pumpWidget(MaterialApp(
        home: Stack(children: [
          Positioned.fill(child: GestureDetector(onTap: () => tapped = true, behavior: HitTestBehavior.opaque)),
          Positioned.fill(child: StartPopScene(onDone: () => done = true)),
        ]),
      ));
      await tester.tapAt(const Offset(100, 100));
      expect(tapped, isTrue);
      await tester.pump(const Duration(milliseconds: 900));
      expect(tester.takeException(), isNull);
      expect(done, isFalse);
      await tester.pump(StartPopScene.duration);
      expect(done, isTrue);
    });

    testWidgets('도착 장면은 달려 들어온 뒤 춤으로 바뀌고 끝나면 알린다', (tester) async {
      var done = 0;
      await tester.pumpWidget(MaterialApp(home: FinishScene(onDone: () => done++)));
      await tester.pump(const Duration(milliseconds: 1200));
      expect(find.text('도착!'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('목표 달성!'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(FinishScene.danceDuration);
      expect(done, 1);
    });

    testWidgets('도착 장면은 누르면 바로 끝난다', (tester) async {
      var done = 0;
      await tester.pumpWidget(MaterialApp(home: FinishScene(onDone: () => done++)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapAt(const Offset(100, 100));
      expect(done, 1);
      await tester.pump(const Duration(seconds: 6));
      expect(done, 1);
    });
  });
}
