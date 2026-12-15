import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:signals_flutter/signals_flutter.dart';
import 'package:textf/textf.dart';

import '../theme.dart';
import '../vani_controller.dart';
import 'common.dart';

/// Renders live transcription as a stack of per-utterance cards so it is clear
/// *which chunk produced which text* and *how long the engine took*: each card
/// shows the audio time-range, the recognized text, its confidence, and the
/// wall-clock transcription latency ([plugin.TranscriptSegment.inferenceMs]).
/// The in-progress (non-final) segment renders distinctly at the bottom.
class TranscriptView extends StatefulWidget {
  const TranscriptView({
    super.key,
    required this.segments,
    required this.partial,
    required this.totalInferenceMs,
    this.compact = false,
  });

  /// Finalized segments, oldest first.
  final List<plugin.TranscriptSegment> segments;

  /// The current in-progress segment, or null.
  final plugin.TranscriptSegment? partial;

  /// Cumulative transcription time for the session, in ms.
  final int totalInferenceMs;

  /// Tighter spacing/type for narrow (mobile) layouts.
  final bool compact;

  @override
  State<TranscriptView> createState() => _TranscriptViewState();
}

class _TranscriptViewState extends State<TranscriptView> {
  final _scroll = ScrollController();

  bool _isNearBottom() {
    if (!_scroll.hasClients) return true;
    final pos = _scroll.position;
    return pos.maxScrollExtent - pos.pixels < 120;
  }

  @override
  void didUpdateWidget(TranscriptView old) {
    super.didUpdateWidget(old);
    // Keep the newest utterance in view when near the bottom, without fighting
    // manual scrollback or restarting animations on high-rate partial updates.
    // Check before layout so growing >120px doesn't look like scrolling away.
    final countChanged = widget.segments.length != old.segments.length;
    final partialChanged = widget.partial?.text != old.partial?.text;
    if ((countChanged || partialChanged) && _isNearBottom()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scroll.hasClients) return;
        final pos = _scroll.position;
        if (pos.isScrollingNotifier.value) return;
        if (countChanged) {
          _scroll.animateTo(
            pos.maxScrollExtent,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
          );
        } else {
          _scroll.jumpTo(pos.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.vani;
    final hint = Theme.of(context).hintColor;
    final segs = widget.segments;
    final partial = widget.partial;
    final isEmpty = segs.isEmpty && (partial == null || partial.text.isEmpty);

    final avgMs = segs.isEmpty
        ? 0
        : (segs.fold<int>(0, (a, s) => a + s.inferenceMs) / segs.length)
              .round();

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: tokens.chartSurface,
        borderRadius: BorderRadius.circular(12),
      ),
      padding: EdgeInsets.all(widget.compact ? 10 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: title + session timing summary.
          Row(
            children: [
              Icon(Icons.subtitles_outlined, size: 15, color: hint),
              const SizedBox(width: 6),
              Text(
                'Live transcript',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                  color: hint,
                ),
              ),
              const Spacer(),
              if (segs.isNotEmpty) ...[
                _MetaChip(
                  icon: Icons.tag,
                  label: '${segs.length}',
                  tooltip: 'segments',
                  color: hint,
                ),
                const SizedBox(width: 6),
                _MetaChip(
                  icon: Icons.timer_outlined,
                  label: _fmtMs(widget.totalInferenceMs),
                  tooltip: 'total transcribe time (avg ${_fmtMs(avgMs)}/seg)',
                  color: hint,
                ),
              ],
            ],
          ),
          SizedBox(height: widget.compact ? 8 : 10),
          if (isEmpty)
            _EmptyState(compact: widget.compact)
          else
            ConstrainedBox(
              // Grows with content, then scrolls — works inside the card's
              // (unbounded) parent ListView.
              constraints: BoxConstraints(
                maxHeight: widget.compact ? 240 : 360,
              ),
              child: ListView.separated(
                controller: _scroll,
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: segs.length + (partial != null ? 1 : 0),
                separatorBuilder: (_, _) =>
                    SizedBox(height: widget.compact ? 6 : 8),
                itemBuilder: (context, i) {
                  if (i < segs.length) {
                    return _SegmentCard(
                      index: i,
                      segment: segs[i],
                      compact: widget.compact,
                    );
                  }
                  return _PartialCard(
                    segment: partial!,
                    compact: widget.compact,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// A finalized utterance: time-range, text, confidence, transcribe latency.
class _SegmentCard extends StatelessWidget {
  const _SegmentCard({
    required this.index,
    required this.segment,
    required this.compact,
  });

  final int index;
  final plugin.TranscriptSegment segment;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    final durationMs = (segment.endMs - segment.startMs).clamp(1, 1 << 30);
    final rtf = segment.inferenceMs / durationMs; // <1 = faster than real time

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '#${index + 1}',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.dataPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              _TimeRange(startMs: segment.startMs, endMs: segment.endMs),
              const Spacer(),
              _LatencyBadge(inferenceMs: segment.inferenceMs, rtf: rtf),
            ],
          ),
          SizedBox(height: compact ? 4 : 6),
          SelectableText(
            segment.text.isEmpty ? '—' : segment.text,
            style: TextStyle(
              fontSize: compact ? 13 : 14,
              height: 1.35,
              color: scheme.onSurface,
            ),
          ),
          SizedBox(height: compact ? 5 : 7),
          _ConfidenceBar(
            confidence: segment.confidence,
            color: tokens.dataPrimary,
          ),
        ],
      ),
    );
  }
}

/// The in-progress segment: accent border, "recognizing" pulse, italic text.
class _PartialCard extends StatelessWidget {
  const _PartialCard({required this.segment, required this.compact});

