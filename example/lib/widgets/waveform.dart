import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';

/// Rolling amplitude bars (voice-memo style). Feed one value per PCM chunk
/// (0.0–1.0, typically the chunk RMS); the newest value is rightmost.
/// When [speechFlags] is provided (parallel to [levels]), speech bars use
/// the primary color and silence bars are dimmed — live VAD highlighting.
class WaveformBarsView extends StatelessWidget {
  const WaveformBarsView({
    super.key,
    required this.levels,
    this.speechFlags,
    this.height = 56,
    this.color,
    this.paused = false,
  });

  final List<double> levels;
  final List<bool>? speechFlags;
  final double height;
  final Color? color;
  final bool paused;

  @override
  Widget build(BuildContext context) {
    final tokens = context.vani;
    final barColor = color ?? (paused ? tokens.silence : tokens.dataPrimary);
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _BarsPainter(
          levels: levels,
          speechFlags: speechFlags,
          color: barColor,
          silenceColor: tokens.silence,
        ),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.levels,
    required this.color,
    required this.silenceColor,
    this.speechFlags,
  });

  final List<double> levels;
  final List<bool>? speechFlags;
  final Color color;
  final Color silenceColor;

  static const _barWidth = 3.0;
  static const _barGap = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final faint = Paint()
      ..color = color.withValues(alpha: 0.25)
      ..strokeWidth = 1;

    final midY = size.height / 2;
    canvas.drawLine(Offset(0, midY), Offset(size.width, midY), faint);

    if (levels.isEmpty) return;
    final slots = (size.width / (_barWidth + _barGap)).floor();
    final skipped = levels.length > slots ? levels.length - slots : 0;
    final visible = levels.sublist(skipped);
    final flags = speechFlags != null && speechFlags!.length == levels.length
        ? speechFlags!.sublist(skipped)
        : null;

    final speechPaint = Paint()
      ..color = color
      ..strokeWidth = _barWidth
      ..strokeCap = StrokeCap.round;
    final silencePaint = Paint()
      ..color = silenceColor
      ..strokeWidth = _barWidth
      ..strokeCap = StrokeCap.round;

    // Right-align so the newest bar hugs the right edge.
    var x =
        size.width -
        _barWidth / 2 -
        (visible.length - 1) * (_barWidth + _barGap);
    for (var i = 0; i < visible.length; i++) {
      final magnitude =
          (visible[i].clamp(0.0, 1.0)) * (size.height / 2 - 2) + 1.5;
      final paint = (flags == null || flags[i]) ? speechPaint : silencePaint;
      canvas.drawLine(
        Offset(x, midY - magnitude),
        Offset(x, midY + magnitude),
        paint,
      );
      x += _barWidth + _barGap;
    }
  }

  @override
  bool shouldRepaint(_BarsPainter oldDelegate) =>
      oldDelegate.levels != levels ||
      oldDelegate.speechFlags != speechFlags ||
      oldDelegate.color != color;
}

/// Frequency-spectrum bars from the C++ FFT (computeSpectrum). Bins are
/// grouped into log-spaced bands so lows don't dominate the display.
class SpectrumView extends StatelessWidget {
  const SpectrumView({
    super.key,
    required this.bins,
    this.height = 64,
    this.bands = 32,
    this.framed = true,
  });

  /// Linear magnitude bins (0.0–1.0), typically fftSize/2 values.
  final List<double> bins;
  final double height;
  final int bands;
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.vani;
    final paint = CustomPaint(
      painter: _SpectrumPainter(
        bins: bins,
        bands: bands,
        color: tokens.dataPrimary,
      ),
    );
    if (!framed) {
      return SizedBox(height: height, width: double.infinity, child: paint);
    }
    return Container(
      height: height,
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            tokens.chartSurface,
            Color.lerp(tokens.chartSurface, tokens.dataPrimary, 0.05)!,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: paint,
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  _SpectrumPainter({
    required this.bins,
    required this.bands,
    required this.color,
  });

  final List<double> bins;
  final int bands;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (bins.isEmpty || bands <= 0) return;
    final bandWidth = size.width / bands;
    for (var b = 0; b < bands; b++) {
      // Log-spaced band edges over the bin range.
      final start = (math.pow(bins.length.toDouble(), b / bands) - 1).floor();
      final end = math.max(
        (math.pow(bins.length.toDouble(), (b + 1) / bands)).ceil(),
        start + 1,
      );
      var peak = 0.0;
      for (var i = start; i < end && i < bins.length; i++) {
        if (bins[i] > peak) peak = bins[i];
      }
      // Perceptual scale: -60 dB → 0, 0 dBFS → 1.
      final db = peak <= 0.001 ? -60.0 : 20 * math.log(peak) / math.ln10;
      final value = ((db + 60) / 60).clamp(0.0, 1.0);

      final barHeight = value * (size.height - 2);
      final rect = Rect.fromLTWH(
        b * bandWidth + 1,
        size.height - barHeight,
        bandWidth - 2,
        barHeight,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(2)),
        Paint()..color = color.withValues(alpha: 0.4 + 0.6 * value),
      );
    }
  }

  @override
  bool shouldRepaint(_SpectrumPainter oldDelegate) =>
      oldDelegate.bins != bins || oldDelegate.color != color;
}

