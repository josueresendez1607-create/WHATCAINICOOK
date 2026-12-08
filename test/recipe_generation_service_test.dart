import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whatcanicook/core/result.dart';
import 'package:whatcanicook/services/recipe_generation_service.dart';

Map<String, dynamic> _recipeJson(String id) => {
  'id': id,
  'title': 'Receta de prueba $id',
  'originalTitle': '',
  'description': 'Descripción verificada.',
  'sourceName': 'MyPlate (USDA)',
  'sourceUrl': 'https://www.myplate.gov/recipes/$id',
  'originalSource': 'USDA',
  'prepMinutes': 10,
  'cookMinutes': 5,
  'difficulty': 'Fácil',
  'difficultyIsEstimated': true,
  'servings': 2,
  'tags': ['comida', 'saludable'],
  'ingredients': [
    {'key': 'tomate', 'quantityText': '1 taza'},
  ],
  'steps': ['Paso 1'],
  'nutrition': {'calories': 180, 'proteinG': 8},
  'imageUrl': 'assets/images/recipes/myplate-frittata-jardin.jpg',
  'verified': true,
};

void main() {
  setUp(RecipeGenerationService.resetForTesting);
  test('parsea la selección verificada devuelta por el backend', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/recipes/generate');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['ingredients'], ['tomate', 'frijol']);
      expect(body['count'], 2);
      expect(body['filters'], ['comida']);

      return http.Response(
        jsonEncode({
          'mode': 'gemini',
          'model': 'gemini-3.8-flash',
          'selected': ['r1', 'r2'],
          'recipes': [_recipeJson('r1'), _recipeJson('r2')],
          'reasons': {'r1': 'Buena coincidencia'},
          'filledLocally': [],
          'totalCandidates': 13,
          'verifiedOnly': true,
          'warning': null,
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final service = RecipeGenerationService(
      client: client,
      baseUrl: 'http://localhost:5000',
    );
    final result = await service.generate(
      ingredients: const ['tomate', 'frijol'],
      count: 2,
      filters: const ['comida'],
    );

    expect(result, isA<AppSuccess<RecipeGenerationResult>>());
    final success = result as AppSuccess<RecipeGenerationResult>;
    expect(success.value.usedGemini, isTrue);
    expect(success.value.recipes, hasLength(2));
    expect(success.value.recipes.first.id, 'r1');
    expect(success.value.selectedIds, ['r1', 'r2']);
    expect(success.value.totalCandidates, 13);
  });

  test('expone el mensaje de error del backend', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({'error': 'No hay recetas para esos filtros.'}),
        422,
        headers: {'content-type': 'application/json'},
      );
    });

    final service = RecipeGenerationService(
      client: client,
      baseUrl: 'http://localhost:5000',
    );
    final result = await service.generate(ingredients: const ['tomate']);

    expect(result, isA<AppFailure<RecipeGenerationResult>>());
    expect(
      (result as AppFailure<RecipeGenerationResult>).message,
      'No hay recetas para esos filtros.',
    );
  });

  test('falla con mensaje claro si no hay backend configurado', () async {
    final service = RecipeGenerationService(
      client: MockClient((request) async => http.Response('{}', 200)),
      baseUrl: '',
    );
    final result = await service.generate(ingredients: const ['tomate']);

    expect(result, isA<AppFailure<RecipeGenerationResult>>());
    expect(
      (result as AppFailure<RecipeGenerationResult>).message,
      contains('Modo sin conexión'),
    );
  });

  test('parsea campos de diagnóstico Gemini en fallback local', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'mode': 'local',
          'model': null,
          'selected': ['r1'],
          'recipes': [_recipeJson('r1')],
          'reasons': {},
          'filledLocally': ['r1'],
          'totalCandidates': 13,
          'verifiedOnly': true,
          'warning': 'Gemini está temporalmente no disponible. Mostrando recetas del catálogo verificado.',
          'geminiErrorCode': 503,
          'geminiErrorType': 'unavailable',
          'geminiMessageSafe': 'Gemini está temporalmente no disponible.',
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final service = RecipeGenerationService(
      client: client,
      baseUrl: 'http://localhost:5000',
    );
    final result = await service.generate(ingredients: const ['tomate']);

    expect(result, isA<AppSuccess<RecipeGenerationResult>>());
    final success = result as AppSuccess<RecipeGenerationResult>;
    expect(success.value.usedGemini, isFalse);
    expect(success.value.geminiErrorCode, 503);
    expect(success.value.geminiErrorType, 'unavailable');
    expect(success.value.geminiMessageSafe, contains('no disponible'));
  });

  test(
    'mapea timeout de Flutter hacia backend como fallo de servidor',
    () async {
      final client = MockClient((request) async {
        throw TimeoutException('timeout');
      });
      final service = RecipeGenerationService(
        client: client,
        baseUrl: 'http://localhost:5000',
      );
      final result = await service.generate(ingredients: const ['tomate']);

      expect(result, isA<AppFailure<RecipeGenerationResult>>());
      final failure = result as AppFailure<RecipeGenerationResult>;
      expect(
        failure.message,
        'El servidor tardó demasiado en responder. Inténtalo nuevamente.',
      );
    },
  );

  test('propaga statusCode en errores 400/422', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({'error': 'Payload inválido'}),
        422,
        headers: {'content-type': 'application/json'},
      );
    });
    final service = RecipeGenerationService(
      client: client,
      baseUrl: 'http://localhost:5000',
    );
    final result = await service.generate(ingredients: const ['tomate']);

    expect(result, isA<AppFailure<RecipeGenerationResult>>());
    final failure = result as AppFailure<RecipeGenerationResult>;
    expect(failure.message, 'Payload inválido');
    expect(failure.statusCode, 422);
  });

  test('parsea tipos de error Gemini adicionales', () async {
    for (final type in [
      'invalid_response',
      'upstream_error',
      'not_configured',
    ]) {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'mode': 'local',
            'model': null,
            'selected': ['r1'],
            'recipes': [_recipeJson('r1')],
            'reasons': {},
            'filledLocally': ['r1'],
            'totalCandidates': 13,
            'verifiedOnly': true,
            'warning': 'fallback',
            'geminiErrorCode': type == 'upstream_error' ? 500 : null,
            'geminiErrorType': type,
            'geminiMessageSafe': 'safe',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final service = RecipeGenerationService(
        client: client,
        baseUrl: 'http://localhost:5000',
      );
      final result = await service.generate(ingredients: ['tomate', type]);
      final success = result as AppSuccess<RecipeGenerationResult>;
      expect(success.value.geminiErrorType, type);
    }
  });

  test(
    'no cachea fallback transitorio y bypassCache permite reintento',
    () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (calls == 1) {
          return http.Response(
            jsonEncode({
              'mode': 'local',
              'model': null,
              'selected': ['r1'],
              'recipes': [_recipeJson('r1')],
              'reasons': {},
              'filledLocally': ['r1'],
              'totalCandidates': 13,
              'verifiedOnly': true,
              'warning': 'timeout',
              'geminiErrorCode': null,
              'geminiErrorType': 'timeout',
              'geminiMessageSafe': 'timeout',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'mode': 'gemini',
            'model': 'gemini-3.8-flash',
            'selected': ['r1'],
            'recipes': [_recipeJson('r1')],
            'reasons': {'r1': 'ok'},
            'filledLocally': [],
            'totalCandidates': 13,
            'verifiedOnly': true,
            'warning': null,
            'geminiErrorCode': null,
            'geminiErrorType': null,
            'geminiMessageSafe': null,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final service = RecipeGenerationService(
        client: client,
        baseUrl: 'http://localhost:5000',
      );

      final first = await service.generate(ingredients: const ['tomate']);
      final second = await service.generate(
        ingredients: const ['tomate'],
        bypassCache: true,
      );

      expect(
        (first as AppSuccess<RecipeGenerationResult>).value.usedGemini,
        isFalse,
      );
      expect(
        (second as AppSuccess<RecipeGenerationResult>).value.usedGemini,
        isTrue,
      );
      expect(calls, 2);
    },
  );

  test('deduplica solicitudes en vuelo para la misma clave', () async {
    var calls = 0;
    final completer = Completer<http.Response>();
    final client = MockClient((request) async {
      calls++;
      return completer.future;
    });
    final service = RecipeGenerationService(
      client: client,
      baseUrl: 'http://localhost:5000',
    );

    final f1 = service.generate(ingredients: const ['tomate']);
    final f2 = service.generate(ingredients: const ['tomate']);
    completer.complete(
      http.Response(
        jsonEncode({
          'mode': 'gemini',
          'model': 'gemini-3.8-flash',
          'selected': ['r1'],
          'recipes': [_recipeJson('r1')],
          'reasons': {'r1': 'ok'},
          'filledLocally': [],
          'totalCandidates': 13,
          'verifiedOnly': true,
          'warning': null,
          'geminiErrorCode': null,
          'geminiErrorType': null,
          'geminiMessageSafe': null,
        }),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    final results = await Future.wait([f1, f2]);

    expect(calls, 1);
    expect(results[0], isA<AppSuccess<RecipeGenerationResult>>());
    expect(results[1], isA<AppSuccess<RecipeGenerationResult>>());
  });
}
