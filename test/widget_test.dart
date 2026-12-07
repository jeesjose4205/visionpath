import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:visionpath/main.dart';
import 'package:visionpath/screens/navigate_screen.dart';
import 'package:visionpath/services/camera_service.dart';
import 'package:visionpath/services/object_detection_service.dart';

void main() {
  testWidgets('VisionPathApp boots straight into the Navigate screen', (
    WidgetTester tester,
  ) async {
    // Phone-portrait surface, matching a real device.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const VisionPathApp());
    await tester.pump();

    expect(find.byType(NavigateScreen), findsOneWidget);
    final screen = tester.element(find.byType(NavigateScreen));
    final camera = screen.read<CameraService>();
    final detector = screen.read<ObjectDetectionService>();
    tester.element(find.byType(VisionPathApp)).markNeedsBuild();
    await tester.pump();
    expect(screen.read<CameraService>(), same(camera));
    expect(screen.read<ObjectDetectionService>(), same(detector));
  });
}