/// Live oscilloscope over the most recent PCM chunk's samples (-1.0–1.0).
class ScopeView extends StatelessWidget {
  const ScopeView({
    super.key,
    required this.samples,
    this.height = 72,
    this.color,
    this.framed = true,
  });

  final List<double> samples;
  final double height;
  final Color? color;
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.vani;
    final paint = CustomPaint(
      painter: _ScopePainter(
        samples: samples,
        color: color ?? tokens.dataSecondary,
      ),
    );
    if (!framed) {
      return SizedBox(height: height, width: double.infinity, child: paint);
    }
    return Container(
      height: height,
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            tokens.chartSurface,
            Color.lerp(tokens.chartSurface, tokens.dataSecondary, 0.05)!,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: paint,
    );
  }
}

class _ScopePainter extends CustomPainter {
  _ScopePainter({required this.samples, required this.color});

  final List<double> samples;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final midY = size.height / 2;
    final gridPaint = Paint()
      ..color = color.withValues(alpha: 0.16)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, midY), Offset(size.width, midY), gridPaint);
    for (final frac in [0.25, 0.75]) {
      final x = size.width * frac;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }

    if (samples.length < 2) return;
    final linePaint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    final stepX = size.width / (samples.length - 1);
    for (var i = 0; i < samples.length; i++) {
      final y = midY - samples[i].clamp(-1.0, 1.0) * (size.height / 2 - 2);
      if (i == 0) {
        path.moveTo(0, y);
      } else {
        path.lineTo(i * stepX, y);
      }
    }
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(_ScopePainter oldDelegate) =>
      oldDelegate.samples != samples || oldDelegate.color != color;
}

/// Static file envelope with a playback-progress overlay, an optional VAD
/// tint per bucket ([speechFlags]: silence buckets are grey), and — when
/// [onSeek] is set — tap/drag scrubbing that reports the target fraction.
class ReplayWaveformView extends StatelessWidget {
  const ReplayWaveformView({
    super.key,
    required this.envelope,
    required this.progress,
    this.speechFlags,
    this.onSeek,
    this.height = 48,
  });

  /// Per-bucket peak amplitudes (0.0–1.0) across the whole file.
  final List<double> envelope;

  /// Playback position, 0.0–1.0.
  final double progress;

  /// Per-bucket speech flags (same length as [envelope]).
  final List<bool>? speechFlags;

  /// Called with the target position fraction (0.0–1.0) on tap or drag.
  final ValueChanged<double>? onSeek;

