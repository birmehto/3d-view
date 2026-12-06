import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/scanner_bridge.dart';
import '../../../core/platform/scanner_models.dart';

final scannerCapabilitiesProvider =
    FutureProvider.autoDispose<ScannerCapabilities>((ref) {
      return ref.watch(scannerBridgeProvider).checkCapabilities();
    });
