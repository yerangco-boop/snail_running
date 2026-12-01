import 'dart:math' as math;
import 'dart:ui';

/// 테두리 길 위의 한 지점: 위치와, 그 자리에서 달팽이가 향하는 각도.
/// 각도는 Flutter의 Transform.rotate에 그대로 넣는 값(라디안, 시계 방향이 +).
/// 0 = 오른쪽을 보고 똑바로 섬(아래쪽 면), -π/2 = 위를 봄(오른쪽 면),
/// -π = 왼쪽을 보고 거꾸로(위쪽 면), -3π/2 = 아래를 봄(왼쪽 면).
class BorderPose {
  const BorderPose(this.position, this.angle);
  final Offset position;
  final double angle;
}

/// 모서리가 둥근 사각형 길의 둘레 길이
double borderPerimeter(Rect rect, double radius) {
  final r = _clampRadius(rect, radius);
  return 2 * (rect.width - 2 * r) + 2 * (rect.height - 2 * r) + 2 * math.pi * r;
}

double _clampRadius(Rect rect, double radius) =>
    math.max(0.0, math.min(radius, math.min(rect.width, rect.height) / 2));

/// [rect]를 따라 **아래쪽 가운데에서 출발해 오른쪽으로**(화면에서 시계 반대 방향) 도는 길에서,
/// 둘레의 [t] (0~1) 지점의 위치와 각도. 2026-12-01 시안 v3·v4 확정 내용.
BorderPose borderPoseAt(Rect rect, double radius, double t) {
  final r = _clampRadius(rect, radius);
  final w = rect.width - 2 * r; // 위·아래 곧은 구간 길이
  final h = rect.height - 2 * r; // 좌·우 곧은 구간 길이
  final arc = math.pi * r / 2;
  final perimeter = 2 * w + 2 * h + 4 * arc;
  var u = (t - t.floorToDouble()) * perimeter;
  const half = math.pi / 2;

  // 1) 아래쪽 면 오른쪽 절반
  if (u <= w / 2) return BorderPose(Offset(rect.center.dx + u, rect.bottom), 0);
  u -= w / 2;
  // 2) 오른쪽 아래 모서리
  if (u <= arc && r > 0) {
    final p = u / r;
    return BorderPose(
        Offset(rect.right - r + r * math.sin(p), rect.bottom - r + r * math.cos(p)), -p);
  }
  u -= arc;
  // 3) 오른쪽 면 (위로)
  if (u <= h) return BorderPose(Offset(rect.right, rect.bottom - r - u), -half);
  u -= h;
  // 4) 오른쪽 위 모서리
  if (u <= arc && r > 0) {
    final p = u / r;
    return BorderPose(
        Offset(rect.right - r + r * math.cos(p), rect.top + r - r * math.sin(p)), -half - p);
  }
  u -= arc;
  // 5) 위쪽 면 (왼쪽으로)
  if (u <= w) return BorderPose(Offset(rect.right - r - u, rect.top), -math.pi);
  u -= w;
  // 6) 왼쪽 위 모서리
  if (u <= arc && r > 0) {
    final p = u / r;
    return BorderPose(
        Offset(rect.left + r - r * math.sin(p), rect.top + r - r * math.cos(p)), -math.pi - p);
  }
  u -= arc;
  // 7) 왼쪽 면 (아래로)
  if (u <= h) return BorderPose(Offset(rect.left, rect.top + r + u), -3 * half);
  u -= h;
  // 8) 왼쪽 아래 모서리
  if (u <= arc && r > 0) {
    final p = u / r;
    return BorderPose(
        Offset(rect.left + r - r * math.cos(p), rect.bottom - r + r * math.sin(p)), -3 * half - p);
  }
  u -= arc;
  // 9) 아래쪽 면 왼쪽 절반 (가슴줄로 들어오는 구간)
  return BorderPose(Offset(rect.left + r + u, rect.bottom), -2 * math.pi);
}
