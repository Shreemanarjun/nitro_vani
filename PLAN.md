# NitroVani — Legal Dictation Platform
### Complete Project Plan & Architecture

> **Vision:** A cross-platform Flutter app for lawyers to dictate legal documents with on-device AI correction, word-audio sync, and self-learning — built on a reusable open-source native audio plugin.

---

## Table of Contents

1. [Plugin Architecture](#1-plugin-architecture)
2. [Package Structure](#2-package-structure)
3. [Shared Types — nitro_vani_types](#3-shared-types--nitro_vani_types)
4. [Audio Capture — nitro_vani_audio](#4-audio-capture--nitro_vani_audio)
5. [Core Engine — nitro_vani_core](#5-core-engine--nitro_vani_core)
6. [AI Stack](#6-ai-stack)
7. [Indian Pronunciation System](#7-indian-pronunciation-system)
8. [App Features — Phase Roadmap](#8-app-features--phase-roadmap)
9. [Cost Architecture](#9-cost-architecture)
10. [Data Flow](#10-data-flow)
11. [File Structure](#11-file-structure)
12. [Dependencies](#12-dependencies)
13. [Long-Term Vision](#13-long-term-vision)

---

## 1. Plugin Architecture

NitroVani is built as a **monorepo of 4 packages** connected by Nitro's JSI bridge. The key principle is: everything that can be shared across platforms lives in C++.

```
┌─────────────────────────────────────────────────────┐
│                 Flutter App (Dart)                  │
│         Riverpod · flutter_quill · Hive             │
└──────────────────┬──────────────────────────────────┘
                   │  Nitro JSI bridge (~1µs overhead)
       ┌───────────┴────────────┐
       │                        │
┌──────▼──────────┐    ┌────────▼────────────────────┐
│ nitro_vani_audio│    │      nitro_vani_core         │
│                 │    │                              │
│ Android:        │    │  NativeImpl.cpp (shared)     │
│  AudioRecord.kt │    │  AudioEngine.cpp             │
│  (~50 lines)    │──→ │  WhisperEngine.cpp           │
│                 │PCM │  DeterministicCorrector.cpp  │
│ iOS:            │    │  WordAligner.cpp             │
│  AVAudioEngine  │    │  AudioPlayer.cpp             │
│  .swift (~50ln) │    │  MelSpectrogram.cpp          │
│                 │    │  WavWriter.cpp               │
└─────────────────┘    └──────────────────────────────┘
       ↑                          ↑
       └──── nitro_vani_types ────┘
              PcmChunk
              WordToken
              AudioSegment
              CaseContext
```

### Why C++ for the core?

| Concern | Kotlin/Swift | C++ (nitro_vani_core) |
|---|---|---|
| Mel spectrogram | ~4 seconds | ~800ms (5× faster) |
| Pronunciation trie lookup | Platform channel overhead | Sub-microsecond |
| Model loading | Per-platform code | One `.gguf` loader, both platforms |
| iOS launch | Full rewrite | Add Swift audio wrapper (~50 lines) |
| Model swap | Two codebases to update | Replace `.gguf` file |

---

## 2. Package Structure

```
nitro_vani/                    ← umbrella (app devs import only this)
├── nitro_vani_types/          ← pure Dart + @HybridStruct/@HybridRecord
├── nitro_vani_audio/          ← platform audio capture + permissions
├── nitro_vani_core/           ← C++ audio intelligence pipeline
└── pubspec.yaml               ← re-exports all three
```

### Dependency Graph

```
nitro_vani_types    (no native deps — pure Dart + Nitro annotations)
       ↑                    ↑
nitro_vani_audio    nitro_vani_core
       ↑                    ↑
            nitro_vani       (umbrella)
                 ↑
             your app
```

**No circular dependencies. Single source of truth for every shared type.**

---

## 3. Shared Types — `nitro_vani_types`

All types that cross the Nitro bridge are defined here. Nitrogen generates the C++ structs from these Dart annotations automatically.

### Bridge types (cross the Nitro FFI)

```dart
// @HybridStruct — flat primitives only, zero-copy optimized

@HybridStruct(zeroCopy: ['pcm'])
class PcmChunk {
  final Uint8List pcm;           // raw 16-bit PCM — zero copy
  final int timestampMs;         // wall-clock ms
  final int sampleRate;          // always 16000
}

@HybridStruct(zeroCopy: [])
class WordToken {
  final String raw;              // what Whisper heard
  final String corrected;        // after DeterministicCorrector
  final int startMs;             // absolute session time
  final int endMs;
  final double confidence;       // 0.0 – 1.0
  final String segmentFile;      // .wav path containing this word
  final int offsetInSegmentMs;   // word position within segment file
}

@HybridStruct(zeroCopy: [])
class CaseContext {
  final String courtName;        // "Orissa High Court"
  final String caseNumber;       // "W.P.(C) 1234/2024"
  final String petitioner;       // hot word injected into Whisper
  final String respondent;       // hot word injected into Whisper
  final String practiceArea;     // "criminal"|"civil"|"revenue"|"family"
  final String region;           // "odisha" → selects pronunciation map
}

// @HybridRecord — supports List<T> (heap allocated)

@HybridRecord()
class AudioSegment {
  final String filePath;
  final int startMs;
  final int durationMs;
  final List<WordToken> words;   // all tokens in this segment
}
```

### Pure Dart types (never cross the bridge)

```dart
enum MicPermissionStatus {
  granted,
  denied,
  deniedForever,   // Android "Don't ask again" / iOS permanently denied
  restricted,      // iOS parental controls
  notDetermined,
}

class Correction {
  final String raw;          // what Whisper heard
  final String corrected;    // what the lawyer typed
  final String context;      // surrounding words
  final String region;       // "odisha"
  final String court;        // "Orissa HC"
  final DateTime timestamp;
  // stored in Hive — never sent across Nitro bridge
}
```

---

## 4. Audio Capture — `nitro_vani_audio`

**Owns the microphone completely.** No other part of the app touches permissions or audio capture.

### Nitro Spec

```dart
@NitroModule(
  lib: 'vani_audio',
  ios: NativeImpl.swift,       // AVAudioEngine
  android: NativeImpl.kotlin,  // AudioRecord
)
abstract class VaniAudioCapture extends HybridObject {

  // --- Permissions ---
  Future<MicPermissionStatus> checkPermission();
  Future<MicPermissionStatus> requestPermission();

  // Emits when user changes permission from Settings mid-session
  @NitroStream(backpressure: Backpressure.block)
  Stream<MicPermissionStatus> get permissionStream;

  // --- Capture ---
  Future<void> startCapture(int sampleRate);
  void stopCapture();
  void pauseCapture();
  void resumeCapture();

  // --- PCM out ---
  @NitroStream(backpressure: Backpressure.dropLatest)
  Stream<PcmChunk> get pcmStream;

  // --- State ---
  bool get isCapturing;
  MicPermissionStatus get currentPermissionStatus;
}
```

### Android Implementation (AudioRecord.kt) — ~50 lines

```kotlin
class AudioCaptureImpl : HybridVaniAudioCaptureSpec() {

    override suspend fun checkPermission(): MicPermissionStatus {
        return when {
            ContextCompat.checkSelfPermission(ctx, RECORD_AUDIO) == GRANTED
                -> MicPermissionStatus.GRANTED
            ActivityCompat.shouldShowRequestPermissionRationale(activity, RECORD_AUDIO)
                -> MicPermissionStatus.DENIED
            else -> MicPermissionStatus.NOT_DETERMINED
        }
    }

    override suspend fun requestPermission(): MicPermissionStatus {
        val result = permissionLauncher.launch(RECORD_AUDIO)
        return if (result) MicPermissionStatus.GRANTED
               else if (!shouldShowRationale(RECORD_AUDIO)) MicPermissionStatus.DENIED_FOREVER
               else MicPermissionStatus.DENIED
    }

    override suspend fun startCapture(sampleRate: Long) {
        audioRecord.startRecording()
        scope.launch(Dispatchers.IO) {
            val buf = ShortArray(CHUNK_SIZE)
            while (isActive) {
                audioRecord.read(buf, 0, CHUNK_SIZE)
                emit_pcmStream(PcmChunk(buf.toByteArray(),
                    SystemClock.elapsedRealtime(), sampleRate))
            }
        }
    }
}
```

### iOS Implementation — Dual iOS 16/17 support

```swift
// iOS 17+ — modern API
if #available(iOS 17.0, *) {
    let granted = await AVAudioApplication.requestRecordPermission()
} else {
    // iOS 16 — closure wrapped in continuation
    let granted = await withCheckedContinuation { continuation in
        AVAudioSession.sharedInstance().requestRecordPermission {
            continuation.resume(returning: $0)
        }
    }
}
```

**Deployment target: iOS 16.0+**

---

## 5. Core Engine — `nitro_vani_core`

**Entirely C++. Same binary on Android and iOS.** Nitrogen generates the bridge glue.

### Nitro Spec

```dart
@NitroModule(
  lib: 'vani_core',
  ios: NativeImpl.cpp,      // same C++ on both
  android: NativeImpl.cpp,  // same C++ on both
)
abstract class VaniCore extends HybridObject {

  Future<void> loadModel(String modelPath);  // whisper .gguf path

  // Accepts PCM from VaniAudioCapture
  void feedPcm(Uint8List pcm, int timestampMs);

  // Inject case metadata — used for hot words + pronunciation map selection
  void setCaseContext(CaseContext ctx);

  // Sync personal corrections from Hive into C++ trie
  void setPersonalCorrections(Map<String, String> corrections);

  // Live output streams
  @NitroStream(backpressure: Backpressure.block)
  Stream<WordToken> get wordStream;       // per word, live

  @NitroStream(backpressure: Backpressure.block)
  Stream<AudioSegment> get segmentStream; // per sentence, after VAD pause

  // Word tap → slice playback
  Future<void> playSlice(String filePath, int startMs, int durationMs);
  void stopPlayback();

  bool get isRecording;
  int get elapsedMs;
  double get currentConfidence;
}
```

### C++ Modules

| File | Responsibility |
|---|---|
| `AudioEngine.cpp` | PCM ring buffer, VAD energy detection, segment boundary detection |
| `WhisperEngine.cpp` | whisper.cpp integration, mel spectrogram, word timestamps |
| `DeterministicCorrector.cpp` | Pronunciation trie, phoneme rules, personal corrections |
| `WordAligner.cpp` | Edit-distance alignment of corrected words to original timestamps |
| `AudioPlayer.cpp` | WAV slice seek + playback (word tap UX) |
| `MelSpectrogram.cpp` | PCM → log-mel features (5× faster than Kotlin equivalent) |
| `WavWriter.cpp` | Auto-save segment clips with proper RIFF/WAV headers |

### whisper.cpp Integration

```cpp
// Hardware acceleration — selected automatically by whisper.cpp
whisper_context_params params = whisper_context_default_params();
params.use_gpu = true;
// → NNAPI on Android
// → Metal on iOS
// Same code path, platform-optimal execution

// Word timestamps — enabled per inference
wparams.token_timestamps = true;
wparams.max_len = 1;  // one token per segment for live streaming
```

---

## 6. AI Stack

### Layer 0 — Deterministic Corrector (C++, zero cost, ~1µs)

Runs on **every word token** before any AI is involved. Handles 60–70% of all errors.

```
Input word → Personal corrections (Hive, highest priority)
           → Static pronunciation trie (legal_indian_en.json)
           → Abbreviation expander (AIR, SCC, W.P., etc.)
           → Phoneme rules (Indian English systematic shifts)
           → Output corrected word
```

### Layer 1 — Gemini Nano on-device (free, ~200ms, offline)

Called only when Layer 0 confidence < 0.9. One sentence at a time.

```dart
// Tiny prompt — Nano has 4K token limit
final prompt = '''
Legal transcription. Fix errors only. Return corrected text only.
Court: ${ctx.courtName}. Parties: ${ctx.petitioner} vs ${ctx.respondent}.
Text: "$rawSegment"
''';
```

**Cost: ₹0. Works offline. Complete privacy.**

Requires: Pixel 6+, Samsung S23+, most 2023+ flagships (Gemini Nano pre-installed via AICore).

### Layer 2 — Gemini Flash-Lite API (conditional, ~₹0.14/session)

Called **once per session** after dictation ends. Full document post-processing.

```
Token cost per session:
  Input:  ~4,000 tokens = $0.00056
  Output: ~4,000 tokens = $0.00112
  Total:  ~$0.0017 = ₹0.14

50 lawyers × 20 sessions/month = $1.70/month total
```

### Decision Tree (per sentence segment)

```
Raw Whisper transcript
        ↓
Layer 0: DeterministicCorrector (C++, always)
        ↓
  confidence > 0.9?
   YES → emit WordTokens to editor
   NO  ↓
Layer 1: Gemini Nano on-device (free)
        ↓
  confidence > 0.8?
   YES → emit WordTokens
   NO  → flag word AMBER (low confidence)
        → queue for Layer 2

Session ends → batch all AMBER words
        ↓
Layer 2: Gemini Flash-Lite (one API call)
        ↓
Word timestamps remapped via WordAligner.cpp
        ↓
Final document
```

### Self-Learning (the training flywheel)

Every lawyer correction feeds back into Layer 0:

```dart
// On every editor correction:
CorrectionStore.save(Correction(
  raw: 'petishoner',       // what Whisper heard
  corrected: 'petitioner', // what lawyer typed
  audioClip: 'seg_001.wav',
  region: 'Odisha',
  court: 'Orissa HC',
));

// On next session:
VaniCore.instance.setPersonalCorrections(
  await CorrectionStore.getAll()  // synced into C++ trie
);
```

**Over 50+ sessions: Layer 0 handles 90%+ of that lawyer's errors. Layers 1 & 2 barely needed.**

---

## 7. Indian Pronunciation System

### The problem

Generic Whisper is trained predominantly on North American English. Indian English has systematic phoneme shifts that cause predictable, correctable errors.

### Static pronunciation map (ships in APK, ~50KB)

```
assets/
└── pronunciation_maps/
    ├── legal_latin.json       ← Latin legal terms (all regions)
    ├── odisha.json            ← Odia surnames + court names
    ├── bengal.json            ← Bengali names
    ├── tamil.json             ← Tamil names
    └── hindi_legal.json       ← Hindi legal terms
```

### Coverage — `legal_latin.json`

| Whisper hears | Correct | Category |
|---|---|---|
| "man day mus" / "man da mus" | mandamus | Latin legal |
| "sir she orari" / "ser shi o rari" | certiorari | Latin legal |
| "hay beas corpus" | habeas corpus | Latin legal |
| "rez judi kata" | res judicata | Latin legal |
| "ex par tee" | ex parte | Latin legal |
| "sub joo dis" | sub judice | Latin legal |
| "lo kus stan dee" | locus standi | Latin legal |
| "in jung shun" | injunction | Indian phoneme |
| "affi da wit" | affidavit | Indian phoneme |
| "petishoner" | petitioner | Retroflex shift |
| "provishions" | provisions | Retroflex shift |
| "aay eye are" | AIR | Citation |
| "es see see" | SCC | Citation |
| "doubleyoo pee" | W.P. | Citation |

### Coverage — `odisha.json`

Top 20 Odia surnames + Odisha court/district names:

```
Mohapatra, Behera, Sahu, Nayak, Patnaik, Mishra,
Panda, Pradhan, Dash, Rath, Sahoo, Swain,
Barik, Biswal, Mohanty, Tripathy, Kar, Das,
Panika, Routray

Orissa High Court, CJM Cuttack, JMFC Angul,
Banarpal, Dhenkanal, Sambalpur, Balasore,
Tahsildar, Tahasildar (both spellings)
```

### Region selection via CaseContext

```cpp
// When lawyer sets case context:
void setCaseContext(const HybridCaseContext& ctx) {
    // "odisha" → loads assets/pronunciation_maps/odisha.json into trie
    corrector.loadRegionMap(ctx.region);
    // Party names added as highest-priority hot words
    corrector.addHotWords({ctx.petitioner, ctx.respondent});
}
```

---

## 8. App Features — Phase Roadmap

### Phase 1 — v1.0 (Core, launch)

| Feature | Implementation |
|---|---|
| Live word-by-word dictation | Nitro → Whisper → WordToken stream |
| Word-audio sync | Every WordToken has `segmentFile` + `offsetInSegmentMs` |
| Tap word → play audio | `VaniCore.playSlice()` |
| Confidence highlighting | Amber = confidence < 0.7 |
| Segment auto-save | `WavWriter.cpp` + VAD boundary detection |
| AI autocorrect | 3-layer pipeline (Deterministic → Nano → Flash) |
| Personal correction learning | Hive store → synced to C++ trie each session |
| Case context injection | `CaseContext` → hot words + pronunciation map |
| Indian pronunciation map | Static JSON trie, bundled in APK |
| Document templates | Petition, affidavit, bail application, WP shells |
| Smart export | DOCX with court-standard formatting (margins, font, spacing) |
| Permission handling | Full flow: check → request → settings prompt |

### Phase 2 — v1.1 (Intelligence)

| Feature | Description |
|---|---|
| Voice commands | "New paragraph", "full stop", "delete last", "bold" |
| Auto punctuation | Legal-aware: commas in enumerations, colons after whereas |
| Citation formatter | "air 1954 sc 300" → `AIR 1954 SC 300` (all Indian formats) |
| Session summary | AI-generated billing note from dictation content |
| Billable time log | Auto-log session duration per matter |
| Matter organiser | Group documents, clips, corrections by case |
| Region profiles | Bengali, Tamil accent variants of pronunciation map |

### Phase 3 — v2.0 (Platform)

| Feature | Description |
|---|---|
| Odia/Hindi dictation | Sarvam Saaras API → English legal output |
| Speaker diarization | Multi-speaker sessions (client meetings, depositions) |
| Clause library | Save + insert standard paragraphs by voice |
| Correction telemetry | Anonymous upload (with consent) for model improvement |
| Custom fine-tuned model | IndicWhisper fine-tuned on aggregated legal corpus |
| Multi-device sync | Encrypted end-to-end, start on phone continue on tablet |
| Country expansion | Pakistan Urdu legal, Sri Lanka, Bangladesh |

---

## 9. Cost Architecture

### AI cost per session (target: ~₹0)

```
Layer 0 — DeterministicCorrector    ₹0.00   (C++, in-process)
Layer 1 — Gemini Nano on-device     ₹0.00   (on-device, no API)
Layer 2 — Gemini Flash-Lite         ₹0.14   (one call, session end only)

Average session cost: ₹0.00 – ₹0.14
After Layer 0 is mature (50+ sessions): essentially ₹0
```

### Suggested pricing

```
Free tier:     5 sessions/month, basic correction, no cloud AI
Pro:           ₹299/month — unlimited sessions, Layer 2, export, templates
Firm:          ₹999/month — up to 5 lawyers, shared matter library
```

**At ₹299/month with ~₹0.14/session cost and 20 sessions/month:**
AI cost = ₹2.80/lawyer/month. Margin > 99%.

---

## 10. Data Flow

```
Microphone
    ↓
AudioRecord (Android) / AVAudioEngine (iOS)      ← nitro_vani_audio
    ↓ PcmChunk (zero-copy via Nitro)
AudioEngine.cpp — ring buffer + VAD              ← nitro_vani_core
    ├─→ WavWriter.cpp — segment .wav auto-save
    └─→ MelSpectrogram.cpp — PCM → log-mel
              ↓
        WhisperEngine.cpp (whisper.cpp)
        [NNAPI on Android / Metal on iOS]
              ↓ raw WordTokens + timestamps
        DeterministicCorrector.cpp
        [pronunciation trie + phoneme rules]
              ↓ corrected WordTokens
        emit_wordStream() → Dart                 ← Nitro bridge
              ↓
    Riverpod wordStreamProvider
              ↓
        [confidence < 0.7?]
         YES → amber highlight → tap to hear
         NO  → display in editor

    VAD detects pause → flush segment
              ↓
        emit_segmentStream() → Dart
              ↓
    [Gemini Nano if needed]
              ↓
        WordAligner.cpp remaps timestamps
              ↓
    Session ends → Gemini Flash-Lite (one call)
              ↓
    Final document in flutter_quill editor
              ↓
    Export → DOCX (court-standard formatting)
```

---

## 11. File Structure

```
nitro_vani/
├── README.md
├── CHANGELOG.md
│
├── packages/
│   │
│   ├── nitro_vani_types/
│   │   ├── lib/
│   │   │   ├── src/
│   │   │   │   ├── bridge/
│   │   │   │   │   ├── pcm_chunk.native.dart
│   │   │   │   │   ├── word_token.native.dart
│   │   │   │   │   ├── audio_segment.native.dart
│   │   │   │   │   └── case_context.native.dart
│   │   │   │   └── dart/
│   │   │   │       ├── mic_permission_status.dart
│   │   │   │       └── correction.dart
│   │   │   └── nitro_vani_types.dart
│   │   └── pubspec.yaml
│   │
│   ├── nitro_vani_audio/
│   │   ├── lib/
│   │   │   └── src/
│   │   │       └── audio_capture.native.dart   ← Nitro spec
│   │   ├── android/
│   │   │   └── src/main/kotlin/
│   │   │       └── AudioCaptureImpl.kt          ← AudioRecord (~50 lines)
│   │   ├── ios/
│   │   │   └── NitroVaniAudioImpl.swift          ← AVAudioEngine (~50 lines)
│   │   ├── nitro_vani_audio.podspec
│   │   └── pubspec.yaml
│   │
│   ├── nitro_vani_core/
│   │   ├── lib/
│   │   │   └── src/
│   │   │       └── vani_core.native.dart        ← Nitro spec
│   │   ├── cpp/
│   │   │   ├── CMakeLists.txt
│   │   │   ├── HybridVaniCore.hpp
│   │   │   ├── HybridVaniCore.cpp
│   │   │   ├── AudioEngine.cpp
│   │   │   ├── AudioEngine.hpp
│   │   │   ├── WhisperEngine.cpp
│   │   │   ├── WhisperEngine.hpp
│   │   │   ├── DeterministicCorrector.cpp
│   │   │   ├── DeterministicCorrector.hpp
│   │   │   ├── WordAligner.cpp
│   │   │   ├── WordAligner.hpp
│   │   │   ├── AudioPlayer.cpp
│   │   │   ├── AudioPlayer.hpp
│   │   │   ├── MelSpectrogram.cpp
│   │   │   ├── MelSpectrogram.hpp
│   │   │   ├── WavWriter.cpp
│   │   │   └── WavWriter.hpp
│   │   ├── third_party/
│   │   │   └── whisper.cpp/                     ← git submodule
│   │   ├── nitro_vani_core.podspec
│   │   └── pubspec.yaml
│   │
│   └── nitro_vani/                              ← umbrella
│       ├── lib/
│       │   └── nitro_vani.dart                  ← re-exports all
│       └── pubspec.yaml
│
└── example/                                     ← LexVani app
    ├── lib/
    │   ├── main.dart
    │   ├── core/
    │   │   ├── models/
    │   │   ├── providers/
    │   │   │   ├── audio_provider.dart
    │   │   │   ├── session_provider.dart
    │   │   │   └── correction_provider.dart
    │   │   └── services/
    │   │       ├── ai_corrector.dart            ← Gemini Nano + Flash
    │   │       ├── correction_store.dart         ← Hive
    │   │       └── export_service.dart           ← DOCX
    │   └── features/
    │       ├── dictation/
    │       ├── editor/
    │       ├── corrections/
    │       └── documents/
    └── assets/
        ├── models/
        │   ├── ggml-whisper-base.bin            ← ~150MB
        │   └── ggml-indicwhisper.bin            ← ~150MB Indian English
        └── pronunciation_maps/
            ├── legal_latin.json
            ├── odisha.json
            ├── bengal.json
            ├── tamil.json
            └── hindi_legal.json
```

---

## 12. Dependencies

### Flutter (pubspec.yaml)

```yaml
dependencies:
  # Plugin
  nitro_vani: ^1.0.0

  # State
  flutter_riverpod: ^2.5.0
  riverpod_annotation: ^2.3.0

  # Storage
  hive_flutter: ^1.1.0
  hive: ^2.2.3

  # Editor
  flutter_quill: ^10.0.0

  # AI (cloud fallback)
  http: ^1.2.0                    # Gemini Flash API

  # Export
  docx_template: ^0.3.0           # DOCX generation

dev_dependencies:
  build_runner: ^2.4.0
  riverpod_generator: ^2.4.0
  hive_generator: ^2.0.0
```

### Native (nitro_vani_core — CMakeLists.txt)

```cmake
# whisper.cpp (git submodule)
add_subdirectory(third_party/whisper.cpp)

# Android: NNAPI delegate auto-selected by whisper.cpp
# iOS: Metal / Accelerate auto-selected by whisper.cpp
target_link_libraries(vani_core whisper)
```

### Nitro (all packages)

```yaml
dependencies:
  nitro: ^0.3.0

dev_dependencies:
  nitro_generator: ^0.3.0
  nitrogen_cli: ^0.3.0    # nitrogen generate / nitrogen link / nitrogen doctor
```

---

## 13. Long-Term Vision

### The flywheel

```
More lawyers use the app
        ↓
More corrections logged (anonymously, with consent)
        ↓
Richer pronunciation maps per region/court
        ↓
Better Layer 0 accuracy → fewer AI calls needed
        ↓
Lower cost → better pricing → more lawyers
```

### Model evolution

| Version | Model | What changed |
|---|---|---|
| v1.0 | `ggml-whisper-base.bin` | Generic, works everywhere |
| v1.1 | `ggml-indicwhisper.bin` | AI4Bharat Indian English fine-tune |
| v2.0 | `ggml-vani-legal-v1.bin` | Fine-tuned on your aggregated corrections corpus |
| v3.0 | `ggml-vani-odisha-v1.bin` | Region-specific model, distributed per profile |

### Geographic expansion

```
India (launch)
├── Odia region    → Orissa HC, revenue courts, Tahsildar
├── Bengali region → Calcutta HC
├── Tamil region   → Madras HC
└── Hindi region   → Allahabad HC, Delhi HC

South Asia (v3.0+)
├── Pakistan       → Urdu legal, PLD citations
├── Bangladesh     → Bangla legal
└── Sri Lanka      → Sinhala/Tamil legal
```

### Open source strategy

- `nitro_vani_types`, `nitro_vani_audio`, `nitro_vani_core` → **open source** (MIT)
- Pronunciation map assets → **open source** (community contributions)
- LexVani app + AI correction layer → **proprietary**

This builds developer trust, drives plugin adoption, and makes the pronunciation maps a community-maintained asset while protecting the monetisable product layer.

---

*NitroVani — built in Odisha, for lawyers everywhere.*