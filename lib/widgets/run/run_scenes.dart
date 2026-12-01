import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../snail_animation.dart';

// 시작과 도착을 크게 보여 주는 두 장면 (2026-12-01, 시안 v4·v5).
// 새 그림 없이 지금 있는 달팽이 그림(홈·달리기·응원)을 키워서 씀.
// 장면 길이와 문구("도착!", "목표 달성!")는 임의로 정한 값.

/// 시작 직후: 달팽이가 가운데에서 크게 튀어나온 뒤 아래쪽 출발 깃발 쪽으로 작아지며 내려앉음.
/// 주행 화면 위에 얹어 쓰며 터치는 막지 않는다.
class StartPopScene extends StatefulWidget {
  const StartPopScene({super.key, required this.onDone});
  final VoidCallback onDone;

  static const duration = Duration(milliseconds: 1900);

  @override
  State<StartPopScene> createState() => _StartPopSceneState();
}

class _StartPopSceneState extends State<StartPopScene> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: StartPopScene.duration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    })
    ..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final big = math.min(size.width * 0.6, size.height * 0.34);
          return AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final t = _c.value;
              // 0~0.3 튀어나옴, 0.3~0.7 머무름, 0.7~1 작아지며 출발 자리로
              final pop = Curves.easeOutBack.transform((t / 0.3).clamp(0.0, 1.0));
              final leave = Curves.easeInCubic.transform(((t - 0.7) / 0.3).clamp(0.0, 1.0));
              final scale = (0.1 + 0.9 * pop) * (1 - 0.82 * leave);
              final dy = leave * (size.height * 0.5 - 40);
              final veil = (1 - leave) * (t / 0.15).clamp(0.0, 1.0);
              return Stack(
                children: [
                  Positioned.fill(child: ColoredBox(color: Tokens.bg.withValues(alpha: 0.78 * veil))),
                  Positioned.fill(
                    child: CustomPaint(painter: _RaysPainter(opacity: veil, radius: big * 0.62)),
                  ),
                  Center(
                    child: Transform.translate(
                      offset: Offset(leave * 34, dy),
                      child: Transform.scale(
                        scale: scale,
                        child: Opacity(
                          opacity: 1 - Curves.easeIn.transform(((t - 0.9) / 0.1).clamp(0.0, 1.0)),
                          child: SnailAnimation(kind: SnailKind.home, bodyHeight: big),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// 목표를 달성하고 정지했을 때: 달팽이가 크게 달려 들어와 가슴줄을 끊고, 이어서 크게 춤을 춘다.
/// 화면을 누르면 바로 끝난다.
class FinishScene extends StatefulWidget {
  const FinishScene({super.key, required this.onDone});
  final VoidCallback onDone;

  static const arriveDuration = Duration(milliseconds: 1500);
  static const danceDuration = Duration(milliseconds: 3200);

  @override
  State<FinishScene> createState() => _FinishSceneState();
}

class _FinishSceneState extends State<FinishScene> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: FinishScene.arriveDuration + FinishScene.danceDuration,
  )
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    })
    ..forward();
  bool _done = false;

  static final double _arriveShare = FinishScene.arriveDuration.inMilliseconds /
      (FinishScene.arriveDuration + FinishScene.danceDuration).inMilliseconds;

  void _finish() {
    if (_done) return;
    _done = true;
    widget.onDone();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finish,
      child: ColoredBox(
        color: Tokens.bg,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final big = math.min(size.width * 0.58, size.height * 0.32);
              return AnimatedBuilder(
                animation: _c,
                builder: (context, _) {
                  final arriving = _c.value < _arriveShare;
                  final a = (_c.value / _arriveShare).clamp(0.0, 1.0);
                  final d = ((_c.value - _arriveShare) / (1 - _arriveShare)).clamp(0.0, 1.0);
                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      if (arriving) ...[
                        // 가슴줄: 달팽이가 가운데에 닿는 순간(a ≈ 0.7) 끊어져 날림
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _TapePainter(
                              breakT: ((a - 0.7) / 0.3).clamp(0.0, 1.0),
                              y: size.height * 0.44,
                              postX: size.width / 2 + big * 0.42,
                              height: big * 1.1,
                            ),
                          ),
                        ),
                        Align(
                          alignment: const Alignment(0, -0.12),
                          child: Transform.translate(
                            offset: Offset(
                                -size.width * 0.75 * (1 - Curves.easeOutCubic.transform(a)), 0),
                            child: Transform.flip(
                              flipX: true,
                              child: SnailAnimation(kind: SnailKind.run, bodyHeight: big * 0.85),
                            ),
                          ),
                        ),
                        Align(
                          alignment: const Alignment(0, 0.42),
                          child: Opacity(
                            opacity: ((a - 0.7) / 0.2).clamp(0.0, 1.0),
                            child: const Text('도착!',
                                style: TextStyle(
                                    fontSize: 34, fontWeight: FontWeight.w800, color: Tokens.coralDisplay)),
                          ),
                        ),
                      ] else ...[
                        Positioned.fill(
                          child: CustomPaint(painter: _RaysPainter(opacity: 1, radius: big * 0.66)),
                        ),
                        Positioned.fill(child: CustomPaint(painter: _ConfettiPainter(t: d))),
                        Align(
                          alignment: const Alignment(0, -0.12),
                          child: SnailAnimation(kind: SnailKind.cheer, bodyHeight: big),
                        ),
                        const Align(
                          alignment: Alignment(0, 0.46),
                          child: Text('목표 달성!',
                              style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800, color: Tokens.ink)),
                        ),
                      ],
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RaysPainter extends CustomPainter {
  _RaysPainter({required this.opacity, required this.radius});
  final double opacity;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    final c = Offset(size.width / 2, size.height * 0.44);
    final p = Paint()
      ..color = const Color(0xFFF6B49B).withValues(alpha: opacity)
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 14; i++) {
      final ang = i * math.pi / 7;
      final dir = Offset(math.cos(ang), math.sin(ang));
      canvas.drawLine(c + dir * radius, c + dir * (radius * 1.45), p);
    }
  }

  @override
  bool shouldRepaint(_RaysPainter old) => old.opacity != opacity || old.radius != radius;
}

class _TapePainter extends CustomPainter {
  _TapePainter({required this.breakT, required this.y, required this.postX, required this.height});
  final double breakT; // 0 = 팽팽함, 1 = 끊어져 날아감
  final double y;
  final double postX;
  final double height;

  @override
  void paint(Canvas canvas, Size size) {
    final post = Paint()
      ..color = const Color(0xFF5B4636)
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(postX, y - height / 2), Offset(postX, y + height / 2), post);
    final tape = Paint()
      ..color = Tokens.danger.withValues(alpha: 1 - 0.6 * breakT)
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round;
    final mid = Offset(size.width / 2, y);
    // 끊어진 두 조각이 각각 기둥 쪽과 왼쪽 바깥으로 젖혀짐
    canvas.drawLine(Offset(postX, y), mid + Offset(20, -60) * breakT + Offset(postX - mid.dx, 0) * breakT * 0.6, tape);
    canvas.drawLine(mid + Offset(-30, 50) * breakT, Offset(-10, y + 70 * breakT), tape);
  }

  @override
  bool shouldRepaint(_TapePainter old) => old.breakT != breakT;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter({required this.t});
  final double t;

  static const _colors = [Tokens.coralDisplay, Color(0xFFF9C74F), Color(0xFF7BC8A4), Color(0xFF8EC5FF)];

  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(7);
    for (var i = 0; i < 70; i++) {
      final x0 = rnd.nextDouble() * size.width;
      final delay = rnd.nextDouble() * 0.4;
      final speed = 0.7 + rnd.nextDouble() * 0.8;
      final sway = (rnd.nextDouble() - 0.5) * 60;
      final color = _colors[rnd.nextInt(_colors.length)];
      final p = ((t - delay) * speed).clamp(0.0, 1.0);
      if (p <= 0) continue;
      final pos = Offset(x0 + sway * math.sin(p * math.pi * 2), -10 + p * (size.height + 20));
      canvas.drawCircle(pos, 4, Paint()..color = color.withValues(alpha: 1 - p * 0.3));
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.t != t;
}
