import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:whatcanicook/core/async_value_ext.dart';
import 'package:whatcanicook/core/config.dart';
import 'package:whatcanicook/core/theme.dart';
import 'package:whatcanicook/providers/app_providers.dart';
import 'package:whatcanicook/services/ai_connection_service.dart';
import 'package:whatcanicook/widgets/section_header.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hiddenCount =
        ref.watch(hiddenRecipesProvider).valueOrNull?.length ?? 0;
    final favoritesCount =
        ref.watch(favoritesProvider).valueOrNull?.length ?? 0;

    return Scaffold(
      appBar: AppBar(title: const Text('Configuración')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 36),
          children: [
            const SectionHeader(
              title: 'Servicio de IA',
              subtitle: 'La conexión se gestiona automáticamente. La clave de IA se queda solo en el servidor.',
            ),
            const SizedBox(height: 12),
            const _AiServiceCard(),
            const SizedBox(height: 24),

            const SectionHeader(
              title: 'Datos locales',
              subtitle: 'Todo se guarda ?nicamente en este dispositivo.',
            ),
            const SizedBox(height: 12),
            Card(
              child: Column(
                children: [
                  _SettingsTile(
                    icon: Icons.cleaning_services_outlined,
                    title: 'Vaciar lista de ingredientes',
                    subtitle: 'Elimina todos los ingredientes guardados.',
                    onTap: () async {
                      final confirmed = await _confirm(
                        context,
                        '¿Vaciar ingredientes?',
                        'Se eliminarán todos los ingredientes de tu lista.',
                      );
                      if (confirmed != true) return;
                      await ref.read(ingredientsProvider.notifier).clear();
                    },
                  ),
                  const Divider(height: 1),
                  _SettingsTile(
                    icon: Icons.favorite_border_rounded,
                    title: 'Borrar favoritos',
                    subtitle: favoritesCount == 0
                        ? 'Aún no tienes platillos guardados.'
                        : 'Elimina $favoritesCount platillos guardados.',
                    onTap: favoritesCount == 0
                        ? null
                        : () async {
                            final confirmed = await _confirm(
                              context,
                              '¿Borrar favoritos?',
                              'Se eliminarán todos los platillos guardados.',
                            );
                            if (confirmed != true) return;
                            final items =
                                ref.read(favoritesProvider).valueOrNull ??
                                const [];
                            for (final item in items) {
                              await ref
                                  .read(favoritesProvider.notifier)
                                  .remove(item.recipeId);
                            }
                          },
                  ),
                  const Divider(height: 1),
                  _SettingsTile(
                    icon: Icons.visibility_off_outlined,
                    title: 'Platillos ocultos',
                    subtitle: hiddenCount == 0
                        ? 'No has ocultado ningún platillo.'
                        : 'Tienes $hiddenCount platillo(s) oculto(s).',
                    trailing: hiddenCount == 0
                        ? null
                        : _CountBadge(count: hiddenCount),
                    onTap: () => _showHiddenDialog(context, ref),
                  ),
                  const Divider(height: 1),
                  _SettingsTile(
                    icon: Icons.history_toggle_off,
                    title: 'Borrar historial',
                    subtitle: 'Elimina búsquedas, escaneos y recetas vistas.',
                    onTap: () async {
                      final confirmed = await _confirm(
                        context,
                        '¿Borrar historial?',
                        'Se eliminarán todos los eventos guardados.',
                      );
                      if (confirmed != true) return;
                      await ref.read(historyProvider.notifier).clear();
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            const SectionHeader(
              title: 'Información',
              subtitle: 'Sobre WHATCANICOOK y sus fuentes.',
            ),
            const SizedBox(height: 12),
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recetas verificadas',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'Nuestras recetas vienen de MyPlate, el sitio oficial '
                      'del USDA. Cada detalle muestra la fuente original.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    SizedBox(height: 12),
                    Text(
                      'Cómo funciona',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'La inteligencia artificial puede reconocer ingredientes '
                      'en tus fotos y elegir entre recetas ya verificadas. '
                      'Siempre puedes revisar, corregir y decidir qué cocinar.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    SizedBox(height: 14),
                    Text(
                      'WHATCANICOOK · versión ${AppConfig.appVersion}',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.goldBright,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showHiddenDialog(BuildContext context, WidgetRef ref) async {
    final items = ref.read(hiddenRecipesProvider).valueOrNull ?? const [];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Platillos ocultos'),
        content: items.isEmpty
            ? const Text(
                'No has ocultado ningún platillo. Puedes hacerlo '
                'desde cualquier tarjeta o detalle de receta.',
              )
            : SizedBox(
                width: double.maxFinite,
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final item = items[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          await ref
                              .read(hiddenRecipesProvider.notifier)
                              .unhide(item.recipeId);
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext);
                          }
                        },
                        child: const Text('Restaurar'),
                      ),
                    );
                  },
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cerrar'),
          ),
          if (items.isNotEmpty)
            FilledButton(
              onPressed: () async {
                final confirmed = await _confirm(
                  dialogContext,
                  '¿Restaurar todos?',
                  'Todos los platillos ocultos volverán a aparecer.',
                );
                if (confirmed != true) return;
                await ref.read(hiddenRecipesProvider.notifier).clear();
                if (dialogContext.mounted) Navigator.pop(dialogContext);
              },
              child: const Text('Restaurar todos'),
            ),
        ],
      ),
    );
  }

  Future<bool?> _confirm(BuildContext context, String title, String message) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirmar'),
          ),
        ],
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.35)),
      ),
      child: Text(
        '$count',
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: AppColors.goldBright,
        ),
      ),
    );
  }
}

