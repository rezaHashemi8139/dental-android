import 'package:flutter/widgets.dart';

/// The part of flutter_zxing the app uses, without camera or native code. The test build never opens the scanner.
class BarcodeScanner extends StatelessWidget {
  const BarcodeScanner({
    super.key,
    required this.controller,
    required this.onDetect,
    required this.overlayBuilder,
    required this.placeholderBuilder,
    required this.errorBuilder,
  });

  final ScannerController controller;
  final void Function(BarcodeCapture capture) onDetect;
  final Widget Function(BuildContext context, Object? state) overlayBuilder;
  final WidgetBuilder placeholderBuilder;
  final Widget Function(BuildContext context, Object error) errorBuilder;

  @override
  Widget build(BuildContext context) => placeholderBuilder(context);
}

class ScannerController {
  ScannerController({required this.formats, required this.scanWindow});

  final Set<BarcodeFormat> formats;
  final ScanWindow scanWindow;

  void dispose() {}
}

class ScanWindow {
  const ScanWindow.full();
}

enum BarcodeFormat { qrCode }

class BarcodeCapture {
  const BarcodeCapture(this.barcode);

  final Barcode barcode;
}

class Barcode {
  const Barcode(this.text);

  final String text;
}
