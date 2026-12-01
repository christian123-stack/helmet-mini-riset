import 'package:flutter_test/flutter_test.dart';
import 'package:helmet_monitor/detection.dart';

void main() {
  test('decodes helmet classes and suppresses duplicate boxes by class', () {
    final values = List<double>.filled(6 * 2100, 0);
    _setCandidate(values, 0,
        centerX: 0.5, centerY: 0.5, scoreHelmet: 0.1, scoreNoHelmet: 0.9);
    _setCandidate(values, 1,
        centerX: 0.5, centerY: 0.5, scoreHelmet: 0.1, scoreNoHelmet: 0.8);
    _setCandidate(values, 2,
        centerX: 0.5, centerY: 0.5, scoreHelmet: 0.95, scoreNoHelmet: 0.05);

    final detections = decodeYoloOutput(
      shape: const [1, 6, 2100],
      values: values,
      imageWidth: 320,
      imageHeight: 320,
    );

    expect(detections, hasLength(2));
    expect(detections.map((detection) => detection.label), [
      'HELMET',
      'NO HELMET',
    ]);
    expect(detections.last.left, closeTo(0.375, 0.001));
    expect(detections.last.right, closeTo(0.625, 0.001));
  });

  test('maps boxes back through the letterbox padding', () {
    final values = List<double>.filled(6 * 2100, 0);
    _setCandidate(
      values,
      0,
      centerX: 0.5,
      centerY: 0.5,
      scoreHelmet: 0.1,
      scoreNoHelmet: 0.9,
    );

    final detections = decodeYoloOutput(
      shape: const [1, 6, 2100],
      values: values,
      imageWidth: 320,
      imageHeight: 160,
    );

    expect(detections, hasLength(1));
    expect(detections.single.top, closeTo(0.25, 0.001));
    expect(detections.single.bottom, closeTo(0.75, 0.001));
  });
}

void _setCandidate(
  List<double> output,
  int candidate, {
  required double centerX,
  required double centerY,
  required double scoreHelmet,
  required double scoreNoHelmet,
}) {
  const candidates = 2100;
  output[candidate] = centerX;
  output[candidates + candidate] = centerY;
  output[2 * candidates + candidate] = 0.25;
  output[3 * candidates + candidate] = 0.25;
  output[4 * candidates + candidate] = scoreHelmet;
  output[5 * candidates + candidate] = scoreNoHelmet;
}
