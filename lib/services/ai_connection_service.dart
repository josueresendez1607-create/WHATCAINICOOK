// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:nsd/nsd.dart';

import 'package:whatcanicook/repositories/backend_config_repository.dart';

enum AiConnectionStatus {
  searching,
  connected,
  notFound,
  reconnecting,
  backendError,
}

class AiConnectionSnapshot {
  const AiConnectionSnapshot({
    required this.status,
    required this.message,
    this.baseUrl,
    this.aiConfigured = false,
    this.lastCheckedAt,
  });

  final AiConnectionStatus status;
  final String message;
  final String? baseUrl;
  final bool aiConfigured;
  final DateTime? lastCheckedAt;

  AiConnectionSnapshot copyWith({
    AiConnectionStatus? status,
    String? message,
    String? baseUrl,
    bool clearBaseUrl = false,
    bool? aiConfigured,
    DateTime? lastCheckedAt,
  }) {
    return AiConnectionSnapshot(
      status: status ?? this.status,
      message: message ?? this.message,
      baseUrl: clearBaseUrl ? null : (baseUrl ?? this.baseUrl),
      aiConfigured: aiConfigured ?? this.aiConfigured,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    );
  }

  static const initial = AiConnectionSnapshot(
    status: AiConnectionStatus.searching,
    message: 'Buscando servidor WHATCANICOOK...',
  );
}

class AiConnectionService extends ChangeNotifier {
  AiConnectionService({
    required BackendConfigRepository configRepository,
    http.Client? httpClient,
    Connectivity? connectivity,
    Stream<List<ConnectivityResult>>? connectivityChanges,
    Future<void> Function(String baseUrl)? onBaseUrlChanged,
    Future<List<String>> Function()? discoverCandidates,
    Duration healthTimeout = const Duration(seconds: 3),
    Duration discoveryDuration = const Duration(seconds: 4),
  }) : _configRepository = configRepository,
       _http = httpClient ?? http.Client(),
       _connectivity = connectivity ?? Connectivity(),
       _connectivityChanges = connectivityChanges,
       _onBaseUrlChanged = onBaseUrlChanged,
       _discoverCandidates = discoverCandidates,
       _healthTimeout = healthTimeout,
       _discoveryDuration = discoveryDuration;

  static const serviceType = '_whatcanicook._tcp';

  final BackendConfigRepository _configRepository;
  final http.Client _http;
  final Connectivity _connectivity;
  final Stream<List<ConnectivityResult>>? _connectivityChanges;
  final Future<void> Function(String baseUrl)? _onBaseUrlChanged;
  final Future<List<String>> Function()? _discoverCandidates;
  final Duration _healthTimeout;
  final Duration _discoveryDuration;