  final plugin.TranscriptSegment segment;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: primary.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _TimeRange(
                startMs: segment.startMs,
                endMs: segment.endMs,
                color: primary,
              ),
              const SizedBox(width: 8),
              _Pulse(color: primary),
              const SizedBox(width: 5),
              Text(
                'recognizing…',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: primary,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 4 : 6),
          Text(
            segment.text.isEmpty ? '…' : segment.text,
            style: TextStyle(
              fontSize: compact ? 13 : 14,
              height: 1.35,
              fontStyle: FontStyle.italic,
              color: scheme.onSurface.withValues(alpha: 0.85),
            ),
          ),
        ],
      ),
    );
  }
}

class _TimeRange extends StatelessWidget {
  const _TimeRange({required this.startMs, required this.endMs, this.color});
  final int startMs;
  final int endMs;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).hintColor;
    return Text(
      '${_fmtClock(startMs)}–${_fmtClock(endMs)}',
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: c,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

/// Transcribe latency, tinted by real-time factor (green = faster than audio).
class _LatencyBadge extends StatelessWidget {
  const _LatencyBadge({required this.inferenceMs, required this.rtf});
  final int inferenceMs;
  final double rtf;

  @override
  Widget build(BuildContext context) {
    final tokens = context.vani;
    final color = rtf <= 1.0
        ? tokens.statusGood
        : rtf <= 2.0
        ? tokens.statusWarning
        : tokens.statusCritical;
    return Tooltip(
      message:
          'transcribed in ${_fmtMs(inferenceMs)} '
          '(${rtf.toStringAsFixed(rtf < 10 ? 1 : 0)}× real-time)',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bolt, size: 11, color: color),
            const SizedBox(width: 3),
            Text(
              _fmtMs(inferenceMs),
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConfidenceBar extends StatelessWidget {
  const _ConfidenceBar({required this.confidence, required this.color});
  final double confidence;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    final pct = (confidence.clamp(0.0, 1.0) * 100).round();
    return Row(
      children: [
        Text(
          'conf',
          style: TextStyle(fontSize: 9.5, color: hint, letterSpacing: 0.3),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: confidence.clamp(0.0, 1.0),
              minHeight: 4,
              backgroundColor: hint.withValues(alpha: 0.18),
              valueColor: AlwaysStoppedAnimation(color),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          '$pct%',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: hint,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.color,
  });
  final IconData icon;
  final String label;
  final String tooltip;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.compact});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: compact ? 10 : 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 2, color: hint),
          ),
          const SizedBox(width: 10),
          Text(
            'Listening — speak to see transcribed chunks…',
            style: TextStyle(fontSize: 12.5, color: hint),
          ),
        ],
      ),
    );
  }
}

