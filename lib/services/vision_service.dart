import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:whatcanicook/core/config.dart';
import 'package:whatcanicook/core/result.dart';
import 'package:whatcanicook/models/ingredient.dart';
import 'package:whatcanicook/repositories/ai_cache_repository.dart';

class VisionAnalysis {
  const VisionAnalysis({
    required this.ingredients,
    required this.model,
    this.warning,
  });

  final List<DetectedIngredient> ingredients;
  final String model;
  final String? warning;
}

/// Cliente del backend seguro de WHATCANICOOK.
///
/// La app nunca contiene la clave de Gemini: envía la imagen al backend y
/// recibe únicamente la lista de ingredientes detectados.
class VisionService {
  VisionService({
    http.Client? client,
    String? baseUrl,
    AiCacheRepository? cache,
  }) : _client = client ?? http.Client(),
       _baseUrl = baseUrl ?? AppConfig.visionBaseUrl,
       _cacheRepo = cache;

  final http.Client _client;
  final String _baseUrl;
  final AiCacheRepository? _cacheRepo;

  static final Map<String, VisionAnalysis> _cache = <String, VisionAnalysis>{};
  static final Map<String, Future<AppResult<VisionAnalysis>>> _inFlight =
      <String, Future<AppResult<VisionAnalysis>>>{};
  static DateTime? _cooldownUntil;
  static String? _cooldownMessage;

  bool get isConfigured => _baseUrl.isNotEmpty;

  static bool get _inCooldown =>
      _cooldownUntil != null && DateTime.now().isBefore(_cooldownUntil!);

  static void _setCooldown({
    Duration duration = const Duration(seconds: 90),
    String? message,
  }) {
    final until = DateTime.now().add(duration);
    if (_cooldownUntil == null || until.isAfter(_cooldownUntil!)) {
      _cooldownUntil = until;
      _cooldownMessage = message;
    }
  }

  static String _fingerprint(Uint8List bytes) {
    // FNV-1a 64-bit simple para dedupe/caché local.
    var hash = 0xcbf29ce484222325;
    const prime = 0x100000001b3;
    for (final b in bytes) {
      hash ^= b;
      hash = (hash * prime) & 0xFFFFFFFFFFFFFFFF;
    }
    return '${bytes.length}:$hash';
  }

