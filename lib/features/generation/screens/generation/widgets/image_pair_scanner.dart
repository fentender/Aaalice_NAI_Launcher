import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../../../infrastructure/platform/image_file_picker.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../../infrastructure/gateway/image_peer.dart';

class ImagePairScanner extends StatefulWidget {
  const ImagePairScanner({super.key});

  @override
  State<ImagePairScanner> createState() => _ImagePairScannerState();
}

class _ImagePairScannerState extends State<ImagePairScanner> {
  final _scanner = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool _invalid = false;
  bool _finished = false;
  bool _picking = false;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  void _read(BarcodeCapture? result) {
    if (_finished || !mounted || _picking) return;
    final value = result?.barcodes.firstOrNull?.rawValue;
    final pair = value == null ? null : ImagePair.parse(value);
    if (pair == null) {
      setState(() => _invalid = true);
      return;
    }
    _finished = true;
    Navigator.pop(context, pair);
  }

  Future<void> _fromFile() async {
    _picking = true;
    BarcodeCapture? scan;
    try {
      final image = await pickImageFiles();
      if (!mounted || image == null) return;
      scan = await _scanner.analyzeImage(image.files.single.path!);
    } on MobileScannerException {
      if (mounted) setState(() => _invalid = true);
      return;
    } finally {
      _picking = false;
    }
    _read(scan);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.localImage_scan)),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: MobileScanner(controller: _scanner, onDetect: _read),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _invalid ? l.localImage_badQr : l.localImage_scanHint,
                textAlign: TextAlign.center,
              ),
            ),
            TextButton.icon(
              onPressed: _fromFile,
              icon: const Icon(Icons.photo_library_outlined),
              label: Text(l.localImage_importQr),
            ),
          ],
        ),
      ),
    );
  }
}
