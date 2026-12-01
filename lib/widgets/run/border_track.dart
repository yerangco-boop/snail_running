import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../snail_animation.dart';
import 'border_path.dart';

/// 주행 화면 둘레에 길을 내고, 목표 진행률만큼 달팽이를 그 길 위에 놓는다 (2026-12-01).
/// - 한 바퀴 = 목표 전체. 아래쪽 가운데의 출발 깃발에서 오른쪽으로 떠나 한 바퀴를 돌아
///   깃발 바로 왼쪽의 가슴줄 앞까지 옴
/// - 목표를 넘기면([progress] ≥ 1) 가슴줄 앞에서 제자리로 계속 달림
/// - 달팽이는 가는 방향을 바라보도록 옆모습 그림을 길을 따라 돌려 씀
/// 안쪽 내용([child])은 길 폭만큼 안으로 들어간다.
class BorderTrack extends StatelessWidget {
  const BorderTrack({
    super.key,
    required this.progress,
    required this.paused,
    required this.child,
  });

  /// 목표 대비 진행률. 0 = 출발, 1 이상 = 목표 달성
  final double progress;
  final bool paused;
  final Widget child;

  /// 화면 가장자리와 길 사이 여백
  static const double margin = 8;

  /// 좁은 화면(폴드 접힘 등)에서는 길을 조금 좁혀 안쪽 내용 자리를 남김
  static double laneFor(double width) => width < 340 ? 38 : 46;

  /// 달팽이 몸 높이. 길보다 조금 크게 해서 잘 보이게 함(길 양쪽으로 6씩 넘침).
  /// 2026-12-01 폰 확인에서 "너무 작다"는 의견으로 38 → 58로 키움 (임의로 정한 값)
  static double snailFor(double width) => laneFor(width) + 12;

  /// 깃발 오른쪽 출발 자리, 가슴줄 왼쪽 멈춤 자리 (아래쪽 가운데에서 잰 거리)
  static const double _startOffset = 42;
  static const double _stopOffset = 58;

  /// 진행률이 바뀔 때 다음 자리까지 미끄러지듯 가는 시간. 진행률은 1초에 한 번쯤 바뀌므로
  /// 그보다 조금 길게 잡아 멈칫거림 없이 이어지게 함 (바로 옮기면 뚝뚝 끊겨 보였음)
  static const Duration glide = Duration(milliseconds: 1100);

  /// 길의 한가운데 선
  static Rect centerLine(Size size, double lane) => Rect.fromLTRB(
      margin + lane / 2, margin + lane / 2, size.width - margin - lane / 2, size.height - margin - lane / 2);

  static const double _cornerRadius = 14;

  /// 진행률 → 둘레 위의 위치(0~1)
  static double pathFraction(Size size, double lane, double progress) {
    final perimeter = borderPerimeter(centerLine(size, lane), _cornerRadius);
    final from = _startOffset / perimeter;
    final to = 1 - _stopOffset / perimeter;
    return from + (to - from) * progress.clamp(0.0, 1.0);
  }

  static BorderPose poseFor(Size size, double lane, double progress) =>
      borderPoseAt(centerLine(size, lane), _cornerRadius, pathFraction(size, lane, progress));

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final lane = laneFor(size.width);
        final snail = snailFor(size.width);
        // 달팽이 그림이 들어갈 정사각형 (돌려도 잘리지 않게 넉넉히)
        final box = snail + 14;
        // 달리기 그림은 왼쪽을 보고 있어 좌우를 뒤집어 진행 방향(오른쪽)을 보게 함
        final sprite = Transform.flip(
          flipX: true,
          child: Center(
            child: SnailAnimation(
              kind: paused ? SnailKind.runStill : SnailKind.run,
              bodyHeight: snail,
            ),
          ),
        );
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: IgnorePointer(child: CustomPaint(painter: _LanePainter(lane: lane))),
            ),
            Positioned.fill(
              child: Padding(padding: EdgeInsets.all(margin + lane), child: child),
            ),
            // 진행률이 바뀌면 그 사이를 일정한 속도로 이어서 움직임
            TweenAnimationBuilder<double>(
              tween: Tween<double>(end: progress.clamp(0.0, 1.0)),
              duration: glide,
              curve: Curves.linear,
              child: sprite,
              builder: (context, shown, child) {
                final pose = poseFor(size, lane, shown);
                return Positioned(
                  left: pose.position.dx - box / 2,
                  top: pose.position.dy - box / 2,
                  width: box,
                  height: box,
                  child: IgnorePointer(
                    child: Transform.rotate(angle: pose.angle, child: child),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

class _LanePainter extends CustomPainter {
  _LanePainter({required this.lane});
  final double lane;

  @override
  void paint(Canvas canvas, Size size) {
    const m = BorderTrack.margin;
    final outer = RRect.fromRectAndRadius(
        Rect.fromLTRB(m, m, size.width - m, size.height - m), const Radius.circular(24));
    final inner = RRect.fromRectAndRadius(
        Rect.fromLTRB(m + lane, m + lane, size.width - m - lane, size.height - m - lane),
        const Radius.circular(12));
    // 연한 살구색 띠 — 가운데는 비워 지도와 숫자가 그대로 보이게 함
    canvas.drawPath(
      Path.combine(PathOperation.difference, Path()..addRRect(outer), Path()..addRRect(inner)),
      Paint()..color = const Color(0xD9FBE6DA),
    );

    final cx = size.width / 2;
    final ground = size.height - m - 3;
    final post = Paint()
      ..color = const Color(0xFF5B4636)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;

    // 출발 깃발 (가운데 바로 오른쪽)
    final fx = cx + 12;
    canvas.drawLine(Offset(fx, ground), Offset(fx, ground - lane - 6), post);
    canvas.drawPath(
      Path()
        ..moveTo(fx + 1, ground - lane - 6)
        ..lineTo(fx + 24, ground - lane + 2)
        ..lineTo(fx + 1, ground - lane + 10)
        ..close(),
      Paint()..color = Tokens.coralDisplay,
    );

    // 도착 가슴줄 (가운데 바로 왼쪽): 기둥 두 개와 그 사이의 빨강·하양 띠
    final t1 = cx - 12, t0 = cx - 28;
    final top = ground - lane + 6;
    canvas.drawLine(Offset(t0, ground), Offset(t0, top), post);
    canvas.drawLine(Offset(t1, ground), Offset(t1, top), post);
    final tapeY = ground - lane * 0.62;
    const stripes = 4;
    final w = (t1 - t0) / stripes;
    for (var i = 0; i < stripes; i++) {
      canvas.drawRect(
        Rect.fromLTWH(t0 + i * w, tapeY - 3, math.max(w, 1), 6),
        Paint()..color = i.isEven ? Tokens.danger : Colors.white,
      );
    }
  }

  @override
  bool shouldRepaint(_LanePainter old) => old.lane != lane;
}
