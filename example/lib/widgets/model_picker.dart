import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';

import '../model_catalog.dart';
import '../theme.dart';
import '../vani_controller.dart';
import 'common.dart';

/// Model switcher: pick/download one of the curated whisper models, delete a
/// downloaded one, or load a custom model file. Usable inline or in a sheet.
class ModelPicker extends StatelessWidget {
  const ModelPicker({super.key, required this.ctrl});

  final VaniController ctrl;

  Future<void> _pickCustom(BuildContext context) async {
    const group = XTypeGroup(
      label: 'Speech model',
      extensions: ['bin', 'gguf', 'tflite', 'lite', 'model'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file != null) await ctrl.loadCustomModel(file.path);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SectionHeader(
          icon: Icons.model_training,
          title: 'Transcription model',
        ),
        const SizedBox(height: 4),
        Watch((context) {
          final loaded = ctrl.modelLoaded.value;
          final engine = ctrl.activeEngine.value;
          return Text(
            loaded
                ? 'Active: ${ctrl.modelKind.value}'
                      '${engine.isEmpty ? '' : ' (engine: $engine)'}'
                : ctrl.modelKind.value,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          );
        }),
        Watch((context) {
          final engines = ctrl.availableEngines.value;
          if (engines.isEmpty) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'Engines: ${engines.join(', ')}',
              style: TextStyle(
                fontSize: 11,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          );
        }),
        const SizedBox(height: 10),
        Watch((context) {
          final engines = ctrl.availableEngines.value;
          final models = kSpeechModels
              .where((m) => engines.contains(m.engine))
              .toList();
          if (models.isEmpty) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'No speech engine is available in this build — load a custom '
                'model file below.',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            );
          }
          final installed = ctrl.installedModelIds.value;
          final active = ctrl.activeModelId.value;
          final downloadingId = ctrl.downloadingModelId.value;
          final progress = ctrl.modelDownloadProgress.value;
          final busy = ctrl.isCapturing.value;
          return Column(
            children: [
              for (final m in models)
                _ModelRow(
                  model: m,
                  isActive: active == m.id,
                  isInstalled: installed.contains(m.id),
                  isDownloading: downloadingId == m.id,
                  progress: downloadingId == m.id ? progress : null,
                  disabled: busy || (downloadingId != null),
                  onUse: () => ctrl.useModel(m),
                  onDelete: installed.contains(m.id)
                      ? () => ctrl.deleteModel(m)
                      : null,
                ),
            ],
          );
        }),
        const SizedBox(height: 6),
        Watch((context) {
          final busy = ctrl.isCapturing.value;
          final isCustom = ctrl.activeModelId.value == 'custom';
          return Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : () => _pickCustom(context),
              icon: const Icon(Icons.folder_open, size: 16),
              label: Text(
                isCustom
                    ? 'Custom model loaded — pick another'
                    : 'Load custom model file…',
              ),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
              ),
            ),
          );
        }),
      ],
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({
    required this.model,
    required this.isActive,
    required this.isInstalled,
    required this.isDownloading,
    required this.progress,
    required this.disabled,
    required this.onUse,
    required this.onDelete,
  });

  final SpeechModel model;
  final bool isActive;
  final bool isInstalled;
  final bool isDownloading;
  final double? progress;
  final bool disabled;
  final VoidCallback onUse;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    final statusColor = isActive ? tokens.statusGood : scheme.onSurfaceVariant;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: isActive
            ? tokens.statusGood.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isActive
              ? tokens.statusGood.withValues(alpha: 0.4)
              : scheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: disabled || isActive ? null : onUse,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
            child: Row(
              children: [
                Icon(
                  isActive
                      ? Icons.check_circle
                      : isInstalled
                      ? Icons.download_done
                      : Icons.cloud_download_outlined,
                  size: 16,
                  color: statusColor,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${model.label} · ${model.detail}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 1),
                      if (isDownloading)
                        Padding(
                          padding: const EdgeInsets.only(top: 3, right: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(3),
                                  child: LinearProgressIndicator(
                                    value: progress,
                                    minHeight: 4,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                progress == null
                                    ? '…'
                                    : '${(progress! * 100).round()}%',
                                style: const TextStyle(fontSize: 10),
                              ),
                            ],
                          ),
                        )
                      else
                        Text(
                          '${model.approxMb} MB · '
                          '${isActive
                              ? 'active'
                              : isInstalled
                              ? 'downloaded'
                              : 'tap to download'}',
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (onDelete != null && !isDownloading)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Delete download',
                    onPressed: disabled ? null : onDelete,
                    icon: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: tokens.statusCritical,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the [ModelPicker] as a modal bottom sheet.
Future<void> showModelPicker(BuildContext context, VaniController ctrl) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: SingleChildScrollView(child: ModelPicker(ctrl: ctrl)),
      ),
    ),
  );
}
