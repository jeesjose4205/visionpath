import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Observes two short stationary taps without delaying child buttons or
/// competing with the screen's swipe and hold recognizers.
class DoubleTapStartRegion extends StatefulWidget {
  const DoubleTapStartRegion({
    super.key,
    required this.onStart,
    required this.child,
    this.excluded = const [],
  });
  final VoidCallback? onStart;
  final List<GlobalKey> excluded;
  final Widget child;

  @override
  State<DoubleTapStartRegion> createState() => _DoubleTapStartRegionState();
}

class _DoubleTapStartRegionState extends State<DoubleTapStartRegion> {
  final pointers = <int>{};
  PointerDownEvent? down;
  PointerUpEvent? previous;

  bool excluded(Offset global) => widget.excluded.any((key) {
    final box = key.currentContext?.findRenderObject();
    return box is RenderBox &&
        box.hasSize &&
        box.size.contains(box.globalToLocal(global));
  });

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) {
      pointers.add(event.pointer);
      down =
          pointers.length == 1 &&
              widget.onStart != null &&
              !excluded(event.position)
          ? event
          : null;
      if (down == null) previous = null;
    },
    onPointerMove: (event) {
      if (down != null &&
          (down!.position - event.position).distance > kTouchSlop)
        down = null;
    },
    onPointerCancel: (event) {
      pointers.remove(event.pointer);
      down = null;
      previous = null;
    },
    onPointerUp: (event) {
      pointers.remove(event.pointer);
      final start = down, first = previous;
      down = null;
      previous = null;
      if (start == null ||
          start.pointer != event.pointer ||
          event.timeStamp - start.timeStamp > kDoubleTapTimeout ||
          (event.position - start.position).distance > kTouchSlop ||
          widget.onStart == null)
        return;
      if (first != null &&
          event.timeStamp - first.timeStamp <= kDoubleTapTimeout &&
          (event.position - first.position).distance <= kDoubleTapSlop) {
        widget.onStart!();
      } else {
        previous = event;
      }
    },
    child: widget.child,
  );
}
