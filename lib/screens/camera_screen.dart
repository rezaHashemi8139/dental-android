import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

/// The in-app camera for a photo of a paper (FR-25). The photo is one frame of the live picture, so it only ever is in
/// memory: the camera package's own way to take a picture writes a file. Always dark, like the scanner.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  CameraController? _camera;
  bool _failed = false;
  bool _taking = false;
  Uint8List? _photo;

  static const _soft = Color(0xFFE5E5E5);

  /// The brightness settles in the first frames after the stream starts.
  static const _frameToKeep = 4;
  static const _frameLimit = Duration(seconds: 6);

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    CameraController? camera;
    try {
      final cameras = await availableCameras();
      final back = cameras.firstWhere(
        (it) => it.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      camera = CameraController(
        back,
        ResolutionPreset.veryHigh,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.nv21,
      );
      await camera.initialize();
      if (!mounted) return await camera.dispose();
      setState(() => _camera = camera);
    } catch (_) {
      // No camera, taken by another app, or refused by Android.
      unawaited(camera?.dispose().catchError((Object _) {}));
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    unawaited(_camera?.dispose().catchError((Object _) {}));
    super.dispose();
  }

  Future<void> _take() async {
    final camera = _camera;
    if (camera == null || _taking) return;
    setState(() {
      _taking = true;
      _failed = false;
    });
    Uint8List? photo;
    try {
      photo = await _frame(camera);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _taking = false;
      _photo = photo;
      _failed = photo == null;
    });
  }

  Future<Uint8List?> _frame(CameraController camera) async {
    final arrived = Completer<CameraImage>();
    var count = 0;
    await camera.startImageStream((image) {
      if (++count == _frameToKeep && !arrived.isCompleted) arrived.complete(image);
    });
    final CameraImage image;
    try {
      image = await arrived.future.timeout(_frameLimit);
    } finally {
      await camera.stopImageStream();
    }
    return widget.controller.phoneMedia.photoFromFrame(
      image.planes.first.bytes,
      width: image.width,
      height: image.height,
      degrees: camera.description.sensorOrientation,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final camera = _camera;
    final photo = _photo;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: AppColors.scannerBackground,
        body: SafeArea(
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: AppColors.scannerText),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: IconButton(
                    onPressed: widget.controller.closeCamera,
                    tooltip: l.mobileQrBack,
                    color: AppColors.scannerText,
                    icon: const Icon(Icons.arrow_back),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: photo != null
                        ? Image.memory(photo, fit: BoxFit.contain)
                        : camera != null
                        ? CameraPreview(camera)
                        : _failed
                        ? null
                        : const SmallSpinner(color: _soft),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          photo != null
                              ? l.mobilePhotosCheck
                              : _failed
                              ? l.mobilePhotosCameraFailed
                              : l.mobilePhotosCameraHint,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 14, height: 1.7, color: _soft),
                        ),
                      ),
                      if (photo != null)
                        Row(
                          spacing: 10,
                          children: [
                            Expanded(
                              child: FilledButton(
                                key: const Key('usePhoto'),
                                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                                onPressed: () => widget.controller.closeCamera(photo),
                                child: Text(l.mobilePhotosUse),
                              ),
                            ),
                            Expanded(
                              child: OutlinedButton(
                                key: const Key('photoAgain'),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(48),
                                  foregroundColor: AppColors.scannerText,
                                  side: const BorderSide(color: Color(0x73FFFFFF)),
                                ),
                                onPressed: () => setState(() => _photo = null),
                                child: Text(l.mobilePhotosAgain),
                              ),
                            ),
                          ],
                        )
                      else
                        FilledButton.icon(
                          key: const Key('takePhoto'),
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                          onPressed: camera == null || _taking ? null : _take,
                          icon: _taking
                              ? const SmallSpinner(color: AppColors.onBrand)
                              : const Icon(Icons.photo_camera_outlined, size: 20),
                          label: Text(l.mobilePhotosTake),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