  AiConnectionSnapshot _snapshot = AiConnectionSnapshot.initial;
  AiConnectionSnapshot get snapshot => _snapshot;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool _started = false;
  bool _disposed = false;
  bool _refreshing = false;
  bool _refreshQueued = false;
  Timer? _retryTimer;
  Timer? _healthTimer;
  int _retryAttempt = 0;
  String? _lastKnownGoodBaseUrl;

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    try {
      final stream =
          _connectivityChanges ?? _connectivity.onConnectivityChanged;
      _connectivitySub = stream.listen((results) {
        final hasNetwork = results.any((r) => r != ConnectivityResult.none);
        if (hasNetwork) {
          unawaited(refresh());
        } else {
          _setSearchingState(
            status: AiConnectionStatus.notFound,
            message: 'Sin red. Buscaremos el servidor cuando vuelva la conexión.',
            clearActiveUrl: true,
          );
        }
      });
    } catch (_) {
      // Plataforma sin soporte de conectividad: continuar con refresh.
    }
    await refresh();
  }

  Future<void> refresh() async {
    if (_disposed) return;
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshQueued = false;
        await _refreshOnce();
      } while (_refreshQueued && !_disposed);
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _refreshOnce() async {
    final hadConnection = _snapshot.status == AiConnectionStatus.connected ||
        (_snapshot.status == AiConnectionStatus.reconnecting &&
            _lastKnownGoodBaseUrl != null);
    _setSnapshot(
      _snapshot.copyWith(
        status: hadConnection
            ? AiConnectionStatus.reconnecting
            : AiConnectionStatus.searching,
        message: hadConnection
            ? 'Conexión perdida. Intentando reconectar...'
            : 'Buscando servidor WHATCANICOOK...',
      ),
    );

    final cached = await _configRepository.getBaseUrl();
    final discovered = await _discoverCandidatesList();
    final candidates = <String>[
      ...discovered,
      if (cached.isNotEmpty) cached,
    ];

    if (discovered.isNotEmpty) {
      _setSnapshot(
        _snapshot.copyWith(
          status: hadConnection
              ? AiConnectionStatus.reconnecting
              : AiConnectionStatus.searching,
          message: 'Servidor encontrado. Verificando conexión...',
        ),
      );
    } else if (candidates.isNotEmpty) {
      _setSnapshot(
        _snapshot.copyWith(
          status: hadConnection
              ? AiConnectionStatus.reconnecting
              : AiConnectionStatus.searching,
          message: 'Verificando conexión...',
        ),
      );
    }

    final validated = await _validateFirstReachable(candidates);
    if (_disposed) return;
    if (validated != null) {
      if (validated.status == AiConnectionStatus.connected) {
        await _applyValidBaseUrl(validated);
        return;
      }
      if (validated.status == AiConnectionStatus.backendError) {
        await _clearActiveBaseUrl();
        if (_disposed) return;
        _setSnapshot(validated.copyWith(clearBaseUrl: true));
        _scheduleRetry();
        return;
      }
    }

    // No se encontró backend alcanzable. No conservar URL obsoleta activa.
    await _clearActiveBaseUrl();
    if (_disposed) return;

    final hadConfiguredUrl = cached.isNotEmpty || _lastKnownGoodBaseUrl != null;
    final status = hadConfiguredUrl
        ? AiConnectionStatus.reconnecting
        : AiConnectionStatus.notFound;
    final message = hadConfiguredUrl
        ? 'Conexión perdida. Intentando reconectar...'
        : 'No se encontró el servidor. Comprueba que Flask esté iniciado y que el teléfono y la PC compartan una conexión de red.';
    _setSnapshot(
      AiConnectionSnapshot(
        status: status,
        message: message,
        aiConfigured: false,
        lastCheckedAt: DateTime.now(),
      ),
    );
    _scheduleRetry();
  }

  Future<void> _applyValidBaseUrl(AiConnectionSnapshot validated) async {
    _retryAttempt = 0;
    final discoveredUrl = validated.baseUrl;
    if (discoveredUrl != null && discoveredUrl.isNotEmpty) {
      await _configRepository.setBaseUrl(discoveredUrl);
      final onBaseUrlChanged = _onBaseUrlChanged;
      if (onBaseUrlChanged != null) {
        await onBaseUrlChanged(discoveredUrl);
      }
      _lastKnownGoodBaseUrl = discoveredUrl;
    }
    _setSnapshot(validated);
    _scheduleHealthCheck();
  }

  Future<void> _clearActiveBaseUrl() async {
    final onBaseUrlChanged = _onBaseUrlChanged;
    if (onBaseUrlChanged != null) {
      await onBaseUrlChanged('');
    }
  }

  void _setSearchingState({
    required AiConnectionStatus status,
    required String message,
    bool clearActiveUrl = false,
  }) {
    if (clearActiveUrl) {
      unawaited(_clearActiveBaseUrl());
    }
    _setSnapshot(
      AiConnectionSnapshot(
        status: status,
        message: message,
        aiConfigured: false,
        lastCheckedAt: DateTime.now(),
      ),
    );
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed) return;
    _healthTimer?.cancel();
    _retryTimer?.cancel();
    _retryAttempt = (_retryAttempt + 1).clamp(1, 6);
    final seconds = <int>[2, 5, 10, 20, 30, 60][_retryAttempt - 1];
    _retryTimer = Timer(Duration(seconds: seconds), () {
      unawaited(refresh());
    });
  }

  void _scheduleHealthCheck() {
    if (_disposed) return;
    _retryTimer?.cancel();
    _healthTimer?.cancel();
    _healthTimer = Timer(const Duration(seconds: 20), () {
      unawaited(refresh());
    });
  }

  Future<List<String>> _discoverCandidatesList() async {
    final candidates = <String>{};
    final discoverCandidates = _discoverCandidates;
    if (discoverCandidates != null) {
      try {
        for (final c in await discoverCandidates()) {
          final normalized = _normalizeBaseUrl(c);
          if (normalized != null) candidates.add(normalized);
        }
      } catch (_) {}
      return candidates.toList();
    }

    Discovery? discovery;
    void addCandidate(Service service, ServiceStatus status) {
      if (status != ServiceStatus.found) return;
      final port = service.port;
      if (port == null || port <= 0) return;
      final host = _pickHost(service);
      if (host != null) {
        final normalized = _normalizeBaseUrl('http://$host:$port');
        if (normalized != null) candidates.add(normalized);
      }
      for (final addr in service.addresses ?? const <InternetAddress>[]) {
        final v = addr.address.trim();
        if (v.isEmpty) continue;
        final normalized = _normalizeBaseUrl('http://$v:$port');
        if (normalized != null) candidates.add(normalized);
      }
    }

    try {
      discovery = await startDiscovery(
        serviceType,
        autoResolve: true,
        ipLookupType: IpLookupType.v4,
      );
      discovery.addServiceListener(addCandidate);
      for (final service in discovery.services) {
        addCandidate(service, ServiceStatus.found);
      }
      await Future<void>.delayed(_discoveryDuration);
      for (final service in discovery.services) {
        addCandidate(service, ServiceStatus.found);
      }
    } catch (_) {
      // NSD puede no estar disponible; fallback a URL guardada.
    } finally {
      if (discovery != null) {
        try {
          await stopDiscovery(discovery);
        } catch (_) {}
      }
    }
    return candidates.toList();
  }

  Future<AiConnectionSnapshot?> _validateFirstReachable(
    List<String> candidates,
  ) async {
    final seen = <String>{};
    AiConnectionSnapshot? backendError;
    for (final candidate in candidates) {
      if (_disposed) return null;
      final normalized = _normalizeBaseUrl(candidate);
      if (normalized == null || !seen.add(normalized)) continue;
      final validated = await _validateBaseUrl(normalized);
      if (validated == null) continue;
      if (validated.status == AiConnectionStatus.connected) return validated;
      if (validated.status == AiConnectionStatus.backendError &&
          backendError == null) {
        backendError = validated;
      }
    }
    return backendError;
  }

  String? _pickHost(Service service) {
    final host = service.host?.trim();
    if (host != null && host.isNotEmpty) {
      return host.endsWith('.') ? host.substring(0, host.length - 1) : host;
    }
    return null;
  }

  Future<AiConnectionSnapshot?> _validateBaseUrl(String baseUrl) async {
    final normalized = _normalizeBaseUrl(baseUrl);
    if (normalized == null) return null;
    try {
      final uri = Uri.parse('$normalized/api/health');
      final res = await _http.get(uri).timeout(_healthTimeout);
      if (res.statusCode != 200) {
        return AiConnectionSnapshot(
          status: AiConnectionStatus.backendError,
          message: 'Servidor no disponible.',
          baseUrl: normalized,
          aiConfigured: false,
          lastCheckedAt: DateTime.now(),
        );
      }
      final decoded = jsonDecode(res.body);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final ok = map['status']?.toString() == 'ok';
      final app = map['app']?.toString();
      if (!ok || app != 'whatcanicook') return null;
      final aiConfigured = map['aiConfigured'] == true ||
          map['groqConfigured'] == true ||
          map['aiProvider']?.toString() == 'groq';
      return AiConnectionSnapshot(
        status: AiConnectionStatus.connected,
        message: 'Servidor conectado.',
        baseUrl: normalized,
        aiConfigured: aiConfigured,
        lastCheckedAt: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  String? _normalizeBaseUrl(String value) {
    var v = value.trim();
    if (v.isEmpty) return null;
    if (!v.contains('://')) v = 'http://$v';
    v = v.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(v);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
      return null;
    }
    if (uri.host.isEmpty) return null;
    return uri.toString().replaceAll(RegExp(r'/+$'), '');
  }

  void _setSnapshot(AiConnectionSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _healthTimer?.cancel();
    _connectivitySub?.cancel();
    _http.close();
    super.dispose();
  }
}