/// A small pulsing dot signalling active recognition.
class _Pulse extends StatefulWidget {
  const _Pulse({required this.color});
  final Color color;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
      child: Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
    );
  }
}

/// "M:SS.d" wall-clock formatting for an audio offset in ms.
String _fmtClock(int ms) {
  final totalSecs = ms / 1000.0;
  final m = totalSecs ~/ 60;
  final s = (totalSecs % 60);
  return '$m:${s.toStringAsFixed(1).padLeft(4, '0')}';
}

/// Human transcribe-latency: "142 ms" or "1.4 s".
String _fmtMs(int ms) =>
    ms < 1000 ? '$ms ms' : '${(ms / 1000).toStringAsFixed(1)} s';

class MarkdownTranscriptWorkspace extends StatelessWidget {
  const MarkdownTranscriptWorkspace({super.key, required this.ctrl});

  final VaniController ctrl;

  /// Handles a tap on a text hyperlink (`vani://chunk/<startMs>/<endMs>`):
  /// plays that chunk inline. Tapping another link supersedes the current
  /// playback (the controller moves the playhead), so only one plays at once.
  void _handleChunkTap(BuildContext context, String url) {
    final uri = Uri.tryParse(url);
    final parts = uri?.pathSegments ?? const <String>[];
    final startMs =
        (parts.isNotEmpty ? int.tryParse(parts[0]) : null) ??
        int.tryParse(url.split('/').last) ??
        0;
    final endMs = parts.length >= 2 ? int.tryParse(parts[1]) : null;
    if (ctrl.isCapturing.value) {
      _toast(context, 'Stop recording, then tap the text to play that part');
      return;
    }
    if (ctrl.transcriptSourceFile.value == null) {
      // The transcript wasn't saved to a file (Save file was off), so there is
      // no audio to play back for it.
      _toast(context, 'Enable “Save file” to play the transcribed audio');
      return;
    }
    for (final s in ctrl.transcriptSegments.value) {
      if (s.startMs == startMs && (endMs == null || s.endMs == endMs)) {
        ctrl.playChunk(s.startMs, s.endMs);
        return;
      }
    }
  }

