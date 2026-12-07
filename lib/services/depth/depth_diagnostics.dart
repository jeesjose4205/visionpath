import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../models/detected_object.dart';
import 'metric_depth.dart';

/// Aggregates one debug log per five seconds. Eligibility uses only visible
/// box size at model resolution, independent of whether a prediction succeeded.
class DepthDiagnostics {
  int _last = 0,
      frames = 0,
      attempts = 0,
      maps = 0,
      failed = 0,
      overall = 0,
      eligible = 0,
      eligibleValid = 0,
      fresh = 0,
      held = 0;
  int observedAtDetection = 0, globallyUnavailable = 0;
  int _invokes = 0,
      _nativeFailures = 0,
      _invokeUs = 0,
      _staleMaps = 0,
      _lastMapMs = 0;
  String _mapStats = "none";
  final _reasons = <String, int>{};
  String? _example;
  int samplingRejected = 0, trackingRejected = 0, motionRejected = 0;
  void reject(String reason) {
    final parts = reason.split('/');
    final code = parts.first;
    if (parts.length > 1) _example = reason;
    if (const {
      'mixedSurfaces',
      'insufficientPixels',
      'invalidBox',
      'unsupportedOrInvalidDepth',
    }.contains(code)) {
      samplingRejected++;
    }
    if (code == 'trackMismatch' || code == 'trackExpired') trackingRejected++;
    if (code == 'viewOrBoxMoved' ||
        code == 'objectMoved' ||
        code == 'viewMismatch') {
      motionRejected++;
    }
    _reasons.update(code, (n) => n + 1, ifAbsent: () => 1);
  }

  void inference(
    MetricDepthMap? produced,
    Duration invoke,
    String workerStatus,
    Duration stamp,
  ) {
    attempts++;
    if (invoke > Duration.zero) {
      _invokes++;
      _invokeUs += invoke.inMicroseconds;
    }
    if (workerStatus == 'inferenceError' ||
        workerStatus == 'workerWatchdog' ||
        workerStatus == 'workerError') {
      _nativeFailures++;
    }

    if (produced != null) {
      maps++;
    } else {
      failed++;
    }
    final m = produced;
    if (m != null) {
      _lastMapMs = stamp.inMilliseconds;
      _mapStats =
          '${m.cols}x${m.rows} min/median/max=${m.minimum.toStringAsFixed(2)}/${m.median.toStringAsFixed(1)}/${m.maximum.toStringAsFixed(2)}m validPct=${(100 * m.validFraction).toStringAsFixed(1)}';
    }
    if (produced == null) reject(workerStatus);
  }

  void frame({
    required Duration now,
    required int sourceId,
    required int cameraFrames,
    required Duration stamp,
    required Duration age,
    required Duration detector,
    bool active = false,
    Duration cameraAge = Duration.zero,
    required bool attempted,
    required Duration invoke,
    required MetricDepthMap? produced,
    required String status,
    required String workerStatus,
    required bool metricEnabled,
    required List<DetectedObject> objects,
    required int cols,
    required int rows,
  }) {
    frames++;
    if (!active) globallyUnavailable++;
    if (attempted) inference(produced, invoke, workerStatus, stamp);
    if (status == 'staleMap') _staleMaps++;
    for (final o in objects) {
      if (!metricEnabled || o.className == 'obstacle') continue;
      overall++;
      final r = o.boundingBox.intersect(const Rect.fromLTWH(0, 0, 1, 1));
      final qualifies = r.width * cols >= 8 && r.height * rows >= 8;
      if (qualifies) eligible++;
      if (o.hasDistance) {
        if (qualifies) eligibleValid++;
        if (o.distanceSource == DistanceSource.retained) {
          held++;
        } else if (o.distanceSource == DistanceSource.atDetection) {
          observedAtDetection++;
        } else {
          fresh++;
        }
      }
    }
    if (now.inMilliseconds - _last < 5000) return;
    _last = now.inMilliseconds;
    debugPrint(
      'VP_DEPTH camera=$cameraFrames yolo=$frames attempts=$attempts maps=$maps failed=$failed '
      'global=${active ? 'active' : 'unavailable'} cameraAgeMs=${cameraAge.inMilliseconds} source=$sourceId atMs=${stamp.inMilliseconds} ageMs=${age.inMilliseconds} yoloMs=${detector.inMilliseconds} '
      'invokeMs=${invoke.inMicroseconds / 1000} meanInvokeMs=${(_invokeUs / 1000 / (_invokes == 0 ? 1 : _invokes)).toStringAsFixed(1)} invokes=$_invokes nativeFailures=$_nativeFailures staleMaps=$_staleMaps map=$_mapStats mapAtMs=$_lastMapMs status=$status worker=$workerStatus '
      'eligible=$eligibleValid/$eligible overall=${fresh + held + observedAtDetection}/$overall fresh=$fresh retained=$held atDetection=$observedAtDetection unavailableFrames=$globallyUnavailable samplingReject=$samplingRejected trackReject=$trackingRejected motionReject=$motionRejected rejected=${overall - fresh - held - observedAtDetection} last=$_example reasons=$_reasons',
    );
  }
}
