import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';

import '../model_catalog.dart';
import '../theme.dart';
import '../vani_controller.dart';
import 'common.dart';

/// Model switcher: pick/download a catalog model, add one from any URL, delete
/// a downloaded/user-added one, or load a custom model file. Inline or sheet.
class ModelPicker extends StatelessWidget {
  const ModelPicker({super.key, required this.ctrl});

  final VaniController ctrl;

  Future<String?> _chooseEngine(BuildContext context, String title) async {
    final engines = ctrl.availableEngines.value;
    var selected = 'auto';
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Auto picks the engine from the native file-extension '
                  'registry. Choose an engine manually for any other model '
                  'format.',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selected,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Engine',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: 'auto',
                      child: Text('Auto (by file extension)'),
                    ),
                    for (final e in engines)
                      DropdownMenuItem(value: e, child: Text(e)),
                  ],
                  onChanged: (v) => setState(() => selected = v ?? 'auto'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, selected),
              child: const Text('Continue'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickCustom(BuildContext context) async {
    final engine = await _chooseEngine(context, 'Load custom model file');
    if (engine == null || !context.mounted) return;
    const group = XTypeGroup(
      label: 'Speech model',
      extensions: [
        'bin',
        'gguf',
        'tflite',
        'lite',
        'model',
        'onnx',
        'ort',
        'mnn',
        'task',
        'nemo',
      ],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file != null) {
      await ctrl.loadCustomModel(
        file.path,
        engine: engine == 'auto' ? null : engine,
      );
    }
  }

  Future<void> _pickUrl(BuildContext context) async {
    final result =
        await showDialog<({String url, String label, String engine})>(
          context: context,
          builder: (ctx) =>
              _AddModelUrlDialog(engines: ctrl.availableEngines.value),
        );
    if (result == null) return;
    await ctrl.addModelFromUrl(
      url: result.url,
      label: result.label,
      engine: result.engine == 'auto' ? null : result.engine,
    );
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
          final models = ctrl.models.value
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
                  onDelete: installed.contains(m.id) || m.userAdded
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
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextButton.icon(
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
              TextButton.icon(
                onPressed: busy ? null : () => _pickUrl(context),
                icon: const Icon(Icons.link, size: 16),
                label: const Text('Add model from URL…'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                ),
              ),
            ],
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
                          '${model.approxMb > 0 ? '${model.approxMb} MB · ' : ''}'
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

class _AddModelUrlDialog extends StatefulWidget {
  const _AddModelUrlDialog({required this.engines});

  final List<String> engines;

  @override
  State<_AddModelUrlDialog> createState() => _AddModelUrlDialogState();
}

class _AddModelUrlDialogState extends State<_AddModelUrlDialog> {
  final _url = TextEditingController();
  final _label = TextEditingController();
  String _engine = 'auto';
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    _label.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _url.text.trim();
    if (url.isEmpty) {
      setState(() => _error = 'Enter a model URL');
      return;
    }
    Navigator.pop(context, (
      url: url,
      label: _label.text.trim(),
      engine: _engine,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add model from URL'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Download any model file supported by a registered engine '
              '(HuggingFace or your own URL). It is saved on-device and '
              'appears in the model list.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _url,
              decoration: InputDecoration(
                labelText: 'Model URL',
                hintText: 'https://huggingface.co/.../model.gguf',
                errorText: _error,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _label,
              decoration: const InputDecoration(
                labelText: 'Display name (optional)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _engine,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Engine',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                const DropdownMenuItem(
                  value: 'auto',
                  child: Text('Auto (by file extension)'),
                ),
                for (final e in widget.engines)
                  DropdownMenuItem(value: e, child: Text(e)),
              ],
              onChanged: (v) => setState(() => _engine = v ?? 'auto'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Download & load')),
      ],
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
