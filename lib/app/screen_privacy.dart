/// Keeps Runway's screen out of Android's Recents and screenshots while the
/// app lock is on (FLAG_SECURE, set in android/.../MainActivity.kt).
/// Elsewhere this does nothing.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract final class ScreenPrivacy {
  static const _channel = MethodChannel('runway/privacy');

  static bool get available =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Hides the screen from Recents and screenshots when [on].
  static Future<void> setSecure(bool on) async {
    if (!available) return;
    try {
      await _channel.invokeMethod<void>('setSecure', on);
    } on PlatformException catch (e) {
      debugPrint('Screen privacy unavailable: ${e.message}');
    } on MissingPluginException {
      // A build from before the channel existed.
    }
  }
}
