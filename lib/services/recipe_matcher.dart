import 'package:whatcanicook/models/recipe.dart';
import 'package:whatcanicook/models/recipe_match.dart';

/// Motor de coincidencias puro (sin E/S), por lo que es fácil de probar.
class RecipeMatcher {
  const RecipeMatcher();

  static const Map<String, Set<String>> _equivalents = {
    'tomate': {
      'tomate',
      'tomate_dados',
      'tomate_estofado',
      'tomato',
      'tomatoes',
    },
    'tomate_dados': {'tomate', 'tomate_dados', 'tomate_estofado'},
    'tomate_estofado': {'tomate', 'tomate_dados', 'tomate_estofado'},
    'frijol': {
      'frijol',
      'frijol_negro',
      'frijoles',
      'bean',
      'beans',
      'black_bean',
    },
    'frijol_negro': {'frijol', 'frijol_negro', 'black_bean', 'black_beans'},
    'limon': {'limon', 'limon_zumo', 'lemon', 'lime'},
    'limon_zumo': {'limon', 'limon_zumo', 'lemon_juice', 'lime_juice'},
    'aceite': {
      'aceite',
      'oil',
      'vegetable_oil',
      'olive_oil',
      'canola_oil',
      'cooking_oil',
    },
    'chile_polvo': {'chile_polvo', 'chili_powder'},
    'huevo': {'huevo', 'huevos', 'egg', 'eggs'},
    'pollo': {'pollo', 'chicken', 'chicken_breast', 'chicken_breasts'},
    'pavo': {'pavo', 'turkey'},
    'res': {'res', 'beef', 'ground_beef'},
    'cerdo': {'cerdo', 'pork'},
    'pescado': {'pescado', 'fish', 'salmon', 'tuna', 'tilapia'},
    'leche': {'leche', 'milk'},
    'queso': {'queso', 'cheese', 'cheddar', 'mozzarella', 'parmesan'},
    'yogur': {'yogur', 'yogurt'},
    'arroz': {'arroz', 'rice', 'brown_rice', 'white_rice'},
    'pasta': {'pasta', 'spaghetti', 'macaroni', 'noodles', 'noodle'},
    'pan': {'pan', 'bread'},
    'tortilla': {'tortilla', 'tortillas'},
    'avena': {'avena', 'oats', 'oatmeal'},
    'cebolla': {'cebolla', 'onion', 'onions'},
    'ajo': {'ajo', 'garlic'},
    'zanahoria': {'zanahoria', 'carrot', 'carrots'},
    'papa': {'papa', 'potato', 'potatoes'},
    'papa_dulce': {
      'papa_dulce',
      'batata',
      'camote',
      'sweet_potato',
      'sweet_potatoes',
    },
    'espinaca': {'espinaca', 'spinach'},
    'brocoli': {'brocoli', 'broccoli'},
    'lechuga': {'lechuga', 'lettuce'},
    'pimiento': {
      'pimiento',
      'pepper',
      'bell_pepper',
      'bell_peppers',
      'green_pepper',
    },
    'maiz': {'maiz', 'corn'},
    'aguacate': {'aguacate', 'avocado'},
    'manzana': {'manzana', 'apple', 'apples'},
    'platano': {'platano', 'banana', 'bananas'},
    'naranja': {'naranja', 'orange', 'oranges'},
    'fresa': {'fresa', 'strawberry', 'strawberries'},
    'sal': {'sal', 'salt'},
    'azucar': {'azucar', 'sugar', 'white_sugar', 'granulated_sugar', 'azucar_blanca'},
    'mantequilla': {'mantequilla', 'butter', 'manteca'},
    'agua': {'agua', 'water'},
    'harina': {'harina', 'flour', 'wheat_flour', 'all_purpose_flour'},
    'canela': {'canela', 'cinnamon', 'ground_cinnamon'},
    'pasas': {'pasas', 'pasa', 'raisins', 'raisin'},
    'pasa': {'pasas', 'pasa', 'raisins', 'raisin'},
    'bicarbonato': {'bicarbonato', 'baking_soda', 'sodium_bicarbonate'},
    'polvo_hornear': {'polvo_hornear', 'polvo_para_hornear', 'baking_powder'},
    'vainilla': {'vainilla', 'vanilla', 'vanilla_extract', 'extracto_de_vainilla'},
    'albahaca': {'albahaca', 'basil', 'fresh_basil', 'albahaca_fresca'},
    'calabaza': {'calabaza', 'pumpkin', 'squash', 'butternut_squash', 'winter_squash'},
    'miel': {'miel', 'honey'},
    'nuez': {'nuez', 'nueces', 'walnut', 'walnuts'},
    'pimenton': {'pimenton', 'paprika', 'pimenton_dulce', 'sweet_paprika'},
    'champinon': {'champinon', 'champinones', 'mushroom', 'mushrooms'},
    'pina': {'pina', 'pineapple'},
    'pepino': {'pepino', 'cucumber', 'cucumbers'},
    'pera': {'pera', 'peras', 'pear', 'pears'},
    'mayonesa': {'mayonesa', 'mayonnaise', 'mayo'},
    'jengibre': {'jengibre', 'ginger', 'ground_ginger', 'jengibre_fresco'},
    'salsa_soya': {'salsa_soya', 'salsa_de_soya', 'salsa_de_soja', 'soy_sauce', 'soya_sauce'},
    'queso_crema': {'queso_crema', 'cream_cheese'},
  };

