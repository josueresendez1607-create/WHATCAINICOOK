import 'package:flutter/services.dart';

/// Controla el bloqueo de pantalla durante el modo cocina.
///
/// En Android usa un MethodChannel nativo (`whatcanicook/wakelock`).
/// En plataformas no compatibles falla en silencio.
class AppWakelock {
  AppWakelock._();

  static const MethodChannel _channel = MethodChannel('whatcanicook/wakelock');
  static bool _enabled = false;

  static bool get isEnabled => _enabled;

  static Future<void> enable() async {
    try {
      await _channel.invokeMethod<bool>('enable');
      _enabled = true;
    } catch (_) {
      // Plataforma no compatible o canal no disponible: no bloquear la UI.
    }
  }

  static Future<void> disable() async {
    try {
      await _channel.invokeMethod<bool>('disable');
      _enabled = false;
    } catch (_) {
      _enabled = false;
    }
  }
}