  final double height;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    return LayoutBuilder(
      builder: (context, constraints) {
        void seekAt(double dx) {
          final width = constraints.maxWidth;
          if (width <= 0 || onSeek == null) return;
          onSeek!((dx / width).clamp(0.0, 1.0));
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: onSeek == null ? null : (d) => seekAt(d.localPosition.dx),
          onHorizontalDragUpdate: onSeek == null
              ? null
              : (d) => seekAt(d.localPosition.dx),
          child: SizedBox(
            height: height,
            width: double.infinity,
            child: CustomPaint(
              painter: _EnvelopePainter(
                envelope: envelope,
                speechFlags: speechFlags,
                progress: progress.clamp(0.0, 1.0),
                playedColor: tokens.dataPrimary,
                remainingColor: tokens.dataPrimary.withValues(alpha: 0.3),
                silencePlayedColor: tokens.silence,
                silenceRemainingColor: tokens.silence.withValues(alpha: 0.35),
                cursorColor: scheme.onSurface,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _EnvelopePainter extends CustomPainter {
  _EnvelopePainter({
    required this.envelope,
    required this.progress,
    required this.playedColor,
    required this.remainingColor,
    required this.silencePlayedColor,
    required this.silenceRemainingColor,
    required this.cursorColor,
    this.speechFlags,
  });

  final List<double> envelope;
  final List<bool>? speechFlags;
  final double progress;
  final Color playedColor;
  final Color remainingColor;
  final Color silencePlayedColor;
  final Color silenceRemainingColor;
  final Color cursorColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (envelope.isEmpty) return;
    final midY = size.height / 2;
    final barWidth = math.max(size.width / envelope.length - 1, 1.0);
    final playedUntil = progress * envelope.length;
    final flags = speechFlags != null && speechFlags!.length == envelope.length
        ? speechFlags!
        : null;

    for (var i = 0; i < envelope.length; i++) {
      final played = i < playedUntil;
      final speech = flags == null || flags[i];
      final color = speech
          ? (played ? playedColor : remainingColor)
          : (played ? silencePlayedColor : silenceRemainingColor);
      final paint = Paint()
        ..color = color
        ..strokeWidth = barWidth
        ..strokeCap = StrokeCap.round;
      final x = (i + 0.5) * size.width / envelope.length;
      final magnitude =
          envelope[i].clamp(0.0, 1.0) * (size.height / 2 - 2) + 1.0;
      canvas.drawLine(
        Offset(x, midY - magnitude),
        Offset(x, midY + magnitude),
        paint,
      );
    }

    // Playback cursor.
    final cursorX = (progress * size.width).clamp(0.0, size.width);
    canvas.drawLine(
      Offset(cursorX, 0),
      Offset(cursorX, size.height),
      Paint()
        ..color = cursorColor
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_EnvelopePainter oldDelegate) =>
      oldDelegate.envelope != envelope ||
      oldDelegate.speechFlags != speechFlags ||
      oldDelegate.progress != progress ||
      oldDelegate.playedColor != playedColor;
}

/// Level meter with RMS bar, peak-hold tick, a dB readout, and a plain-text
/// verdict a non-engineer can act on ("Good level", "Too quiet", "Clipping!").
class DbMeter extends StatelessWidget {
  const DbMeter({
    super.key,
    required this.rms,
    required this.peak,
    required this.peakHold,
  });

  final double rms;
  final double peak;
  final double peakHold;

  static double _toDb(double v) =>
      v <= 0.0001 ? -80 : 20 * math.log(v) / math.ln10;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    final rmsDb = _toDb(rms);
    final label = rmsDb <= -79 ? '-∞ dB' : '${rmsDb.toStringAsFixed(1)} dB';

    final (verdict, verdictColor) = switch ((peak, rmsDb)) {
      (>= 0.98, _) => ('Clipping!', tokens.statusCritical),
      (_, > -12.0) => ('Loud', tokens.statusWarning),
      (_, > -35.0) => ('Good level', tokens.statusGood),
      (_, > -55.0) => ('Quiet', tokens.silence),
      _ => ('Very quiet', tokens.silence),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 10,
          child: CustomPaint(
            size: const Size(double.infinity, 10),
            painter: _MeterPainter(
              rms: rms,
              peakHold: peakHold,
              barColor: peak > 0.9 ? tokens.statusCritical : tokens.dataPrimary,
              trackColor: scheme.surfaceContainerHighest,
              holdColor: scheme.onSurface,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Text(
              'RMS $label  ·  Peak ${(peak * 100).toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).hintColor,
              ),
            ),
            const Spacer(),
            Text(
              verdict,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: verdictColor,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Speech-vs-silence summary: a split ratio bar with explicit text labels
/// and legend swatches — used by both the recorder and the player.
class SpeechRatioBar extends StatelessWidget {
  const SpeechRatioBar({
    super.key,
    required this.speechFraction,
    required this.speechLabel,
    required this.silenceLabel,
  });

  /// 0.0–1.0 share of speech.
  final double speechFraction;
  final String speechLabel;
  final String silenceLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.vani;
    final fraction = speechFraction.clamp(0.0, 1.0);
    final speechColor = tokens.dataPrimary;
    final silenceColor = tokens.silence.withValues(alpha: 0.45);

    Widget swatch(Color color) => Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 7,
            child: Row(
              children: [
                // Min flex 1 on both sides — Expanded(flex: 0) is invalid.
                Expanded(
                  flex: (fraction * 998).round() + 1,
                  child: ColoredBox(color: speechColor),
                ),
                Expanded(
                  flex: ((1 - fraction) * 998).round() + 1,
                  child: ColoredBox(color: silenceColor),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            swatch(speechColor),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                speechLabel,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 12),
            swatch(silenceColor),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                silenceLabel,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MeterPainter extends CustomPainter {
  _MeterPainter({
    required this.rms,
    required this.peakHold,
    required this.barColor,
    required this.trackColor,
    required this.holdColor,
  });

  final double rms;
  final double peakHold;
  final Color barColor;
  final Color trackColor;
  final Color holdColor;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, radius),
      Paint()..color = trackColor,
    );
    final barWidth = size.width * rms.clamp(0.0, 1.0);
    if (barWidth > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, barWidth, size.height),
          radius,
        ),
        Paint()..color = barColor,
      );
    }
    final holdX = size.width * peakHold.clamp(0.0, 1.0);
    if (holdX > 2) {
      canvas.drawLine(
        Offset(holdX, 0),
        Offset(holdX, size.height),
        Paint()
          ..color = holdColor
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_MeterPainter oldDelegate) =>
      oldDelegate.rms != rms ||
      oldDelegate.peakHold != peakHold ||
      oldDelegate.barColor != barColor;
}