  static String _norm(String value) {
    final lower = value.toLowerCase().trim();
    return lower
        .replaceAll(RegExp(r'[áàäâã]'), 'a')
        .replaceAll(RegExp(r'[éèëê]'), 'e')
        .replaceAll(RegExp(r'[íìïî]'), 'i')
        .replaceAll(RegExp(r'[óòöôõ]'), 'o')
        .replaceAll(RegExp(r'[úùüû]'), 'u')
        .replaceAll(RegExp(r'ñ'), 'n')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
  }

  List<RecipeMatch> match({
    required List<Recipe> recipes,
    required Set<String> availableKeys,
    List<RecipeFilter> filters = const [],
    RecipeSort sort = RecipeSort.match,
  }) {
    final wantedTags = filters.map((f) => f.tag).toSet();
    final normalizedAvailable = availableKeys
        .map(_norm)
        .where((k) => k.isNotEmpty)
        .toSet();

    final matches = recipes
        .where((recipe) {
          if (wantedTags.isEmpty) return true;
          return recipe.tags.any(wantedTags.contains) ||
              (wantedTags.contains('rapida') && recipe.isQuick);
        })
        .map((recipe) {
          final uniqueKeys = <String>{};
          for (final ingredient in recipe.ingredients) {
            if (ingredient.key.isNotEmpty) uniqueKeys.add(ingredient.key);
          }

          final matched = <String>{};
          final missing = <RecipeIngredient>[];
          for (final key in uniqueKeys) {
            if (_hasAvailable(key, normalizedAvailable)) {
              matched.add(key);
            } else {
              final first = recipe.ingredients.firstWhere(
                (item) => item.key == key,
                orElse: () => RecipeIngredient(key: key, quantityText: ''),
              );
              missing.add(first);
            }
          }

          final score = uniqueKeys.isEmpty
              ? 0.0
              : matched.length / uniqueKeys.length.toDouble();

          return RecipeMatch(
            recipe: recipe,
            matchedKeys: matched.toList(),
            missing: missing,
            matchScore: score,
          );
        })
        .toList();

    switch (sort) {
      case RecipeSort.match:
        matches.sort((a, b) {
          final byScore = b.matchScore.compareTo(a.matchScore);
          if (byScore != 0) return byScore;
          final byMatched = b.matchedCount.compareTo(a.matchedCount);
          if (byMatched != 0) return byMatched;
          return a.missingCount.compareTo(b.missingCount);
        });
        break;
      case RecipeSort.missing:
        matches.sort((a, b) {
          final byMissing = a.missingCount.compareTo(b.missingCount);
          if (byMissing != 0) return byMissing;
          return b.matchScore.compareTo(a.matchScore);
        });
        break;
      case RecipeSort.time:
        matches.sort(
          (a, b) => (a.recipe.totalMinutes ?? 100000).compareTo(
            b.recipe.totalMinutes ?? 100000,
          ),
        );
        break;
      case RecipeSort.difficulty:
        final order = {'Fácil': 0, 'Media': 1, 'Difícil': 2};
        matches.sort(
          (a, b) => (order[a.recipe.difficulty] ?? 0).compareTo(
            order[b.recipe.difficulty] ?? 0,
          ),
        );
        break;
    }

    return matches;
  }

  bool _hasAvailable(String needed, Set<String> normalizedAvailable) {
    final n = _norm(needed);
    if (n.isEmpty) return false;
    if (normalizedAvailable.contains(n)) return true;
    final group = _equivalents[n] ?? _equivalents[needed];
    if (group != null) {
      final normGroup = group.map(_norm).toSet();
      if (normalizedAvailable.any(normGroup.contains)) return true;
    }
    // Fallback: coincidencia por token significativo (ej. chicken_breast vs pollo/chicken)
    final neededTokens = n.split('_').where((t) => t.length > 2).toSet();
    if (neededTokens.isEmpty) return false;
    for (final avail in normalizedAvailable) {
      if (avail == n) return true;
      final availTokens = avail.split('_').where((t) => t.length > 2).toSet();
      if (availTokens.isEmpty) continue;
      final overlap = neededTokens.intersection(availTokens);
      if (overlap.isNotEmpty &&
          (neededTokens.length == 1 ||
              availTokens.length == 1 ||
              overlap.length >= 2)) {
        return true;
      }
      // simple singular/plural
      if (n == '${avail}s' ||
          avail == '${n}s' ||
          n == '${avail}es' ||
          avail == '${n}es') {
        return true;
      }
    }
    return false;
  }
}
