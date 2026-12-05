import 'dart:ui';

class CountOpportunity {
  CountOpportunity(this.amount, this.expires);
  final int amount;
  Duration expires;
  bool counted = false;
}

/// Coordinates are scaled by the shorter display dimension, preserving angles.
class BanknoteGesture {
  BanknoteGesture({this.onFirstStroke});
  final void Function()? onFirstStroke;
  void cancelStroke() => _clear();
  bool get betweenStrokes => _first != null;
  bool get inProgress => _bound != null;
  Duration get completionDeadline => _deadline;
  CountOpportunity? current, _bound;
  final _pointers = <int>{};
  Offset? _start, _last;
  (Offset, Offset)? _first;
  double _length = 0;
  Duration _deadline = Duration.zero;
  void reset() {
    current = null;
    _clear();
  }

  void _clear() {
    _bound = null;
    _first = null;
    _start = null;
  }

  void down(int id, Offset point, Duration now) {
    _pointers.add(id);
    if (_pointers.length != 1) {
      _clear();
      return;
    }
    if (now > _deadline || _first == null) {
      _clear();
      final event = current;
      if (event == null || event.counted || now > event.expires) return;
      _bound = event;
      _deadline = now + const Duration(milliseconds: 1900);
    }
    _start = _last = point;
    _length = 0;
  }

  void move(int id, Offset point) {
    if (!_pointers.contains(id) || _start == null) return;
    _length += (point - _last!).distance;
    _last = point;
  }

  void cancel(int id) {
    _pointers.remove(id);
    _clear();
  }

  int? up(int id, Offset point, Duration now) {
    move(id, point);
    _pointers.remove(id);
    final start = _start, event = _bound;
    _start = null;
    if (start == null || event == null || now > _deadline || event.counted) {
      _clear();
      return null;
    }
    final d = point - start;
    bool horizontal(Offset delta) => delta.dy.abs() <= delta.dx.abs() * .72;
    if (d.distance < .052 ||
        _length > d.distance * 1.65 ||
        (!horizontal(d) && d.dx.abs() > d.dy.abs() * .72)) {
      _clear();
      return null;
    }
    final first = _first;
    if (first == null) {
      _first = (start, point);
      onFirstStroke?.call();
      return null;
    }
    _clear();
    final f = first.$2 - first.$1;
    if (horizontal(f) == horizontal(d)) return null;
    double cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;
    if (cross(f, d).abs() < .62 * f.distance * d.distance) return null;
    final gap = start - first.$1;
    final t = cross(gap, d) / cross(f, d), u = cross(gap, f) / cross(f, d);
    if (t < -.20 || t > 1.20 || u < -.20 || u > 1.20) return null;
    event.counted = true;
    return event.amount;
  }
}
