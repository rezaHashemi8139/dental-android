import 'dart:typed_data';

import 'package:flutter/widgets.dart';

/// The part of camera the app uses. There is no camera.
Future<List<CameraDescription>> availableCameras() async => const [];

enum CameraLensDirection { front, back, external }

enum ResolutionPreset { veryHigh }

enum ImageFormatGroup { nv21 }

class CameraDescription {
  const CameraDescription({required this.lensDirection, required this.sensorOrientation});

  final CameraLensDirection lensDirection;
  final int sensorOrientation;
}

class Plane {
  const Plane(this.bytes);

  final Uint8List bytes;
}

class CameraImage {
  const CameraImage(this.width, this.height, this.planes);

  final int width;
  final int height;
  final List<Plane> planes;
}

class CameraController {
  CameraController(
    this.description,
    ResolutionPreset preset, {
    bool enableAudio = true,
    ImageFormatGroup? imageFormatGroup,
  });

  final CameraDescription description;

  Future<void> initialize() async {}
  Future<void> startImageStream(void Function(CameraImage image) onAvailable) async {}
  Future<void> stopImageStream() async {}
  Future<void> dispose() async {}
}

class CameraPreview extends StatelessWidget {
  const CameraPreview(this.controller, {super.key});

  final CameraController controller;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
