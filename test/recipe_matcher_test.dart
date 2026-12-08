import 'package:flutter_test/flutter_test.dart';
import 'package:whatcanicook/models/recipe.dart';
import 'package:whatcanicook/models/recipe_match.dart';
import 'package:whatcanicook/services/recipe_matcher.dart';

Recipe _recipe({
  required String id,
  required List<String> keys,
  int? calories = 180,
  int? protein = 10,
  List<String> tags = const ['comida'],
}) {
  return Recipe.fromJson({
    'id': id,
    'title': id,
    'description': 'desc',
    'sourceName': 'MyPlate (USDA)',
    'sourceUrl': 'https://www.myplate.gov/recipes/$id',
    'originalSource': 'USDA',
    'prepMinutes': 10,
    'cookMinutes': null,
    'difficulty': 'Fácil',
    'difficultyIsEstimated': true,
    'servings': 2,
    'tags': tags,
    'ingredients': [
      for (final key in keys) {'key': key, 'quantityText': '1 unidad'},
    ],
    'steps': ['Paso 1'],
    'nutrition': {
      'calories': calories,
      'proteinG': protein,
      'carbsG': 20,
      'fatG': 5,
    },
    'verified': true,
  });
}

void main() {
  final matcher = const RecipeMatcher();
  final recipes = [
    _recipe(id: 'a', keys: ['tomate', 'cebolla', 'sal']),
    _recipe(id: 'b', keys: ['tomate', 'pollo', 'arroz', 'sal']),
    _recipe(
      id: 'vegetariana',
      keys: ['tomate'],
      tags: const ['comida', 'vegetariana', 'saludable'],
    ),
  ];

  test('ordena por mayor coincidencia', () {
    final result = matcher.match(
      recipes: recipes,
      availableKeys: {'tomate', 'cebolla', 'sal'},
    );
    expect(result.first.recipe.id, 'a');
    expect(result.first.matchScore, 1.0);
    expect(result.first.missing, isEmpty);
  });

  test('calcula ingredientes faltantes', () {
    final result = matcher.match(recipes: recipes, availableKeys: {'tomate'});
    final b = result.firstWhere((item) => item.recipe.id == 'b');
    expect(b.missing.length, 3);
  });

  test('filtra por tag y ordena por menor tiempo', () {
    final quick = _recipe(
      id: 'rapida',
      keys: ['tomate'],
      tags: const ['comida', 'rapida'],
    );
    final slow = Recipe.fromJson({
      'id': 'lenta',
      'title': 'lenta',
      'description': 'desc',
      'sourceName': 'MyPlate (USDA)',
      'sourceUrl': 'https://www.myplate.gov/recipes/lenta',
      'originalSource': 'USDA',
      'prepMinutes': 20,
      'cookMinutes': 40,
      'difficulty': 'Fácil',
      'difficultyIsEstimated': true,
      'servings': 2,
      'tags': const ['comida'],
      'ingredients': const [
        {'key': 'tomate', 'quantityText': '1 unidad'},
      ],
      'steps': const ['Paso 1'],
      'nutrition': const {'calories': 100},
      'verified': true,
    });
    final result = matcher.match(
      recipes: [slow, quick],
      availableKeys: const {},
      filters: const [RecipeFilter.comida],
      sort: RecipeSort.time,
    );
    expect(result.length, 2);
    expect(result.first.recipe.id, 'rapida');
  });

  test('combinaci?n de filtros sin coincidencias devuelve lista vac?a', () {
    final onlyBreakfast = [
      _recipe(
        id: 'breakfast',
        keys: ['huevo'],
        tags: const ['desayuno', 'vegetariana'],
      ),
    ];
    final result = matcher.match(
      recipes: onlyBreakfast,
      availableKeys: {'huevo'},
      filters: const [RecipeFilter.bebidas],
    );
    expect(result, isEmpty);
  });

  test('coincide por sin?nimos y equivalentes', () {
    final result = matcher.match(
      recipes: [
        _recipe(id: 'pollo-r', keys: ['pollo', 'cebolla']),
      ],
      availableKeys: {'chicken', 'onion'},
    );
    expect(result.first.matchScore, 1.0);
    expect(result.first.missing, isEmpty);
  });

  test('acepta ingredientes parciales y reporta faltantes', () {
    final result = matcher.match(
      recipes: [
        _recipe(id: 'parcial', keys: ['tomate', 'cebolla', 'ajo', 'aceite']),
      ],
      availableKeys: {'tomate', 'onion'},
    );
    expect(result.first.matchedCount, 2);
    expect(result.first.missing.length, 2);
    expect(result.first.matchScore, closeTo(0.5, 0.001));
  });

  test('ordena por porcentaje de coincidencia descendente', () {
    final result = matcher.match(
      recipes: [
        _recipe(id: 'baja', keys: ['tomate', 'cebolla', 'ajo', 'sal']),
        _recipe(id: 'alta', keys: ['tomate', 'cebolla']),
        _recipe(id: 'media', keys: ['tomate', 'cebolla', 'ajo']),
      ],
      availableKeys: {'tomate', 'cebolla'},
    );
    expect(result.map((m) => m.recipe.id).toList(), ['alta', 'media', 'baja']);
  });

  test('sin coincidencias por filtros devuelve vac?o pero cat?logo existe', () {
    final result = matcher.match(
      recipes: [
        _recipe(id: 'solo-comida', keys: ['tomate'], tags: const ['comida']),
      ],
      availableKeys: {'tomate'},
      filters: const [RecipeFilter.desayuno],
    );
    expect(result, isEmpty);
  });
}
