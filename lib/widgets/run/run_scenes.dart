import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../snail_animation.dart';

// 시작과 도착을 크게 보여 주는 두 장면 (2026-12-01, 시안 v4·v5).
// 시작 장면은 지금 있는 달팽이 그림(홈)을 키워서 씀. 도착 장면은 2026-12-02에 영상으로 새로 만듦.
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

/// 목표를 달성하고 정지했을 때: 달팽이가 옆에서 달려 들어오다 정면으로 돌아 가슴줄을 끊고
/// 두 팔을 번쩍 든 뒤(힉스필드로 만든 영상, 2026-12-02), 이어서 크게 춤을 춘다.
/// 화면을 누르면 바로 끝난다.
class FinishScene extends StatefulWidget {
  const FinishScene({super.key, required this.onDone});
  final VoidCallback onDone;

  /// 도착 영상 길이(75장, 초당 15장)
  static const arriveDuration = Duration(milliseconds: 5000);
  static const danceDuration = Duration(milliseconds: 3200);

  /// 가슴줄이 끊어지는 때 — 이때부터 "도착!"을 보임
  static const tapeBreakAt = Duration(milliseconds: 2900);

  static const _arriveAsset = 'assets/snail/snail_finish.webp';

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

  static final int _totalMs = (FinishScene.arriveDuration + FinishScene.danceDuration).inMilliseconds;
  static final double _arriveShare = FinishScene.arriveDuration.inMilliseconds / _totalMs;
  static final double _breakShare = FinishScene.tapeBreakAt.inMilliseconds / _totalMs;

  // 영상에서 춤으로 넘어가는 겹침 시간의 비율(0.35초)
  static final double _fadeShare = 350 / _totalMs;

  // 도착 영상(가로 480 × 세로 465)에서 마지막 장 달팽이의 머리 끝·발 끝 위치(세로 비율).
  // 이어지는 춤 그림을 같은 자리·같은 크기에 놓기 위한 값
  static const double _clipAspect = 480 / 465;
  static const double _lastTop = 0.206;
  static const double _lastBottom = 0.843;

  @override
  void initState() {
    super.initState();
    // 한 번만 재생되는 그림이라, 앞서 본 적이 있으면 끝 장면에 멈춰 있지 않도록 다시 읽게 함
    imageCache.evict(const AssetImage(FinishScene._arriveAsset));
  }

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
              // 영상은 화면 폭을 채우되, 세로가 화면의 62%를 넘지 않게
              final clipW = math.min(size.width, size.height * 0.62 * _clipAspect);
              final clipH = clipW / _clipAspect;
              final clipTop = (size.height - clipH) * 0.4;
              final snailH = (_lastBottom - _lastTop) * clipH;
              return AnimatedBuilder(
                animation: _c,
                builder: (context, _) {
                  final dance = ((_c.value - _arriveShare) / _fadeShare).clamp(0.0, 1.0);
                  final d = ((_c.value - _arriveShare) / (1 - _arriveShare)).clamp(0.0, 1.0);
                  final arrived = ((_c.value - _breakShare) * _totalMs / 250).clamp(0.0, 1.0);
                  return Stack(
                    children: [
                      if (dance < 1)
                        Positioned(
                          left: (size.width - clipW) / 2,
                          top: clipTop,
                          width: clipW,
                          height: clipH,
                          child: Opacity(
                            opacity: 1 - dance,
                            child: Image.asset(
                              FinishScene._arriveAsset,
                              fit: BoxFit.fill,
                              gaplessPlayback: true,
                              filterQuality: FilterQuality.medium,
                              excludeFromSemantics: true,
                            ),
                          ),
                        ),
                      if (dance > 0) ...[
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _RaysPainter(
                              opacity: dance,
                              radius: snailH * 0.7,
                              centerY: clipTop + (_lastTop + _lastBottom) / 2 * clipH,
                            ),
                          ),
                        ),
                        Positioned.fill(child: CustomPaint(painter: _ConfettiPainter(t: d))),
                        // 춤 그림의 발 끝을 영상 마지막 장의 발 끝에 맞춤
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: size.height - (clipTop + _lastBottom * clipH),
                          child: Opacity(
                            opacity: dance,
                            child: Center(child: SnailAnimation(kind: SnailKind.cheer, bodyHeight: snailH * 1.08)),
                          ),
                        ),
                      ],
                      Positioned(
                        left: 0,
                        right: 0,
                        top: clipTop + clipH + 12,
                        child: Opacity(
                          opacity: arrived,
                          child: Text(dance > 0.5 ? '목표 달성!' : '도착!',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 34,
                                  fontWeight: FontWeight.w800,
                                  color: dance > 0.5 ? Tokens.ink : Tokens.coralDisplay)),
                        ),
                      ),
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
  _RaysPainter({required this.opacity, required this.radius, this.centerY});
  final double opacity;
  final double radius;
  final double? centerY; // 없으면 화면 높이의 44%

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    final c = Offset(size.width / 2, centerY ?? size.height * 0.44);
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
  bool shouldRepaint(_RaysPainter old) =>
      old.opacity != opacity || old.radius != radius || old.centerY != centerY;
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
