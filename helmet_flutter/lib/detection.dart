import 'dart:math' as math;

class Detection {
  const Detection({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.label,
    required this.confidence,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;
  final String label;
  final double confidence;
}

List<Detection> decodeYoloOutput({
  required List<int> shape,
  required List<double> values,
  required int imageWidth,
  required int imageHeight,
  int inputSize = 320,
  double confidenceThreshold = 0.45,
  double iouThreshold = 0.45,
  int maxDetections = 30,
}) {
  if (shape.length != 3 ||
      shape.first != 1 ||
      imageWidth <= 0 ||
      imageHeight <= 0) {
    throw FormatException('Bentuk output atau ukuran gambar tidak didukung.');
  }

  final channelsFirst = shape[1] < shape[2];
  final channels = channelsFirst ? shape[1] : shape[2];
  final candidates = channelsFirst ? shape[2] : shape[1];
  if (channels < 6 || values.length < channels * candidates) {
    throw FormatException(
        'Output model tidak memiliki kanal kelas yang cukup.');
  }

  double valueAt(int channel, int candidate) => values[channelsFirst
      ? channel * candidates + candidate
      : candidate * channels + channel];

  final scale = math.min(inputSize / imageWidth, inputSize / imageHeight);
  final padX = (inputSize - imageWidth * scale) / 2;
  final padY = (inputSize - imageHeight * scale) / 2;
  final boxes = <Detection>[];

  for (var candidate = 0; candidate < candidates; candidate++) {
    final helmetConfidence = valueAt(4, candidate);
    final noHelmetConfidence = valueAt(5, candidate);
    final isNoHelmet = noHelmetConfidence >= helmetConfidence;
    final confidence = isNoHelmet ? noHelmetConfidence : helmetConfidence;
    if (!confidence.isFinite || confidence < confidenceThreshold) continue;

    // The exported TensorFlow model returns normalized xywh, not pixel values.
    final centerX = valueAt(0, candidate) * inputSize;
    final centerY = valueAt(1, candidate) * inputSize;
    final width = valueAt(2, candidate) * inputSize;
    final height = valueAt(3, candidate) * inputSize;
    if (![centerX, centerY, width, height].every((value) => value.isFinite) ||
        width <= 0 ||
        height <= 0) {
      continue;
    }

    final left = ((centerX - width / 2 - padX) / scale / imageWidth)
        .clamp(0.0, 1.0)
        .toDouble();
    final top = ((centerY - height / 2 - padY) / scale / imageHeight)
        .clamp(0.0, 1.0)
        .toDouble();
    final right = ((centerX + width / 2 - padX) / scale / imageWidth)
        .clamp(0.0, 1.0)
        .toDouble();
    final bottom = ((centerY + height / 2 - padY) / scale / imageHeight)
        .clamp(0.0, 1.0)
        .toDouble();
    if (right <= left || bottom <= top) continue;

    boxes.add(
      Detection(
        left: left,
        top: top,
        right: right,
        bottom: bottom,
        label: isNoHelmet ? 'NO HELMET' : 'HELMET',
        confidence: confidence,
      ),
    );
  }

  boxes.sort((a, b) => b.confidence.compareTo(a.confidence));
  final selected = <Detection>[];
  for (final box in boxes) {
    if (selected.any(
      (existing) =>
          existing.label == box.label &&
          _intersectionOverUnion(existing, box) > iouThreshold,
    )) {
      continue;
    }
    selected.add(box);
    if (selected.length >= maxDetections) break;
  }
  return selected;
}

double _intersectionOverUnion(Detection first, Detection second) {
  final left = math.max(first.left, second.left);
  final top = math.max(first.top, second.top);
  final right = math.min(first.right, second.right);
  final bottom = math.min(first.bottom, second.bottom);
  final intersection = math.max(0, right - left) * math.max(0, bottom - top);
  final firstArea = (first.right - first.left) * (first.bottom - first.top);
  final secondArea =
      (second.right - second.left) * (second.bottom - second.top);
  final union = firstArea + secondArea - intersection;
  return union <= 0 ? 0 : intersection / union;
}
