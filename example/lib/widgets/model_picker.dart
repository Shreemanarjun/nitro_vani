import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';

import '../model_catalog.dart';
import '../theme.dart';
import '../vani_controller.dart';
import 'common.dart';

/// Model library: pick/download one of the catalog models, add one from any
/// URL, delete a downloaded/user-added one, or load a custom model file.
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
          title: Row(
            children: [
              const IconTile(icon: Icons.tune, size: 34, iconSize: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title, style: Theme.of(ctx).textTheme.titleMedium),
              ),
            ],
          ),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const NoticeBox(
                  icon: Icons.auto_fix_high_outlined,
                  message:
                      'Auto picks the engine from the native file-extension '
                      'registry. Choose an engine manually for any other model '
                      'format.',
                ),
                const SizedBox(height: 14),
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
        'tzf',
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
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const IconTile(icon: Icons.model_training, size: 40, iconSize: 21),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Model library',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 1),
                  Text(
                    'Download catalog models or plug in your own speech models.',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: () => Navigator.maybePop(context),
              icon: const Icon(Icons.close, size: 20),
              tooltip: 'Close',
            ),
          ],
        ),
        const SizedBox(height: 16),
        _ActiveModelSummary(ctrl: ctrl),
        const SizedBox(height: 14),
        Watch((context) {
          final engines = ctrl.availableEngines.value;
          if (engines.isEmpty) return const SizedBox.shrink();
          final active = ctrl.activeEngine.value;
          return Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'ENGINES',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.9,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              for (final e in engines)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: e == active
                        ? scheme.primary.withValues(alpha: 0.12)
                        : scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: e == active
                          ? scheme.primary.withValues(alpha: 0.35)
                          : scheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: e == active
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        e,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: e == active
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          );
        }),
        const SizedBox(height: 16),
        Text(
          'CATALOG',
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Watch((context) {
          final engines = ctrl.availableEngines.value;
          final models = ctrl.models.value
              .where((m) => engines.contains(m.engine))
              .toList();
          if (models.isEmpty) {
            return const NoticeBox(
              icon: Icons.info_outline,
              message:
                  'No speech engine is available in this build — add a custom '
                  'model file once an engine is installed.',
            );
          }
          final installed = ctrl.installedModelIds.value;
          final active = ctrl.activeModelId.value;
          final downloadingId = ctrl.downloadingModelId.value;
          final progress = ctrl.modelDownloadProgress.value;
          final switchingId = ctrl.switchingModelId.value;
          final busy =
              ctrl.isCapturing.value ||
              ctrl.isLoading.value ||
              switchingId != null;
          return Column(
            children: [
              for (final m in models)
                _ModelRow(
                  model: m,
                  isActive: active == m.id,
                  isInstalled: installed.contains(m.id),
                  isDownloading: downloadingId == m.id,
                  isSwitching: switchingId == m.id,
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
        const SizedBox(height: 12),
        Divider(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        const SizedBox(height: 12),
        Text(
          'ADD A MODEL',
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Any file supported by an installed engine can be loaded locally, or '
          'downloaded from a direct HTTP(S) URL.',
          style: TextStyle(
            fontSize: 11.5,
            height: 1.35,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        Watch((context) {
          final busy =
              ctrl.isCapturing.value ||
              ctrl.isLoading.value ||
              ctrl.switchingModelId.value != null ||
              ctrl.downloadingModelId.value != null;
          return Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: busy ? null : () => _pickCustom(context),
                icon: const Icon(Icons.folder_open, size: 17),
                label: const Text('Load local model…'),
              ),
              FilledButton.tonalIcon(
                onPressed: busy ? null : () => _pickUrl(context),
                icon: const Icon(Icons.link, size: 18),
                label: const Text('Add from URL…'),
              ),
            ],
          );
        }),
      ],
    );
  }
}

class _ActiveModelSummary extends StatelessWidget {
  const _ActiveModelSummary({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    return Watch((context) {
      final loaded = ctrl.modelLoaded.value;
      final engine = ctrl.activeEngine.value;
      final switching = ctrl.switchingModelLabel.value;
      return Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              tokens.dataPrimary.withValues(alpha: 0.14),
              tokens.dataSecondary.withValues(alpha: 0.06),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: tokens.dataPrimary.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            if (switching != null)
              SizedBox(
                width: 36,
                height: 36,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: tokens.dataPrimary,
                  ),
                ),
              )
            else
              IconTile(
                icon: loaded ? Icons.check_circle : Icons.hourglass_top,
                color: loaded ? tokens.dataPrimary : tokens.statusWarning,
                size: 36,
                filled: loaded,
              ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    switching != null ? 'SWITCHING MODEL' : 'ACTIVE MODEL',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.9,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    switching != null
                        ? 'Switching to $switching…'
                        : loaded
                        ? ctrl.modelKind.value
                        : 'Loading model…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (switching == null && engine.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      'Engine · $engine',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    });
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({
    required this.model,
    required this.isActive,
    required this.isInstalled,
    required this.isDownloading,
    required this.isSwitching,
    required this.progress,
    required this.disabled,
    required this.onUse,
    required this.onDelete,
  });

  final SpeechModel model;
  final bool isActive;
  final bool isInstalled;
  final bool isDownloading;
  final bool isSwitching;
  final double? progress;
  final bool disabled;
  final VoidCallback onUse;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    final statusColor = isActive
        ? tokens.dataPrimary
        : isInstalled
        ? tokens.statusGood
        : scheme.onSurfaceVariant;
    final statusIcon = isActive
        ? Icons.check_circle
        : isDownloading
        ? Icons.sync
        : isInstalled
        ? Icons.download_done
        : Icons.cloud_download_outlined;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: disabled || isActive ? null : onUse,
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
            decoration: BoxDecoration(
              color: isActive
                  ? tokens.dataPrimary.withValues(alpha: 0.08)
                  : tokens.chartSurface.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isActive
                    ? tokens.dataPrimary.withValues(alpha: 0.45)
                    : scheme.outlineVariant.withValues(alpha: 0.55),
              ),
            ),
            child: Row(
              children: [
                if (isSwitching)
                  SizedBox(
                    width: 36,
                    height: 36,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: tokens.dataPrimary,
                      ),
                    ),
                  )
                else
                  IconTile(
                    icon: statusIcon,
                    color: statusColor,
                    size: 36,
                    iconSize: 18,
                    filled: isActive,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              model.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest.withValues(
                                alpha: 0.7,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              model.engine,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        model.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 5),
                      if (isSwitching)
                        Text(
                          'switching…',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.dataPrimary,
                          ),
                        )
                      else if (isDownloading)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: LinearProgressIndicator(
                                    value: progress,
                                    minHeight: 5,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                progress == null
                                    ? '…'
                                    : '${(progress! * 100).round()}%',
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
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
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: statusColor,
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
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      setState(() => _error = 'Model URL must start with http:// or https://');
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
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Row(
        children: [
          const IconTile(icon: Icons.link, size: 34, iconSize: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Add model from URL',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Download any model file supported by a registered engine from '
              'HuggingFace or your own URL. It is saved on-device and appears '
              'in the catalog.',
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _url,
              decoration: InputDecoration(
                labelText: 'Model URL',
                hintText: 'https://huggingface.co/.../model.gguf',
                errorText: _error,
                prefixIcon: const Icon(Icons.public, size: 18),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _label,
              decoration: const InputDecoration(
                labelText: 'Display name (optional)',
                prefixIcon: Icon(Icons.label_outline, size: 18),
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
    useSafeArea: true,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ModelPicker(ctrl: ctrl),
          ),
        ),
      ),
    ),
  );
}
