import 'dart:async';

import 'package:flutter/material.dart';

import '../services/voice_command_controller.dart';
import '../services/vibration_service.dart';

import '../screens/emergency_screen.dart';

/// Route name used for the SOS/Emergency screen so the navigator observer
/// can reliably recognise when the user is already on it.
const String kSosRouteName = '/emergency';

/// Tracks whether the SOS screen is currently the top route, so the global
/// gesture cannot push a second copy of it.
class SosRouteObserver extends NavigatorObserver {
  final _routes = <Route<dynamic>>[];
  bool get emergencyOnTop =>
      _routes.isNotEmpty && _routes.last.settings.name == kSosRouteName;
  bool get containsEmergency =>
      _routes.any((r) => r.settings.name == kSosRouteName);
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final i = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (i >= 0) _routes.removeAt(i);
    if (newRoute != null) _routes.insert(i < 0 ? _routes.length : i, newRoute);
  }
}

/// Observes raw pointers above the navigator without entering the gesture arena.
class SosGestureOverlay extends StatefulWidget {
  const SosGestureOverlay({
    super.key,
    required this.child,
    required this.navigatorKey,
    required this.observer,
  });
  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;
  final SosRouteObserver observer;
  static bool sosSwipeActive = false;

  @override
  State<SosGestureOverlay> createState() => _SosGestureOverlayState();
}

class _SosGestureOverlayState extends State<SosGestureOverlay> {
  final _origins = <int, Offset>{};
  final _positions = <int, Offset>{};
  Duration _first = Duration.zero;
  bool _blocked = false;
  Timer? _release;

  @override
  void initState() {
    super.initState();
    VoiceCommandController.openEmergency = _openSos;
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_positions.isEmpty) {
      _first = event.timeStamp;
      _blocked = false;
    }
    _origins[event.pointer] = _positions[event.pointer] = event.position;
    if (_positions.length >= 3) {
      _release?.cancel();
      SosGestureOverlay.sosSwipeActive = true;
      if (_positions.length > 3 ||
          event.timeStamp - _first > const Duration(milliseconds: 430))
        _blocked = true;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_positions.containsKey(event.pointer)) return;
    _positions[event.pointer] = event.position;
    if (_blocked ||
        _positions.length != 3 ||
        event.timeStamp - _first > const Duration(milliseconds: 1800))
      return;
    final motion = _positions.entries
        .map((entry) => entry.value - _origins[entry.key]!)
        .toList();
    final mean = motion.reduce((a, b) => a + b) / 3;
    if (mean.distance < 72) return;
    final direction = mean / mean.distance;
    if (motion.any((d) => d.dx * direction.dx + d.dy * direction.dy < 14))
      return;
    _blocked = true;
    _openSos();
  }

  void _end(PointerEvent event) {
    if (_positions.length >= 3) _blocked = true;
    _positions.remove(event.pointer);
    _origins.remove(event.pointer);
    if (_positions.isEmpty && SosGestureOverlay.sosSwipeActive) {
      _release?.cancel();
      _release = Timer(
        Duration.zero,
        () => SosGestureOverlay.sosSwipeActive = false,
      );
    }
  }

  @override
  void dispose() {
    _release?.cancel();
    SosGestureOverlay.sosSwipeActive = false;
    VoiceCommandController.openEmergency = null;
    super.dispose();
  }

  void _openSos() {
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null || widget.observer.emergencyOnTop) return;

    // Confirms the deliberate three-finger SOS gesture, so it obeys the
    // Haptic Feedback preference like every other UI action. The SOS alert
    // itself is driven separately by SosService and is never gated by this.
    VibrationService.instance.impactTap();
    if (widget.observer.containsEmergency) {
      navigator.popUntil(ModalRoute.withName(kSosRouteName));
      return;
    }
    navigator.push(
      PageRouteBuilder<void>(
        settings: const RouteSettings(name: kSosRouteName),
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, animation, secondaryAnimation) =>
            const EmergencyScreen(),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // A plain Listener with no overlay on top: there is no preview panel and no
    // transition, so nothing here may intercept or defer a hit test.
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _end,
      onPointerCancel: _end,
      child: widget.child,
    );
  }
}