class _SettingsTile extends StatelessWidget {
  const _SettingsTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, color: AppColors.gold),
      title: Text(
        title,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
      ),
      trailing:
          trailing ??
          const Icon(
            Icons.chevron_right_rounded,
            color: AppColors.textSecondary,
          ),
      onTap: onTap,
    );
  }
}

class _AiServiceCard extends ConsumerStatefulWidget {
  const _AiServiceCard();

  @override
  ConsumerState<_AiServiceCard> createState() => _AiServiceCardState();
}

class _AiServiceCardState extends ConsumerState<_AiServiceCard> {
  final _manualController = TextEditingController();
  bool _testingManual = false;
  String? _advancedStatus;

  @override
  void dispose() {
    _manualController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = ref.watch(aiConnectionSnapshotProvider);
    final (icon, color, label, detail) = switch (snapshot.status) {
      AiConnectionStatus.connected => (
        Icons.check_circle_rounded,
        AppColors.success,
        'Servidor conectado',
        snapshot.aiConfigured
            ? 'El análisis de fotos con IA está disponible automáticamente.'
            : 'El servidor está conectado, pero el análisis de fotos no está disponible en este momento.',
      ),
      AiConnectionStatus.searching => (
        Icons.sync_rounded,
        AppColors.gold,
        'Buscando servidor',
        snapshot.message,
      ),
      AiConnectionStatus.reconnecting => (
        Icons.sync_rounded,
        AppColors.gold,
        'Reconectando',
        snapshot.message,
      ),
      AiConnectionStatus.notFound => (
        Icons.cloud_off_rounded,
        AppColors.textSecondary,
        'Servidor no encontrado',
        snapshot.message,
      ),
      AiConnectionStatus.backendError => (
        Icons.error_outline_rounded,
        AppColors.danger,
        'Servidor no disponible',
        snapshot.message,
      ),
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: color,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () =>
                      ref.read(aiConnectionServiceProvider).refresh(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Actualizar'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              detail,
              style: const TextStyle(
                fontSize: 12,
                height: 1.35,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            Theme(
              data: Theme.of(context)
                  .copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: const Text(
                  'Diagnóstico avanzado (opcional)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textSecondary,
                  ),
                ),
                subtitle: const Text(
                  'No es necesario para usar la app.',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
                children: [
                  const SizedBox(height: 8),
                  _diagRow('Estado', label),
                  _diagRow(
                    'Análisis de fotos',
                    snapshot.aiConfigured ? 'Disponible' : 'No disponible',
                  ),
                  _diagRow(
                    'Última comprobación',
                    snapshot.lastCheckedAt == null
                        ? 'Aún no'
                        : _fmtTime(snapshot.lastCheckedAt!),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Conexión manual solo para diagnóstico. Normalmente no debes usarla.',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _manualController,
                    decoration: const InputDecoration(
                      labelText: 'Dirección del servicio (avanzado)',
                      hintText: 'http://servidor-local:5000',
                    ),
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: _testingManual ? null : _testManual,
                    child: _testingManual
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Probar y usar esta dirección'),
                  ),
                  if (_advancedStatus != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _advancedStatus!,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _diagRow(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(
              k,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              v,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _fmtTime(DateTime dt) {
    final local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  Future<void> _testManual() async {
    final url = _manualController.text.trim();
    if (url.isEmpty) return;
    setState(() {
      _testingManual = true;
      _advancedStatus = null;
    });
    try {
      await ref.read(backendBaseUrlProvider.notifier).set(url);
      await ref.read(aiConnectionServiceProvider).refresh();
      if (!mounted) return;
      final snap = ref.read(aiConnectionSnapshotProvider);
      setState(() {
        _advancedStatus = snap.status == AiConnectionStatus.connected
            ? 'Conexión establecida correctamente.'
            : 'No se pudo conectar con esa dirección.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _advancedStatus = 'No se pudo probar la conexión.';
      });
    } finally {
      if (mounted) {
        setState(() {
          _testingManual = false;
        });
      }
    }
  }
}
