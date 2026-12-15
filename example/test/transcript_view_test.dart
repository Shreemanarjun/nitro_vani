import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nitro_vani/nitro_vani.dart';
import 'package:nitro_vani_example/theme.dart';
import 'package:nitro_vani_example/widgets/transcript_view.dart';

TranscriptSegment _seg(
  String text, {
  int startMs = 0,
  int endMs = 1000,
  bool isFinal = true,
  double confidence = 0.92,
  int inferenceMs = 45,
}) {
  return TranscriptSegment(
    text: text,
    startMs: startMs,
    endMs: endMs,
    confidence: confidence,
    isFinal: isFinal,
    inferenceMs: inferenceMs,
  );
}

ThemeData _testTheme() =>
    ThemeData.dark().copyWith(extensions: const [VaniTokens.dark]);

void main() {
  testWidgets('TranscriptView renders empty, final, and partial segments', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: _testTheme(),
        home: const Scaffold(
          body: TranscriptView(
            segments: [],
            partial: null,
            totalInferenceMs: 0,
          ),
        ),
      ),
    );

    expect(
      find.text('Listening — speak to see transcribed chunks…'),
      findsOneWidget,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: _testTheme(),
        home: Scaffold(
          body: TranscriptView(
            segments: [
              _seg('First finalized utterance', startMs: 0, endMs: 1200),
            ],
            partial: _seg(
              'Still speaking',
              startMs: 1200,
              endMs: 1900,
              isFinal: false,
            ),
            totalInferenceMs: 45,
          ),
        ),
      ),
    );

    expect(find.text('First finalized utterance'), findsOneWidget);
    expect(find.text('Still speaking'), findsOneWidget);
  });

  testWidgets('TranscriptView preserves manual scrollback away from bottom', (
    tester,
  ) async {
    final segments = List<TranscriptSegment>.generate(
      18,
      (i) => _seg(
        'Segment line number $i with enough text to overflow viewport',
        startMs: i * 1000,
        endMs: (i + 1) * 1000,
      ),
    );

    Widget buildWith({TranscriptSegment? partial}) => MaterialApp(
      theme: _testTheme(),
      home: Scaffold(
        body: TranscriptView(
          segments: segments,
          partial: partial,
          totalInferenceMs: 400,
          compact: true,
        ),
      ),
    );

    await tester.pumpWidget(buildWith());
    await tester.pump();
    final scrollableFinder = find
        .descendant(of: find.byType(ListView), matching: find.byType(Scrollable))
        .first;
    final scrollableState = tester.state<ScrollableState>(scrollableFinder);
    final position = scrollableState.position;

    // Ensure list overflows its 240px compact viewport so scrollback applies.
    expect(position.maxScrollExtent, greaterThan(200));

    // Jump partway down (still >= 120px from bottom), then push a partial
    // update; smart autoscroll must preserve the user's scrollback offset.
    position.jumpTo(40);
    await tester.pumpWidget(
      buildWith(
        partial: _seg('New partial token', startMs: 18000, isFinal: false),
      ),
    );
    await tester.pump();
    expect(position.pixels, 40);
  });

  testWidgets('TranscriptView keeps following bottom on tall incoming content', (
    tester,
  ) async {
    final segments = List<TranscriptSegment>.generate(
      12,
      (i) => _seg(
        'Initial segment $i with text',
        startMs: i * 1000,
        endMs: (i + 1) * 1000,
      ),
    );

    Widget buildWith({
      required List<TranscriptSegment> list,
      TranscriptSegment? partial,
    }) => MaterialApp(
      theme: _testTheme(),
      home: Scaffold(
        body: TranscriptView(
          segments: list,
          partial: partial,
          totalInferenceMs: 400,
          compact: true,
        ),
      ),
    );

    await tester.pumpWidget(buildWith(list: segments));
    await tester.pump();
    final scrollableFinder = find
        .descendant(of: find.byType(ListView), matching: find.byType(Scrollable))
        .first;
    final position = tester.state<ScrollableState>(scrollableFinder).position;
    expect(position.maxScrollExtent, greaterThan(100));

    // Move to the current bottom before a tall update arrives (> 120px tall).
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();

    await tester.pumpWidget(
      buildWith(
        list: [
          ...segments,
          _seg(
            List.filled(25, 'tall multiline segment word').join(' '),
            startMs: 12000,
            endMs: 14000,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(position.pixels, closeTo(position.maxScrollExtent, 1.0));
  });
}
