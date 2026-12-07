import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/ocr_service.dart';
import 'package:visionpath/services/text_guidance_service.dart';

void main() {
  test(
    'isolated viewer rows are outside the Abstract, while body values survive',
    () {
      final body = [
        (const Rect.fromLTRB(100, 210, 230, 234), 'Abstract'),
        (
          const Rect.fromLTRB(100, 250, 780, 270),
          'Wireless Mesh Communication System Using Wi-Fi Direct',
        ),
        (
          const Rect.fromLTRB(102, 278, 760, 298),
          'The reported value was 100% on page 10/31.',
        ),
      ];
      final viewer = [
        (const Rect.fromLTRB(10, 12, 240, 32), 'Research document.pdf'),
        (const Rect.fromLTRB(300, 68, 360, 86), '10/31'),
        (const Rect.fromLTRB(470, 68, 530, 86), '100%'),
      ];
      final region = OcrService.documentRegion([
        ...viewer,
        ...body,
      ], const Size(900, 600))!;
      expect(
        body.every(
          (l) =>
              region.contains(l.$1.topLeft) &&
              region.contains(l.$1.bottomRight),
        ),
        isTrue,
      );
      expect(viewer.any((l) => region.contains(l.$1.center)), isFalse);
      expect(OcrService.documentRegion(body, const Size(900, 600)), isNull);
      expect(
        OcrService.documentRegion([body.last], const Size(900, 600)),
        isNull,
      );
    },
  );

  test('complete text near a portrait or landscape edge captures on the second frame', () {
    for (final size in [const Size(540, 960), const Size(960, 540)]) {
      final service = TextGuidanceService();
      final region = Rect.fromLTRB(3 / size.width, .2, 1 - 3 / size.width, .8);
      expect(
        service.analyze([region], imageSize: size).phase,
        GuidancePhase.holding,
      );
      expect(
        service.analyze([
          region.shift(Offset(1 / size.width, 0)),
        ], imageSize: size).phase,
        GuidancePhase.ready,
      );
    }
  });
  test(
    'stable small label becomes ready, motion and failed exposure reset it',
    () {
      final service = TextGuidanceService();
      const label = Rect.fromLTWH(.2, .7, .13, .04);
      expect(service.analyze([label]).phase, GuidancePhase.holding);
      expect(service.analyze([label]).phase, GuidancePhase.ready);
      expect(
        service.analyze([label.shift(const Offset(.1, 0))]).phase,
        GuidancePhase.holding,
      );
      expect(service.analyze([], dark: true).direction, GuidanceDirection.dark);
      expect(
        service.analyze([label], blurred: true).direction,
        GuidanceDirection.focus,
      );
      expect(service.analyze([label]).phase, GuidancePhase.holding);
    },
  );
  test(
    'edge and lighting checks distinguish a dark frame and readable strokes',
    () {
      final pixels = Uint8List(40 * 40 * 4);
      const box = Rect.fromLTWH(0, 0, 1, 1);
      expect(OcrService.frameQuality(pixels, 40, 40, box).dark, isTrue);
      for (var i = 0; i < pixels.length; i += 4) {
        pixels.fillRange(i, i + 3, (i ~/ 4) % 4 == 0 ? 0 : 220);
      }
      expect(OcrService.frameQuality(pixels, 40, 40, box), (
        dark: false,
        blurred: false,
      ));
    },
  );
}