  void _toast(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(milliseconds: 1800),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;

    // The card is split into independently-reactive sections so that the
    // frequent partial updates (~every 600 ms) rebuild ONLY the small partial
    // line inside _TranscriptBody — never the whole card, metrics, or the
    // finals paragraph. That keeps a long transcript from re-building the
    // markdown string and re-parsing/re-laying-out O(n) text on every partial.
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const IconTile(
                  icon: Icons.article_outlined,
                  size: 40,
                  iconSize: 21,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Transcript',
                        style: Theme.of(
                          context,
                        ).textTheme.titleLarge?.copyWith(fontSize: 19),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        'Live markdown with clickable audio chunks.',
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                // Copy: reactive only to whether finals exist; the markdown
                // string is built lazily when pressed, never on every rebuild.
                Watch((context) {
                  final hasContent = ctrl.transcriptSegments.value.isNotEmpty;
                  return Tooltip(
                    message: 'Copy markdown',
                    child: IconButton.filledTonal(
                      onPressed: hasContent
                          ? () => Clipboard.setData(
                              ClipboardData(
                                text: buildChunkedMarkdownTranscript(
                                  ctrl.transcriptSegments.value,
                                  _visiblePartial(ctrl.partialSegment.value),
                                ),
                              ),
                            )
                          : null,
                      icon: const Icon(Icons.copy_all_outlined),
                    ),
                  );
                }),
              ],
            ),
            const SizedBox(height: 16),
            // Metrics: reactive to finals/timing only — NOT to the partial.
            Watch((context) {
              final segs = ctrl.transcriptSegments.value;
              final totalMs = ctrl.totalInferenceMs.value;
              final transcribing = ctrl.transcribeWhileRecording.value;
              final words = _wordCount(segs, null);
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _TranscriptMetric(
                    icon: Icons.splitscreen_outlined,
                    label: '${segs.length} chunks',
                  ),
                  _TranscriptMetric(
                    icon: Icons.notes_outlined,
                    label: '$words words',
                  ),
                  _TranscriptMetric(
                    icon: Icons.timer_outlined,
                    label: totalMs == 0 ? '0 ms engine time' : _fmtMs(totalMs),
                  ),
                  _TranscriptMetric(
                    icon: transcribing
                        ? Icons.closed_caption
                        : Icons.closed_caption_disabled_outlined,
                    label: transcribing
                        ? 'live transcription on'
                        : 'live transcription off',
                  ),
                ],
              );
            }),
            const SizedBox(height: 14),
            _NowPlayingBar(ctrl: ctrl),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      tokens.chartSurface.withValues(alpha: 0.75),
                      tokens.chartSurface.withValues(alpha: 0.35),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.65),
                  ),
                ),
                child: _TranscriptBody(ctrl: ctrl, onChunkTap: _handleChunkTap),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The scrollable transcript. The finals paragraph and the in-progress partial
/// render in SEPARATE reactive nodes (sibling `Watch`es), so:
///   • a partial update (~600 ms) re-lays-out only the one partial line, and
///   • the finals paragraph rebuilds only when a new final segment arrives.
/// This is what removes the O(n)-per-partial (and O(n²)-per-session) cost.
class _TranscriptBody extends StatefulWidget {
  const _TranscriptBody({required this.ctrl, required this.onChunkTap});

  final VaniController ctrl;
  final void Function(BuildContext context, String url) onChunkTap;

  @override
  State<_TranscriptBody> createState() => _TranscriptBodyState();
}

