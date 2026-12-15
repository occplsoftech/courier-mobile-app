import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// True in the browser build (served at /app/ by the web console). Some phone-only features
/// (reading text from a photo, the native Razorpay sheet) are left out there. Overridable in tests.
final runsInBrowserProvider = Provider<bool>((ref) => kIsWeb);
