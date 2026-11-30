import 'package:flutter/material.dart';
import '../screens/currency_recognition_screen.dart';
import '../screens/familiar_faces_screen.dart';
import '../screens/navigate_screen.dart';
import '../screens/read_text_screen.dart';

enum _NavZone { topLeft, topRight, bottomLeft, bottomRight, center }

class ScreenGestureNavigator extends StatefulWidget {
  const ScreenGestureNavigator({
    super.key,
    required this.child,
    this.mode = ScreenGestureMode.auto,
  });

  final Widget child;
  final ScreenGestureMode mode;

  @override
  State<ScreenGestureNavigator> createState() => _ScreenGestureNavigatorState();
}

enum ScreenGestureMode {
  auto,
  navigateZones,
  swipeLeftToNavigate,
  swipeRightToNavigate,
  none,
}

class _ScreenGestureNavigatorState extends State<ScreenGestureNavigator> {
  static const double _minDistance = 60.0;
  static const double _minVelocity = 250.0;

  Offset? _start;
  _NavZone? _startZone;

  @override
  Widget build(BuildContext context) {
    if (widget.mode == ScreenGestureMode.none) {
      return widget.child;
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (details) {
        final size = MediaQuery.of(context).size;
        _start = details.localPosition;
        _startZone = _getZone(details.localPosition, size);
      },
      onPanEnd: (details) {
        if (_start == null) return;
        final velocity = details.velocity.pixelsPerSecond;
        final delta = details.localPosition - _start!;
        final absDx = delta.dx.abs();
        final absDy = delta.dy.abs();

        if (absDx < absDy) {
          _start = null;
          _startZone = null;
          return;
        }
        if (absDx < _minDistance && velocity.dx.abs() < _minVelocity) {
          _start = null;
          _startZone = null;
          return;
        }

        if (widget.mode == ScreenGestureMode.navigateZones &&
            _startZone != null) {
          _handleNavigateZones(_startZone!, delta.dx > 0);
          _start = null;
          _startZone = null;
          return;
        }

        if (widget.mode == ScreenGestureMode.swipeLeftToNavigate) {
          if (delta.dx < -_minDistance || velocity.dx < -_minVelocity) {
            _goBackOrToNavigate();
          }
          _start = null;
          _startZone = null;
          return;
        }

        if (widget.mode == ScreenGestureMode.swipeRightToNavigate) {
          if (delta.dx > _minDistance || velocity.dx > _minVelocity) {
            _goBackOrToNavigate();
          }
          _start = null;
          _startZone = null;
          return;
        }

        _start = null;
        _startZone = null;
      },
      child: widget.child,
    );
  }

  _NavZone _getZone(Offset pos, Size size) {
    final bool left = pos.dx < size.width / 2;
    final bool top = pos.dy < size.height / 2;
    if (top && !left) return _NavZone.topRight;
    if (!top && !left) return _NavZone.bottomRight;
    if (!top && left) return _NavZone.bottomLeft;
    if (top && left) return _NavZone.topLeft;
    return _NavZone.center;
  }

  void _handleNavigateZones(_NavZone zone, bool goingRight) {
    if (zone == _NavZone.topRight && !goingRight) {
      _goTo(const CurrencyRecognitionScreen());
      return;
    }
    if (zone == _NavZone.bottomRight && !goingRight) {
      _goTo(const FamiliarFacesScreen());
      return;
    }
    if (zone == _NavZone.bottomLeft && goingRight) {
      _goTo(const ReadTextScreen());
      return;
    }
  }

  void _goTo(Widget screen) {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    navigator.push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  void _goBackOrToNavigate() {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
      return;
    }
    navigator.pushReplacement(
      MaterialPageRoute<void>(builder: (_) => const NavigateScreen()),
    );
  }
}
