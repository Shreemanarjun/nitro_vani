import 'package:flutter/material.dart';
import 'package:nitro_vani/nitro_vani.dart' as plugin;

import '../theme.dart';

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

  @override
  void didUpdateWidget(TranscriptView old) {
    super.didUpdateWidget(old);
    // Keep the newest utterance in view as segments arrive.
    if (widget.segments.length != old.segments.length ||
        widget.partial?.text != old.partial?.text) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
          );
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
        : (segs.fold<int>(0, (a, s) => a + s.inferenceMs) / segs.length).round();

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
              constraints: BoxConstraints(maxHeight: widget.compact ? 240 : 360),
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
                  return _PartialCard(segment: partial!, compact: widget.compact);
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
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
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
          _ConfidenceBar(confidence: segment.confidence, color: tokens.dataPrimary),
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
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: primary.withValues(alpha: 0.5)),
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
      message: 'transcribed in ${_fmtMs(inferenceMs)} '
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
