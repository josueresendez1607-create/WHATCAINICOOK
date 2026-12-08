import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:whatcanicook/core/theme.dart';
import 'package:whatcanicook/models/cooking_session.dart';
import 'package:whatcanicook/models/recipe.dart';
import 'package:whatcanicook/providers/app_providers.dart';
import 'package:whatcanicook/utils/feedback.dart';
import 'package:whatcanicook/utils/wakelock.dart';
import 'package:whatcanicook/widgets/food_image.dart';

class CookingModeScreen extends ConsumerStatefulWidget {
  const CookingModeScreen({
    super.key,
    required this.recipeId,
    this.initialRecipe,
  });

  final String recipeId;
  final Recipe? initialRecipe;

  @override
  ConsumerState<CookingModeScreen> createState() => _CookingModeScreenState();
}

class _CookingModeScreenState extends ConsumerState<CookingModeScreen>
    with WidgetsBindingObserver {
  CookingSession? _session;
  bool _loadingSession = true;
  bool _keepAwake = false;
  bool _completionRecorded = false;
  Timer? _timer;
  int? _timerPausedAtMs;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadSession();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    if (_keepAwake) AppWakelock.disable();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final session = _session;
    if (session == null) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _timerPausedAtMs = DateTime.now().millisecondsSinceEpoch;
      _persistSession(session.copyWith(updatedAt: _timerPausedAtMs!));
    } else if (state == AppLifecycleState.resumed) {
      final pausedAt = _timerPausedAtMs;
      _timerPausedAtMs = null;
      if (session.timerRunning &&
          session.timerSecondsLeft != null &&
          pausedAt != null) {
        final elapsed =
            ((DateTime.now().millisecondsSinceEpoch - pausedAt) / 1000).floor();
        final left = (session.timerSecondsLeft! - elapsed).clamp(
          0,
          24 * 60 * 60,
        );
        _setSession(
          session.copyWith(
            timerSecondsLeft: left,
            timerRunning: left > 0,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
          save: true,
        );
        if (left == 0) {
          _timer?.cancel();
          _onTimerFinished();
        }
      }
    }
  }

  Future<void> _loadSession() async {
    final repo = ref.read(cookingSessionRepositoryProvider);
    final existing = await repo.get(widget.recipeId);
    if (!mounted) return;
    var session = existing ?? CookingSession.fresh(widget.recipeId);
    if (existing != null && !existing.completed) {
      final hasProgress =
          existing.currentStep > 0 ||
          existing.completedSteps.isNotEmpty ||
          existing.preparedIngredients.isNotEmpty ||
          existing.timerSecondsLeft != null;
      if (hasProgress) {
        final resume = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Continuar sesión'),
            content: const Text(
              'Encontramos una sesión de cocina en progreso para esta receta. ¿Quieres continuar donde la dejaste?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Empezar de nuevo'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Continuar'),
              ),
            ],
          ),
        );
        if (resume == false) {
          session = CookingSession.fresh(widget.recipeId);
          await repo.save(session);
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _session = session;
      _loadingSession = false;
    });
    final s = _session!;
    if (s.timerRunning && (s.timerSecondsLeft ?? 0) > 0) {
      _startTimerTicker();
    } else if (s.timerRunning && (s.timerSecondsLeft ?? 0) <= 0) {
      _setSession(
        s.copyWith(timerRunning: false, timerSecondsLeft: 0),
        save: true,
      );
    }
  }

  Future<void> _persistSession(CookingSession session) async {
    await ref.read(cookingSessionRepositoryProvider).save(session);
  }

  void _setSession(CookingSession session, {bool save = true}) {
    setState(() => _session = session);
    if (save) _persistSession(session);
  }

  void _startTimerTicker() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final s = _session;
      if (!mounted || s == null) return;
      if (!s.timerRunning) return;
      final left = (s.timerSecondsLeft ?? 0) - 1;
      if (left <= 0) {
        _timer?.cancel();
        _setSession(
          s.copyWith(
            timerSecondsLeft: 0,
            timerRunning: false,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        _onTimerFinished();
      } else {
        _setSession(
          s.copyWith(
            timerSecondsLeft: left,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
    });
  }

  void _onTimerFinished() {
    if (!mounted) return;
    SystemSound.play(SystemSoundType.alert);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Temporizador finalizado'),
        content: const Text('El tiempo del paso ha terminado.'),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Aceptar'),
          ),
        ],
      ),
    );
  }

  void _toggleKeepAwake() async {
    final next = !_keepAwake;
    setState(() => _keepAwake = next);
    if (next) {
      await AppWakelock.enable();
      if (mounted) {
        showAppSnackBar(context, 'Pantalla activa durante la cocción.');
      }
    } else {
      await AppWakelock.disable();
      if (mounted) {
        showAppSnackBar(context, 'Se restauró el bloqueo normal de pantalla.');
      }
    }
  }

  void _showHandsFreeInfo() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Modo manos libres'),
        content: const Text(
          'La arquitectura está preparada para comandos de voz (siguiente paso, anterior, repetir, tiempo restante). '
          'En esta versión, el reconocimiento de voz puede requerir permisos/servicios adicionales; usa los controles táctiles, que siguen totalmente disponibles.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Entendido'),
          ),
        ],
      ),
    );
  }

  int? _detectMinutes(String step) {
    final m = RegExp(
      r'(\d{1,3})\s*(?:minutos|minuto|min)\b',
      caseSensitive: false,
    ).firstMatch(step);
    if (m == null) return null;
    final v = int.tryParse(m.group(1)!);
    if (v == null || v <= 0 || v > 240) return null;
    return v;
  }

  void _startOrConfigureTimer(int stepIndex, String stepText) {
    final detected = _detectMinutes(stepText);
    int minutes = detected ?? 5;
    int seconds = 0;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          String fmt() =>
              '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
          return Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              16,
              20,
              24 + MediaQuery.of(context).viewInsets.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Temporizador - Paso ${stepIndex + 1}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                ),
                if (detected != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Tiempo detectado en el paso: $detected min',
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Text(
                  fmt(),
                  style: const TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w900,
                    color: AppColors.gold,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      onPressed: minutes > 0
                          ? () => setModalState(() => minutes--)
                          : null,
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    const Text(
                      'min',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                    IconButton(
                      onPressed: minutes < 240
                          ? () => setModalState(() => minutes++)
                          : null,
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      onPressed: seconds >= 15
                          ? () => setModalState(() => seconds -= 15)
                          : (seconds > 0
                                ? () => setModalState(() => seconds = 0)
                                : null),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    const Text(
                      'seg',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                    IconButton(
                      onPressed: seconds <= 45
                          ? () => setModalState(() => seconds += 15)
                          : null,
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final m in [1, 3, 5, 10, 15, 20])
                      ChoiceChip(
                        label: Text('$m min'),
                        selected: minutes == m && seconds == 0,
                        onSelected: (_) => setModalState(() {
                          minutes = m;
                          seconds = 0;
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      final total = minutes * 60 + seconds;
                      if (total <= 0) return;
                      Navigator.pop(context);
                      final s = _session!;
                      _setSession(
                        s.copyWith(
                          timerSecondsLeft: total,
                          timerRunning: true,
                          timerStepIndex: stepIndex,
                          updatedAt: DateTime.now().millisecondsSinceEpoch,
                        ),
                      );
                      _startTimerTicker();
                    },
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: const Text('Iniciar temporizador'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _pauseOrResumeTimer() {
    final s = _session;
    if (s == null || s.timerSecondsLeft == null) return;
    if (s.timerRunning) {
      _timer?.cancel();
      _setSession(
        s.copyWith(
          timerRunning: false,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    } else if ((s.timerSecondsLeft ?? 0) > 0) {
      _setSession(
        s.copyWith(
          timerRunning: true,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      _startTimerTicker();
    }
  }

  void _resetTimer() {
    _timer?.cancel();
    final s = _session;
    if (s == null) return;
    _setSession(
      s.copyWith(
        clearTimerSecondsLeft: true,
        timerRunning: false,
        clearTimerStepIndex: true,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  String _fmtTimer(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  void _goToStep(int step, int total) {
    final s = _session;
    if (s == null) return;
    final next = step.clamp(0, total - 1);
    _setSession(
      s.copyWith(
        currentStep: next,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  void _toggleStepCompleted(int step) {
    final s = _session;
    if (s == null) return;
    final Set<int> set = <int>{...s.completedSteps};
    if (set.contains(step)) {
      set.remove(step);
    } else {
      set.add(step);
    }
    _setSession(
      s.copyWith(
        completedSteps: set,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  void _toggleIngredient(int index) {
    final s = _session;
    if (s == null) return;
    final Set<int> set = <int>{...s.preparedIngredients};
    if (set.contains(index)) {
      set.remove(index);
    } else {
      set.add(index);
    }
    _setSession(
      s.copyWith(
        preparedIngredients: set,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _finishRecipe(Recipe recipe) async {
    final s = _session;
    if (s == null) return;
    final completed = s.copyWith(
      completed: true,
      currentStep: recipe.steps.isEmpty ? 0 : recipe.steps.length - 1,
      completedSteps: {for (var i = 0; i < recipe.steps.length; i++) i},
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _setSession(completed);
    if (!_completionRecorded) {
      _completionRecorded = true;
      await ref
          .read(historyProvider.notifier)
          .add('cooked', 'Preparaste: ${recipe.title}', recipeId: recipe.id);
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) =>
          _CompletionDialog(recipe: recipe, startedAt: s.startedAt),
    );
  }

  Future<void> _exit() async {
    final s = _session;
    if (s == null) {
      if (mounted) Navigator.pop(context);
      return;
    }
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Salir del Modo Cocina',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Tu progreso se guardará para que puedas continuar después.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, 'continue_later'),
                  child: const Text('Guardar y continuar después'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, 'finish'),
                  child: const Text('Finalizar sesión'),
                ),
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => Navigator.pop(context, 'cancel'),
                child: const Text('Cancelar'),
              ),
            ],
          ),
        ),
      ),
    );
    if (action == 'cancel' || action == null || !mounted) return;
    await _persistSession(
      s.copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch),
    );
    if (action == 'finish') {
      await ref.read(cookingSessionRepositoryProvider).delete(widget.recipeId);
    }
    if (_keepAwake) await AppWakelock.disable();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _showIngredientsSheet(Recipe recipe) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        builder: (context, controller) => StatefulBuilder(
          builder: (context, setModalState) {
            final prepared = _session?.preparedIngredients ?? <int>{};
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: Column(
                children: [
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Ingredientes (${prepared.length}/${recipe.ingredients.length})',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      controller: controller,
                      itemCount: recipe.ingredients.length,
                      itemBuilder: (context, i) {
                        final ing = recipe.ingredients[i];
                        final done = prepared.contains(i);
                        return CheckboxListTile(
                          value: done,
                          onChanged: (_) {
                            _toggleIngredient(i);
                            setModalState(() {});
                          },
                          activeColor: AppColors.gold,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            ing.key,
                            style: TextStyle(
                              color: done
                                  ? AppColors.textSecondary
                                  : AppColors.textPrimary,
                              decoration: done
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                          subtitle: ing.quantityText.isEmpty
                              ? null
                              : Text(
                                  ing.quantityText,
                                  style: const TextStyle(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                          controlAffinity: ListTileControlAffinity.leading,
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  void _repeatInstruction(String text) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Instrucción actual'),
        content: Text(text, style: const TextStyle(fontSize: 16, height: 1.5)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final initial = widget.initialRecipe;
    if (initial != null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: _buildCookingContent(initial),
      );
    }

    final recipesAsync = ref.watch(recipesProvider);
    return Scaffold(
      backgroundColor: AppColors.background,
      body: recipesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Text(
            'Error: $e',
            style: const TextStyle(color: AppColors.danger),
          ),
        ),
        data: (recipes) {
          final recipe = recipes
              .where((r) => r.id == widget.recipeId)
              .firstOrNull;
          if (recipe == null) {
            return Center(
              child: Text(
                'Receta no encontrada',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            );
          }
          return _buildCookingContent(recipe);
        },
      ),
    );
  }

  Widget _buildCookingContent(Recipe recipe) {
          if (_loadingSession || _session == null) {
            return const Center(child: CircularProgressIndicator());
          }
          final session = _session!;
          final totalSteps = recipe.steps.isEmpty ? 1 : recipe.steps.length;
          final step = session.currentStep.clamp(0, totalSteps - 1);
          final stepText = recipe.steps.isEmpty
              ? 'Esta receta no tiene pasos detallados.'
              : recipe.steps[step];
          final progress = totalSteps == 0
              ? 0.0
              : (session.completedSteps.length / totalSteps).clamp(0.0, 1.0);
          final detectedMinutes = _detectMinutes(stepText);

          return SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: _exit,
                        tooltip: 'Salir',
                      ),
                      Expanded(
                        child: Text(
                          recipe.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: Icon(
                          _keepAwake
                              ? Icons.lightbulb
                              : Icons.lightbulb_outline,
                          color: _keepAwake
                              ? AppColors.gold
                              : AppColors.textSecondary,
                        ),
                        onPressed: _toggleKeepAwake,
                        tooltip: 'Mantener pantalla encendida',
                      ),
                      IconButton(
                        icon: const Icon(Icons.mic_none_rounded),
                        onPressed: _showHandsFreeInfo,
                        tooltip: 'Modo manos libres',
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: SizedBox(
                          height: 180,
                          child: FoodImage(
                            imagePath: recipe.imageUrl,
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          _Meta(
                            icon: Icons.timer_outlined,
                            label: recipe.totalMinutes == null
                                ? 'Tiempo N/D'
                                : '${recipe.totalMinutes} min',
                          ),
                          const SizedBox(width: 12),
                          _Meta(
                            icon: Icons.people_outline,
                            label: '${recipe.servings} porciones',
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () => _showIngredientsSheet(recipe),
                            icon: const Icon(Icons.checklist_rounded, size: 18),
                            label: Text(
                              '${session.preparedIngredients.length}/${recipe.ingredients.length}',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: progress,
                        minHeight: 8,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Progreso: ${(progress * 100).round()}% · PASO ${step + 1} DE $totalSteps',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.gold.withValues(
                                        alpha: 0.14,
                                      ),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      'PASO ${step + 1}',
                                      style: const TextStyle(
                                        color: AppColors.gold,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  const Spacer(),
                                  if (detectedMinutes != null)
                                    Text(
                                      '~$detectedMinutes min',
                                      style: const TextStyle(
                                        color: AppColors.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              Text(
                                stepText,
                                style: const TextStyle(
                                  fontSize: 24,
                                  height: 1.4,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  OutlinedButton.icon(
                                    onPressed: () =>
                                        _repeatInstruction(stepText),
                                    icon: const Icon(
                                      Icons.replay_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Repetir'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: () =>
                                        _startOrConfigureTimer(step, stepText),
                                    icon: const Icon(
                                      Icons.timer_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Temporizador'),
                                  ),
                                  FilterChip(
                                    label: const Text('Paso completado'),
                                    selected: session.completedSteps.contains(
                                      step,
                                    ),
                                    onSelected: (_) =>
                                        _toggleStepCompleted(step),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (session.timerSecondsLeft != null) ...[
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              children: [
                                Icon(
                                  session.timerRunning
                                      ? Icons.timer
                                      : Icons.pause_circle_outline,
                                  color: AppColors.gold,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Temporizador ${session.timerStepIndex != null ? "· Paso ${session.timerStepIndex! + 1}" : ""}',
                                        style: const TextStyle(
                                          color: AppColors.textSecondary,
                                          fontSize: 12,
                                        ),
                                      ),
                                      Text(
                                        _fmtTimer(session.timerSecondsLeft!),
                                        style: const TextStyle(
                                          fontSize: 22,
                                          fontWeight: FontWeight.w800,
                                          color: AppColors.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  onPressed: _pauseOrResumeTimer,
                                  icon: Icon(
                                    session.timerRunning
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                                ),
                                IconButton(
                                  onPressed: _resetTimer,
                                  icon: const Icon(Icons.restart_alt_rounded),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      const Text(
                        'Ir a un paso',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 40,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: totalSteps,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, i) {
                            final selected = i == step;
                            final done = session.completedSteps.contains(i);
                            return ChoiceChip(
                              label: Text('${i + 1}'),
                              selected: selected,
                              avatar: done
                                  ? const Icon(
                                      Icons.check,
                                      size: 14,
                                      color: AppColors.success,
                                    )
                                  : null,
                              onSelected: (_) => _goToStep(i, totalSteps),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: step > 0
                              ? () => _goToStep(step - 1, totalSteps)
                              : null,
                          child: const Text('ANTERIOR'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            final s = _session!;
                            final completed = {...s.completedSteps, step};
                            _setSession(
                              s.copyWith(
                                completedSteps: completed,
                                updatedAt:
                                    DateTime.now().millisecondsSinceEpoch,
                              ),
                            );
                            if (step < totalSteps - 1) {
                              _goToStep(step + 1, totalSteps);
                            } else {
                              _finishRecipe(recipe);
                            }
                          },
                          child: Text(
                            step < totalSteps - 1 ? 'SIGUIENTE' : 'FINALIZAR',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({required this.icon, required this.label});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 16, color: AppColors.gold),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
      ],
    );
  }
}

class _CompletionDialog extends StatelessWidget {
  const _CompletionDialog({required this.recipe, required this.startedAt});
  final Recipe recipe;
  final int startedAt;

  @override
  Widget build(BuildContext context) {
    final elapsedMin =
        ((DateTime.now().millisecondsSinceEpoch - startedAt) / 60000).round();
    return Dialog(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.celebration_rounded,
              color: AppColors.gold,
              size: 52,
            ),
            const SizedBox(height: 12),
            const Text(
              '¡Receta completada!',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              recipe.title,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                height: 140,
                width: double.infinity,
                child: FoodImage(
                  imagePath: recipe.imageUrl,
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Tiempo total: $elapsedMin min aprox.',
              style: const TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () {
                  Navigator.pop(context);
                  Navigator.of(context).popUntil((r) => r.isFirst);
                },
                child: const Text('Volver al inicio'),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () {
                  Navigator.pop(context);
                  Navigator.of(context).pop();
                },
                child: const Text('Finalizar'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