class _TranscriptBodyState extends State<_TranscriptBody> {
  // Shared with the Scrollbar so it always has a ScrollPosition attached.
  final _scroll = ScrollController();
  int _lastCount = 0;
  String _lastPartial = '';

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _autoScroll({required bool animate}) {
    // Capture near-bottom state before layout updates maxScrollExtent so a
    // tall incoming segment/first block still scrolls cleanly to the bottom.
    final shouldScroll =
        !_scroll.hasClients ||
        (_scroll.position.maxScrollExtent - _scroll.position.pixels) < 120;
    if (!shouldScroll) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      if (pos.isScrollingNotifier.value) return;
      if (animate) {
        _scroll.animateTo(
          pos.maxScrollExtent,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(pos.maxScrollExtent);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    final baseStyle = TextStyle(
      color: scheme.onSurface,
      fontSize: 15.5,
      height: 1.9,
      letterSpacing: 0.05,
    );

    return Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // FINALS — rebuilds ONLY when the segment count changes (a new
            // final), never on the ~600 ms partial cadence. Each chunk's text
            // is a tappable link that plays that moment.
            Watch((context) {
              final segs = widget.ctrl.transcriptSegments.value;
              if (segs.length != _lastCount) {
                _lastCount = segs.length;
                _autoScroll(animate: true);
              }
              if (segs.isEmpty) return const SizedBox.shrink();
              final buffer = StringBuffer();
              for (final s in segs) {
                final t = s.text.trim();
                if (t.isEmpty) continue;
                buffer.write(
                  '[${_escapeTextf(t)}](vani://chunk/${s.startMs}/${s.endMs}) ',
                );
              }
              return TextfOptions(
                onLinkTap: (url, _) => widget.onChunkTap(context, url),
                linkMouseCursor: SystemMouseCursors.click,
                linkStyle: TextStyle(
                  color: scheme.onSurface,
                  decoration: TextDecoration.underline,
                  decorationColor: tokens.dataPrimary.withValues(alpha: 0.4),
                  decorationThickness: 1.5,
                ),
                child: Textf(buffer.toString().trimRight(), style: baseStyle),
              );
            }),
            // PARTIAL — its own render node, so an update re-lays-out only this
            // one line rather than the whole finals paragraph.
            Watch((context) {
              final segs = widget.ctrl.transcriptSegments.value;
              final partial = _visiblePartial(widget.ctrl.partialSegment.value);
              final partialText = partial?.text.trim() ?? '';
              if (partialText != _lastPartial) {
                _lastPartial = partialText;
                if (partialText.isNotEmpty) _autoScroll(animate: false);
              }
              if (partial == null) {
                if (segs.isNotEmpty) return const SizedBox.shrink();
                return _MarkdownEmptyState(
                  referenceMode:
                      !widget.ctrl.modelLoaded.value ||
                      widget.ctrl.activeModelId.value == 'reference' ||
                      widget.ctrl.activeEngine.value == 'reference',
                );
              }
              return Padding(
                padding: EdgeInsets.only(top: segs.isEmpty ? 0 : 6),
                child: Textf(
                  '*${_escapeTextf(partialText)}…*',
                  style: baseStyle.copyWith(color: scheme.onSurfaceVariant),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}

/// Backslash-escapes textf formatting markers so arbitrary recognized text
/// can't accidentally trigger bold/italic/link formatting in the paragraph.
String _escapeTextf(String s) {
  const specials = r'\`*_~[]()^=+{}';
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (specials.contains(ch)) out.write(r'\');
    out.write(ch);
  }
  return out.toString();
}

/// Non-modal "now playing" bar shown while a transcript chunk plays. Being
/// non-modal is the point: tapping another phrase in the paragraph still works
/// and simply supersedes the current playback. Shows the playing chunk's range,
/// progress within the chunk, and a stop button.
class _NowPlayingBar extends StatelessWidget {
  const _NowPlayingBar({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final startMs = ctrl.playingChunkStart.value;
      if (startMs == null) return const SizedBox.shrink();
      final playingEndMs = ctrl.playingChunkEndMs;
      plugin.TranscriptSegment? seg;
      for (final s in ctrl.transcriptSegments.value) {
        if (s.startMs == startMs &&
            (playingEndMs == null || s.endMs == playingEndMs)) {
          seg = s;
          break;
        }
      }
      final endMs = seg?.endMs ?? playingEndMs;
      if (endMs == null) return const SizedBox.shrink();
      final spanMs = (endMs - startMs).clamp(1, 1 << 30).toInt();
      final pos = ctrl.replayPositionMs.value.clamp(startMs, endMs).toInt();
      final frac = ((pos - startMs) / spanMs).clamp(0.0, 1.0);
      final tokens = context.vani;
      final scheme = Theme.of(context).colorScheme;

      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(
          color: tokens.dataPrimary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: tokens.dataPrimary.withValues(alpha: 0.28)),
        ),
        child: Row(
          children: [
            Icon(Icons.graphic_eq, size: 16, color: tokens.dataPrimary),
            const SizedBox(width: 8),
            Text(
              '${_fmtClock(startMs)}–${_fmtClock(endMs)}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tokens.dataPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: frac,
                  minHeight: 5,
                  backgroundColor: scheme.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation(tokens.dataPrimary),
                ),
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Stop',
              onPressed: ctrl.stopChunkPlayback,
              icon: Icon(Icons.stop_circle, color: tokens.dataPrimary),
            ),
          ],
        ),
      );
    });
  }
}

class _TranscriptMetric extends StatelessWidget {
  const _TranscriptMetric({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: context.vani.dataPrimary),
          const SizedBox(width: 6),
          // Flexible + ellipsis so the chip shrinks instead of overflowing
          // when the transcript panel is narrow.
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MarkdownEmptyState extends StatelessWidget {
  const _MarkdownEmptyState({required this.referenceMode});

  final bool referenceMode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Non-scrolling: it lives inside _TranscriptBody's scroll view, which
    // handles overflow.
    final tokens = context.vani;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [
                      tokens.dataPrimary.withValues(alpha: 0.18),
                      tokens.dataSecondary.withValues(alpha: 0.08),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  border: Border.all(
                    color: tokens.dataPrimary.withValues(alpha: 0.18),
                  ),
                ),
                child: Icon(
                  referenceMode
                      ? Icons.graphic_eq_rounded
                      : Icons.article_outlined,
                  size: 34,
                  color: tokens.dataPrimary,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                referenceMode
                    ? 'The bundled reference model is only finding audio chunks.'
                    : 'Markdown will appear here as words are recognized.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                referenceMode
                    ? 'Use a real speech-to-text model for more than audio '
                          'chunks; empty chunks are hidden from the transcript.'
                    : 'Each transcript chunk includes a visible marker, '
                          'timestamp range, confidence, and engine latency.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String buildChunkedMarkdownTranscript(
  List<plugin.TranscriptSegment> segments,
  plugin.TranscriptSegment? partial,
) {
  final buffer = StringBuffer();
  final visibleSegments = _textSegments(segments);
  for (var i = 0; i < visibleSegments.length; i++) {
    _writeMarkdownSegment(buffer, visibleSegments[i], i + 1, isPartial: false);
  }
  final visiblePartial = _visiblePartial(partial);
  if (visiblePartial != null) {
    _writeMarkdownSegment(
      buffer,
      visiblePartial,
      visibleSegments.length + 1,
      isPartial: true,
    );
  }
  return buffer.toString().trimRight();
}

void _writeMarkdownSegment(
  StringBuffer buffer,
  plugin.TranscriptSegment segment,
  int number, {
  required bool isPartial,
}) {
  final chunkId = 'chunk-${number.toString().padLeft(3, '0')}';
  final start = _fmtClock(segment.startMs);
  final end = _fmtClock(segment.endMs);
  final confidence = (segment.confidence.clamp(0.0, 1.0) * 100).round();
  final latency = _fmtMs(segment.inferenceMs);
  final status = isPartial ? 'partial' : 'final';
  final text = segment.text.trim();

  buffer
    ..writeln(
      '<!-- audio-chunk: $chunkId start=$start end=$end status=$status -->',
    )
    // The chunk id is a markdown link to its audio moment, so exported
    // markdown keeps audio chunks clickable too.
    ..writeln('### [$chunkId](vani://chunk/${segment.startMs}) | $start-$end')
    ..writeln(
      '_status: $status | confidence: $confidence% | latency: ${latency}_',
    )
    ..writeln()
    ..writeln(text)
    ..writeln();
}

int _wordCount(
  List<plugin.TranscriptSegment> segments,
  plugin.TranscriptSegment? partial,
) {
  final text = [
    ..._textSegments(segments).map((s) => s.text.trim()),
    if (_visiblePartial(partial) != null) partial!.text.trim(),
  ].join(' ');
  return RegExp(r'\S+').allMatches(text.trim()).length;
}

List<plugin.TranscriptSegment> _textSegments(
  List<plugin.TranscriptSegment> segments,
) => segments.where((segment) => segment.text.trim().isNotEmpty).toList();

plugin.TranscriptSegment? _visiblePartial(plugin.TranscriptSegment? partial) {
  if (partial == null || partial.text.trim().isEmpty) return null;
  return partial;
}
