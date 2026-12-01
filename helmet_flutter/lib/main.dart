import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:video_player/video_player.dart';

import 'api_config.dart';
import 'detection.dart';
import 'violation_history_page.dart';

const MethodChannel _videoFrameChannel =
    MethodChannel('helmet_monitor/video_frames');
const int modelInputSize = 320;
const double noHelmetConfidenceThreshold = 0.45;
const int inferenceFrameInterval = 4;
const Duration violationCooldown = Duration(seconds: 8);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const HelmetMonitorApp());
}

class HelmetMonitorApp extends StatelessWidget {
  const HelmetMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Helmet Monitor',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xff4f8cff),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const HelmetDetectionPage(),
    );
  }
}

class HelmetDetectionPage extends StatefulWidget {
  const HelmetDetectionPage({super.key});

  @override
  State<HelmetDetectionPage> createState() => _HelmetDetectionPageState();
}

class _HelmetDetectionPageState extends State<HelmetDetectionPage>
    with WidgetsBindingObserver {
  CameraController? _cameraController;
  VideoPlayerController? _videoController;
  Interpreter? _interpreter;
  IsolateInterpreter? _isolateInterpreter;
  Timer? _videoInferenceTimer;
  List<Detection> _detections = const [];
  bool _isInitializing = true;
  bool _isProcessingFrame = false;
  bool _isProcessingVideoFrame = false;
  bool _isVideoMode = false;
  bool _resumeVideoOnForeground = false;
  bool _isUploading = false;
  int _frameCount = 0;
  int _lastVideoFrameMs = -1;
  DateTime? _lastViolationUpload;
  double? _lastNoHelmetConfidence;
  String? _videoPath;
  String _status = 'Menyiapkan kamera dan model...';
  final TextEditingController _locationController =
      TextEditingController(text: 'Jalan rela');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    Interpreter? loadedInterpreter;
    IsolateInterpreter? loadedIsolate;
    CameraController? loadedController;
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw StateError('Kamera tidak ditemukan di perangkat.');
      }
      final camera = cameras.firstWhere(
        (description) => description.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      loadedInterpreter = _interpreter;
      if (loadedInterpreter == null) {
        final interpreterOptions = InterpreterOptions()..threads = 2;
        loadedInterpreter = await Interpreter.fromAsset(
          'assets/models/helmet.tflite',
          options: interpreterOptions,
        );
      }
      final outputShape = loadedInterpreter.getOutputTensor(0).shape;
      if (outputShape.length != 3 || outputShape.first != 1) {
        throw StateError(
          'Bentuk output model tidak didukung: $outputShape. '
          'Gunakan model YOLO TFLite tanpa NMS dari skrip ekspor.',
        );
      }
      loadedIsolate = _isolateInterpreter ??
          await IsolateInterpreter.create(address: loadedInterpreter.address);

      loadedController = CameraController(
        camera,
        ResolutionPreset.low,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await loadedController.initialize();
      await loadedController.startImageStream(_processCameraFrame);

      if (!mounted) {
        await loadedController.dispose();
        return;
      }
      setState(() {
        _interpreter = loadedInterpreter;
        _isolateInterpreter = loadedIsolate;
        _cameraController = loadedController;
        _status = 'Kamera aktif. Arahkan ke pengendara.';
        _isInitializing = false;
      });
    } catch (error) {
      await loadedController?.dispose();
      if (_isolateInterpreter == null) {
        await loadedIsolate?.close();
      }
      if (_interpreter == null) {
        loadedInterpreter?.close();
      }
      if (mounted) {
        setState(() {
          _status = 'Gagal memulai aplikasi: $error';
          _isInitializing = false;
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isVideoMode) {
      final videoController = _videoController;
      if (state == AppLifecycleState.inactive ||
          state == AppLifecycleState.paused) {
        _resumeVideoOnForeground = videoController?.value.isPlaying ?? false;
        unawaited(videoController?.pause());
      } else if (state == AppLifecycleState.resumed &&
          _resumeVideoOnForeground) {
        _resumeVideoOnForeground = false;
        unawaited(videoController?.play());
      }
      return;
    }

    final controller = _cameraController;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      if (controller != null) unawaited(controller.dispose());
      _cameraController = null;
    } else if (state == AppLifecycleState.resumed && mounted) {
      setState(() {
        _isInitializing = true;
        _status = 'Menyambungkan ulang kamera...';
      });
      unawaited(_initialize());
    }
  }

  Future<void> _processCameraFrame(CameraImage cameraImage) async {
    if (_isVideoMode || _isProcessingFrame || _isInitializing) return;
    _frameCount++;
    if (_frameCount % inferenceFrameInterval != 0) return;

    try {
      await _processImage(_cameraImageToRgb(cameraImage));
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Gagal memproses frame: $error');
      }
    }
  }

  Future<void> _processImage(img.Image source) async {
    final interpreter = _isolateInterpreter;
    if (_isProcessingFrame || _isInitializing || interpreter == null) return;

    _isProcessingFrame = true;
    try {
      final preparedImage = _letterbox(source, modelInputSize);
      final input = _makeInputTensor(preparedImage);
      final outputShape = _interpreter!.getOutputTensor(0).shape;
      final output = _makeZeroTensor(outputShape);
      await interpreter.run(input, output);
      final flatOutput = <double>[];
      _flattenTensor(output, flatOutput);
      final detections = decodeYoloOutput(
        shape: outputShape,
        values: flatOutput,
        imageWidth: source.width,
        imageHeight: source.height,
        inputSize: modelInputSize,
        confidenceThreshold: noHelmetConfidenceThreshold,
      );
      final noHelmetDetections = detections
          .where((detection) => detection.label == 'NO HELMET')
          .toList();
      final confidence = noHelmetDetections.isEmpty
          ? null
          : noHelmetDetections
              .map((detection) => detection.confidence)
              .reduce((first, second) => math.max(first, second).toDouble());

      if (!mounted) return;
      setState(() {
        _detections = detections;
        _lastNoHelmetConfidence = confidence;
        _status = confidence != null
            ? 'Terdeteksi NO HELMET '
                '(${(confidence * 100).toStringAsFixed(0)}%).'
            : detections.isEmpty
                ? 'Tidak ada objek helm terdeteksi.'
                : 'Objek helm terdeteksi.';
      });

      if (confidence != null && _canUploadViolation()) {
        _lastViolationUpload = DateTime.now();
        final evidence = Uint8List.fromList(img.encodeJpg(source, quality: 82));
        unawaited(_uploadViolation(evidence, confidence));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Gagal memproses frame: $error');
      }
    } finally {
      _isProcessingFrame = false;
    }
  }

  Future<void> _pickVideo() async {
    XFile? selectedVideo;
    try {
      selectedVideo = await ImagePicker().pickVideo(
        source: ImageSource.gallery,
      );
    } on PlatformException catch (error) {
      if (mounted) setState(() => _status = 'Gagal memilih video: $error');
      return;
    }
    final videoFile = selectedVideo;
    if (videoFile == null || !mounted) return;

    setState(() {
      _isInitializing = true;
      _status = 'Membuka video...';
    });
    await _stopCamera();
    await _disposeVideo();

    final videoController = VideoPlayerController.file(File(videoFile.path));
    try {
      await videoController.initialize();
      await videoController.setLooping(false);
      if (!mounted) {
        await videoController.dispose();
        return;
      }
      setState(() {
        _videoController = videoController;
        _videoPath = videoFile.path;
        _isVideoMode = true;
        _isInitializing = false;
        _detections = const [];
        _lastVideoFrameMs = -1;
        _status = 'Video siap. Mulai pemutaran untuk mendeteksi.';
      });
      _videoInferenceTimer?.cancel();
      _videoInferenceTimer = Timer.periodic(
        const Duration(milliseconds: 700),
        (_) => _processVideoFrame(),
      );
      await _processVideoFrame(force: true);
    } catch (error) {
      await videoController.dispose();
      if (mounted) {
        setState(() {
          _isVideoMode = false;
          _isInitializing = false;
          _status = 'Gagal membuka video: $error';
        });
      }
    }
  }

  Future<void> _processVideoFrame({bool force = false}) async {
    final controller = _videoController;
    final path = _videoPath;
    if (_isProcessingVideoFrame ||
        !_isVideoMode ||
        controller == null ||
        path == null ||
        !controller.value.isInitialized ||
        (!force && !controller.value.isPlaying) ||
        (!force &&
            controller.value.position.inMilliseconds == _lastVideoFrameMs)) {
      return;
    }

    _isProcessingVideoFrame = true;
    try {
      final position = controller.value.position;
      final bytes = await _videoFrameChannel.invokeMethod<Uint8List>(
        'extractFrame',
        {'path': path, 'timeMs': position.inMilliseconds},
      );
      if (bytes == null) {
        throw StateError('Gagal mengambil frame dari video.');
      }
      final frame = img.decodeImage(bytes);
      if (frame == null) {
        throw StateError('Frame video tidak dapat dibaca.');
      }
      await _processImage(frame);
      _lastVideoFrameMs = position.inMilliseconds;
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Gagal memproses video: $error');
      }
    } finally {
      _isProcessingVideoFrame = false;
    }
  }

  Future<void> _stopCamera() async {
    final controller = _cameraController;
    _cameraController = null;
    if (controller == null) return;
    if (controller.value.isStreamingImages) {
      await controller.stopImageStream();
    }
    await controller.dispose();
  }

  Future<void> _disposeVideo() async {
    _videoInferenceTimer?.cancel();
    _videoInferenceTimer = null;
    final controller = _videoController;
    _videoController = null;
    _videoPath = null;
    if (controller != null) await controller.dispose();
  }

  Future<void> _returnToCamera() async {
    await _disposeVideo();
    if (!mounted) return;
    setState(() {
      _isVideoMode = false;
      _isInitializing = true;
      _detections = const [];
      _lastNoHelmetConfidence = null;
      _status = 'Menyambungkan kamera...';
    });
    await _initialize();
  }

  void _openViolationHistory() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const ViolationHistoryPage(),
      ),
    );
  }

  bool _canUploadViolation() {
    final lastUpload = _lastViolationUpload;
    return !_isUploading &&
        (lastUpload == null ||
            DateTime.now().difference(lastUpload) >= violationCooldown);
  }

  Future<void> _uploadViolation(Uint8List jpeg, double confidence) async {
    setState(() => _isUploading = true);
    try {
      if (apiBaseUrl.contains('YOUR-API-HOST')) {
        throw StateError(
          'Atur API_BASE_URL ke alamat backend sebelum menjalankan aplikasi.',
        );
      }
      if (apiKey.isEmpty) {
        throw StateError('API_KEY belum dikonfigurasi untuk aplikasi.');
      }
      final baseUrl = apiBaseUrl.replaceFirst(RegExp(r'/+$'), '');
      final uri = Uri.parse('$baseUrl/api/helmet-violations');
      final request = http.MultipartRequest('POST', uri)
        ..headers['X-API-Key'] = apiKey
        ..fields['location'] = _locationController.text.trim()
        ..fields['confidence'] = confidence.toStringAsFixed(5)
        ..fields['captured_at'] = DateTime.now().toUtc().toIso8601String()
        ..files.add(
          http.MultipartFile.fromBytes(
            'evidence',
            jpeg,
            filename: 'helmet_violation.jpg',
            contentType: http.MediaType('image', 'jpeg'),
          ),
        );

      final streamedResponse = await request.send().timeout(
            const Duration(seconds: 15),
          );
      final response = await http.Response.fromStream(streamedResponse);
      if (response.statusCode != 201) {
        throw HttpException(
          'Server mengembalikan ${response.statusCode}: ${response.body}',
        );
      }
      final result = jsonDecode(response.body) as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _status =
              'Pelanggaran tersimpan ke database (ID ${result['id'] ?? '-'})';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Gagal menyimpan ke database: $error');
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  img.Image _cameraImageToRgb(CameraImage cameraImage) {
    if (cameraImage.planes.length < 3) {
      throw StateError('Kamera harus menghasilkan frame YUV420.');
    }
    final yPlane = cameraImage.planes[0];
    final uPlane = cameraImage.planes[1];
    final vPlane = cameraImage.planes[2];
    final output =
        img.Image(width: cameraImage.width, height: cameraImage.height);
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;

    for (var y = 0; y < cameraImage.height; y++) {
      final yRow = y * yPlane.bytesPerRow;
      final uvRowU = (y >> 1) * uPlane.bytesPerRow;
      final uvRowV = (y >> 1) * vPlane.bytesPerRow;
      for (var x = 0; x < cameraImage.width; x++) {
        final yValue = yPlane.bytes[yRow + x];
        final uValue = uPlane.bytes[uvRowU + (x >> 1) * uPixelStride] - 128;
        final vValue = vPlane.bytes[uvRowV + (x >> 1) * vPixelStride] - 128;
        final luminance = math.max(0, yValue - 16) * 1.164;
        final red = (luminance + 1.596 * vValue).round().clamp(0, 255);
        final green =
            (luminance - 0.392 * uValue - 0.813 * vValue).round().clamp(0, 255);
        final blue = (luminance + 2.017 * uValue).round().clamp(0, 255);
        output.setPixelRgb(x, y, red, green, blue);
      }
    }
    final controller = _cameraController;
    final orientation = controller?.description.sensorOrientation ?? 0;
    if (orientation == 0) return output;
    return img.copyRotate(output, angle: orientation);
  }

  img.Image _letterbox(img.Image source, int size) {
    final scale = math.min(size / source.width, size / source.height);
    final resizedWidth = (source.width * scale).round();
    final resizedHeight = (source.height * scale).round();
    final resized = img.copyResize(
      source,
      width: resizedWidth,
      height: resizedHeight,
      interpolation: img.Interpolation.linear,
    );
    final canvas = img.Image(width: size, height: size);
    img.fill(canvas, color: img.ColorRgb8(114, 114, 114));
    img.compositeImage(
      canvas,
      resized,
      dstX: (size - resizedWidth) ~/ 2,
      dstY: (size - resizedHeight) ~/ 2,
    );
    return canvas;
  }

  List<List<List<List<double>>>> _makeInputTensor(img.Image image) {
    return [
      List.generate(
        modelInputSize,
        (y) => List.generate(
          modelInputSize,
          (x) {
            final pixel = image.getPixel(x, y);
            return [
              pixel.r.toDouble() / 255.0,
              pixel.g.toDouble() / 255.0,
              pixel.b.toDouble() / 255.0,
            ];
          },
        ),
      ),
    ];
  }

  dynamic _makeZeroTensor(List<int> shape) {
    if (shape.length == 1) return List<double>.filled(shape.first, 0);
    return List.generate(shape.first, (_) => _makeZeroTensor(shape.sublist(1)));
  }

  void _flattenTensor(dynamic value, List<double> destination) {
    if (value is List) {
      for (final item in value) {
        _flattenTensor(item, destination);
      }
    } else if (value is num) {
      destination.add(value.toDouble());
    } else {
      throw StateError('Output model berisi nilai yang tidak didukung.');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stopCamera());
    unawaited(_disposeVideo());
    unawaited(_isolateInterpreter?.close());
    _interpreter?.close();
    _locationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _cameraController;
    final videoController = _videoController;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Deteksi Pelanggaran Helm'),
        actions: [
          IconButton(
            onPressed: _openViolationHistory,
            tooltip: 'Lihat data pelanggaran',
            icon: const Icon(Icons.storage_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ColoredBox(
                color: Colors.black,
                child: Center(
                  child: _isInitializing
                      ? const CircularProgressIndicator()
                      : _isVideoMode &&
                              videoController != null &&
                              videoController.value.isInitialized
                          ? AspectRatio(
                              aspectRatio: videoController.value.aspectRatio,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  VideoPlayer(videoController),
                                  CustomPaint(
                                    painter: DetectionPainter(_detections),
                                  ),
                                ],
                              ),
                            )
                          : controller != null && controller.value.isInitialized
                              ? CameraPreview(
                                  controller,
                                  child: CustomPaint(
                                    painter: DetectionPainter(_detections),
                                  ),
                                )
                              : Text(
                                  _status,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.white),
                                ),
                ),
              ),
            ),
            if (_isVideoMode && videoController != null)
              VideoProgressIndicator(
                videoController,
                allowScrubbing: true,
                padding: const EdgeInsets.symmetric(vertical: 8),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      labelText: 'Lokasi penjagaan',
                      border: OutlineInputBorder(),
                    ),
                    controller: _locationController,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _status,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  if (_lastNoHelmetConfidence != null)
                    Text(
                      'Confidence NO HELMET: '
                      '${(_lastNoHelmetConfidence! * 100).toStringAsFixed(1)}%',
                    ),
                  if (_isUploading) ...[
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                  ],
                  if (_isVideoMode && videoController != null) ...[
                    const SizedBox(height: 4),
                    Center(
                      child: IconButton.filledTonal(
                        onPressed: () async {
                          if (videoController.value.isPlaying) {
                            await videoController.pause();
                          } else {
                            await videoController.play();
                            await _processVideoFrame(force: true);
                          }
                          if (mounted) setState(() {});
                        },
                        tooltip: videoController.value.isPlaying
                            ? 'Jeda video'
                            : 'Putar video',
                        icon: Icon(
                          videoController.value.isPlaying
                              ? Icons.pause
                              : Icons.play_arrow,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isInitializing ||
                                  (!_isVideoMode && controller != null)
                              ? null
                              : _returnToCamera,
                          icon: const Icon(Icons.camera_alt_outlined),
                          label: const Text('Kamera'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isInitializing ? null : _pickVideo,
                          icon: const Icon(Icons.video_library_outlined),
                          label: const Text('Pilih Video'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _openViolationHistory,
                          icon: const Icon(Icons.list_alt),
                          label: const Text('Lihat Data'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DetectionPainter extends CustomPainter {
  const DetectionPainter(this.detections);

  final List<Detection> detections;

  @override
  void paint(Canvas canvas, Size size) {
    for (final detection in detections) {
      final color = detection.label == 'NO HELMET'
          ? const Color(0xffff3b30)
          : const Color(0xff34c759);
      final box = Rect.fromLTRB(
        detection.left * size.width,
        detection.top * size.height,
        detection.right * size.width,
        detection.bottom * size.height,
      );
      final border = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;
      canvas.drawRect(box, border);

      final label = '${detection.label} '
          '${(detection.confidence * 100).toStringAsFixed(0)}%';
      final textPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width);
      final labelTop = math.max(0, box.top - textPainter.height - 4).toDouble();
      canvas.drawRect(
        Rect.fromLTWH(
          box.left,
          labelTop,
          textPainter.width + 8,
          textPainter.height + 4,
        ),
        Paint()..color = color,
      );
      textPainter.paint(canvas, Offset(box.left + 4, labelTop + 2));
    }
  }

  @override
  bool shouldRepaint(DetectionPainter oldDelegate) =>
      oldDelegate.detections != detections;
}

class HttpException implements Exception {
  const HttpException(this.message);

  final String message;

  @override
  String toString() => message;
}