  Future<AppResult<VisionAnalysis>> analyze(File image) async {
    if (!isConfigured) {
      return const AppFailure(
        'El análisis de fotos no está disponible sin conexión. '
        'Puedes agregar ingredientes manualmente.',
      );
    }

    if (!await image.exists()) {
      return const AppFailure('No se encontró la imagen seleccionada.');
    }

    Uint8List bytes;
    try {
      bytes = await image.readAsBytes();
    } catch (_) {
      return const AppFailure('No se pudo leer la imagen seleccionada.');
    }
    if (bytes.isEmpty) {
      return const AppFailure('La imagen está vacía o no se pudo leer.');
    }
    const maxBytes = 12 * 1024 * 1024;
    if (bytes.length > maxBytes) {
      return const AppFailure(
        'La imagen supera el límite de 12 MB. Elige una imagen más ligera.',
      );
    }

    final key = _fingerprint(bytes);
    final cached = _cache[key];
    if (cached != null) return AppSuccess(cached);
    final persisted = await _cacheRepo?.get('vision:$key', kind: 'vision');
    if (persisted != null) {
      try {
        final analysis = VisionAnalysis(
          ingredients: (persisted['ingredients'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (e) =>
                    DetectedIngredient.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList(),
          model: persisted['model']?.toString() ?? 'desconocido',
          warning: persisted['warning']?.toString(),
        );
        _cache[key] = analysis;
        return AppSuccess(analysis);
      } catch (_) {}
    }

    if (_inCooldown) {
      return AppFailure(
        _cooldownMessage ??
            'El servicio de IA alcanzó un límite temporal. '
                'Espera un momento antes de volver a intentar o agrega ingredientes manualmente.',
      );
    }

    final inFlight = _inFlight[key];
    if (inFlight != null) return inFlight;

    final future = _analyzeBytes(bytes, key);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<AppResult<VisionAnalysis>> _analyzeBytes(
    Uint8List bytes,
    String key,
  ) async {
    try {
      final uri = Uri.parse('$_baseUrl/api/vision/ingredients');
      final request = http.MultipartRequest('POST', uri)
        ..files.add(
          http.MultipartFile.fromBytes('image', bytes, filename: 'photo.jpg'),
        );

      final streamed = await _client
          .send(request)
          .timeout(const Duration(seconds: 45));
      final response = await http.Response.fromStream(streamed);
      if (response.statusCode != 200) {
        String? serverMessage;
        int? upstreamStatus;
        String? errorType;
        try {
          final body = jsonDecode(response.body) as Map<String, dynamic>;
          serverMessage = body['error'] as String?;
          errorType = body['error_type']?.toString();
          final up = body['upstream_status'];
          if (up is num) upstreamStatus = up.toInt();
        } catch (_) {}
        final isRateLimit =
            response.statusCode == 429 ||
            upstreamStatus == 429 ||
            errorType == 'rate_limit' ||
            errorType == 'insufficient_quota';
        if (isRateLimit) {
          final isQuota = errorType == 'insufficient_quota';
          _setCooldown(
            duration: isQuota ? const Duration(minutes: 10) : const Duration(seconds: 90),
            message: serverMessage ??
                (isQuota
                    ? 'La cuota del servicio de IA está agotada o no disponible. Espera el restablecimiento de la cuota o revisa el plan de Groq en el servidor.'
                    : 'El servicio de IA alcanzó un límite temporal de solicitudes. Espera un momento antes de volver a intentar.'),
          );
        }
        return AppFailure(
          serverMessage ??
              'No se pudo analizar la foto en este momento. '
                  'Puedes agregar ingredientes manualmente.',
        );
      }

      final dynamic decodedRaw;
      try {
        decodedRaw = jsonDecode(response.body);
      } catch (_) {
        return const AppFailure(
          'La respuesta del servicio de IA no tuvo el formato esperado. Intenta de nuevo con otra foto.',
        );
      }
      if (decodedRaw is! Map) {
        return const AppFailure(
          'La respuesta del servicio de IA no tuvo el formato esperado. Intenta de nuevo con otra foto.',
        );
      }
      final decoded = Map<String, dynamic>.from(decodedRaw);
      final rawItems = decoded['ingredients'];
      final items = (rawItems is List ? rawItems : const [])
          .whereType<Map>()
          .map((e) => DetectedIngredient.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.name.trim().isNotEmpty)
          .toList();

      final analysis = VisionAnalysis(
        ingredients: items,
        model: decoded['model']?.toString() ?? 'desconocido',
        warning: decoded['warning']?.toString(),
      );
      _cache[key] = analysis;
      try {
        await _cacheRepo?.set(
          'vision:$key',
          kind: 'vision',
          ttl: const Duration(hours: 6),
          value: {
            'model': analysis.model,
            'warning': analysis.warning,
            'ingredients': items
                .map(
                  (e) => {
                    'name': e.name,
                    'confidence': e.confidence,
                    'quantity': e.quantity,
                    'unit': e.unit,
                    'category': e.category,
                    'key': e.key,
                    'uncertain': e.uncertain,
                  },
                )
                .toList(),
          },
        );
      } catch (_) {}
      return AppSuccess(analysis);
    } on TimeoutException {
      return const AppFailure(
        'El servicio de IA tard? demasiado en responder. '
        'Intenta de nuevo manualmente o agrega ingredientes manualmente.',
      );
    } on SocketException {
      return const AppFailure(
        'No se pudo conectar con el servicio de IA. '
        'Verifica la URL del backend, tu conexi?n y que el servidor est? activo.',
      );
    } on http.ClientException {
      return const AppFailure(
        'No se pudo conectar con el servicio de IA. '
        'Verifica la URL del backend y la conexi?n de red.',
      );
    } catch (_) {
      return const AppFailure(
        'No se pudo analizar la foto en este momento. '
        'Puedes intentarlo de nuevo o agregar ingredientes manualmente.',
      );
    }
  }

  Future<AppResult<bool>> checkHealth() async {
    if (!isConfigured) return const AppSuccess(false);
    try {
      final response = await _client
          .get(Uri.parse('$_baseUrl/api/health'))
          .timeout(const Duration(seconds: 8));
      return AppSuccess(response.statusCode == 200);
    } catch (_) {
      return const AppSuccess(false);
    }
  }

  void dispose() => _client.close();
}
