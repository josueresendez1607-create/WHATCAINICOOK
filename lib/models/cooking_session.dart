import 'dart:convert';

class CookingSession {
  const CookingSession({
    required this.recipeId,
    required this.currentStep,
    required this.completedSteps,
    required this.preparedIngredients,
    required this.timerSecondsLeft,
    required this.timerRunning,
    required this.timerStepIndex,
    required this.startedAt,
    required this.updatedAt,
    required this.completed,
  });

  final String recipeId;
  final int currentStep;
  final Set<int> completedSteps;
  final Set<int> preparedIngredients;
  final int? timerSecondsLeft;
  final bool timerRunning;
  final int? timerStepIndex;
  final int startedAt;
  final int updatedAt;
  final bool completed;

  factory CookingSession.fresh(String recipeId) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return CookingSession(
      recipeId: recipeId,
      currentStep: 0,
      completedSteps: const <int>{},
      preparedIngredients: const <int>{},
      timerSecondsLeft: null,
      timerRunning: false,
      timerStepIndex: null,
      startedAt: now,
      updatedAt: now,
      completed: false,
    );
  }

  factory CookingSession.fromMap(Map<String, Object?> map) {
    Set<int> parseIntSet(Object? value) {
      if (value is String && value.isNotEmpty) {
        try {
          final decoded = jsonDecode(value);
          if (decoded is List) {
            return decoded
                .whereType<num>()
                .map((e) => e.toInt())
                .where((e) => e >= 0)
                .toSet();
          }
        } catch (_) {}
      }
      return const <int>{};
    }

    int asInt(Object? value, {int fallback = 0}) {
      if (value is int) return value;
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '') ?? fallback;
    }

    final startedAt = asInt(map['started_at'], fallback: DateTime.now().millisecondsSinceEpoch);
    final updatedAt = asInt(map['updated_at'], fallback: startedAt);
    final timerSecondsLeftRaw = map['timer_seconds_left'];
    final timerStepRaw = map['timer_step_index'];

    return CookingSession(
      recipeId: (map['recipe_id'] ?? '').toString(),
      currentStep: asInt(map['current_step']),
      completedSteps: parseIntSet(map['completed_steps']),
      preparedIngredients: parseIntSet(map['prepared_ingredients']),
      timerSecondsLeft: timerSecondsLeftRaw == null ? null : asInt(timerSecondsLeftRaw),
      timerRunning: asInt(map['timer_running']) == 1,
      timerStepIndex: timerStepRaw == null ? null : asInt(timerStepRaw),
      startedAt: startedAt,
      updatedAt: updatedAt,
      completed: asInt(map['completed']) == 1,
    );
  }

  Map<String, Object?> toMap() {
    final completedList = completedSteps.toList()..sort();
    final preparedList = preparedIngredients.toList()..sort();
    return {
      'recipe_id': recipeId,
      'current_step': currentStep,
      'completed_steps': jsonEncode(completedList),
      'prepared_ingredients': jsonEncode(preparedList),
      'timer_seconds_left': timerSecondsLeft,
      'timer_running': timerRunning ? 1 : 0,
      'timer_step_index': timerStepIndex,
      'started_at': startedAt,
      'updated_at': updatedAt,
      'completed': completed ? 1 : 0,
    };
  }

  CookingSession copyWith({
    String? recipeId,
    int? currentStep,
    Set<int>? completedSteps,
    Set<int>? preparedIngredients,
    int? timerSecondsLeft,
    bool clearTimerSecondsLeft = false,
    bool? timerRunning,
    int? timerStepIndex,
    bool clearTimerStepIndex = false,
    int? startedAt,
    int? updatedAt,
    bool? completed,
  }) {
    return CookingSession(
      recipeId: recipeId ?? this.recipeId,
      currentStep: currentStep ?? this.currentStep,
      completedSteps: completedSteps ?? this.completedSteps,
      preparedIngredients: preparedIngredients ?? this.preparedIngredients,
      timerSecondsLeft: clearTimerSecondsLeft ? null : (timerSecondsLeft ?? this.timerSecondsLeft),
      timerRunning: timerRunning ?? this.timerRunning,
      timerStepIndex: clearTimerStepIndex ? null : (timerStepIndex ?? this.timerStepIndex),
      startedAt: startedAt ?? this.startedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      completed: completed ?? this.completed,
    );
  }
}
