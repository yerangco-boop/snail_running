/// 실제로 거리가 늘고 있던 시간만 세는 시계.
/// 시간 목표일 때 테두리 달팽이가 서 있는 동안에는 제자리 달리기를 하도록 하는 데 씀.
class MovingClock {
  /// 거리가 마지막으로 늘어난 뒤 이 시간(초) 안에는 움직이는 중으로 봄.
  /// 위치 값이 몇 초씩 건너뛰어 들어와도 달팽이가 멈칫하지 않게 하는 여유 (임의로 정한 값)
  static const int graceSeconds = 5;

  int seconds = 0;
  double _lastDistanceKm = 0;
  int _sinceGain = graceSeconds;

  /// 1초마다 지금까지의 거리를 넣어 부름
  void tick(double distanceKm) {
    if (distanceKm > _lastDistanceKm) {
      _sinceGain = 0;
    } else {
      _sinceGain++;
    }
    _lastDistanceKm = distanceKm;
    if (_sinceGain < graceSeconds) seconds++;
  }

  void reset() {
    seconds = 0;
    _lastDistanceKm = 0;
    _sinceGain = graceSeconds;
  }
}
