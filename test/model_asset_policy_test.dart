import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'disputed Places365 weights are not packaged while verified models remain',
    () async {
      final assets = (await AssetManifest.loadFromAssetBundle(rootBundle))
          .listAssets();
      expect(assets, isNot(contains('assets/ml/places365_resnet18.tflite')));
      expect(assets, contains('assets/ml/deeplab_ade20k32.tflite'));
    },
  );
}
