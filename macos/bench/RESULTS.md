# Local TTS benchmark on Apple silicon: ONNX Runtime CPU vs Core ML

Run on 2026-12-01 on HP's Mac mini.

| | |
|---|---|
| Machine | Mac mini, Apple M4 (4 performance + 6 efficiency cores), 24 GB |
| OS | macOS 27.3 |
| Runtime | onnxruntime 1.32.0 (Python wheel for the provider matrix; the NuGet osx-arm64 build in the app) |
| Models | Kokoro-82M v1.0 int8 and fp32 (`af_heart`, 24 kHz), Piper `en_US-lessac-medium` (22.05 kHz), from [shared/models.json](../../shared/models.json) |
| Texts | [shared/texts.json](../../shared/texts.json): short (1 sentence), paragraph (4 sentences, ~21 s of audio), long (12 sentences, ~65 s) |

Method: same as [bench/RESULTS.md](../../bench/RESULTS.md). Text is split into sentences and synthesized
one at a time. TTFA is the time to the first sentence's audio after the session is loaded and warmed
up. RTF is synthesis time divided by audio length (lower is better). One process per configuration.
`mac_bench.py --all` reproduces the Python table; `readaloud-cli bench` the Swift one.

## Python, ONNX Runtime execution providers

| Model | Provider | Nodes Core ML / CPU | Load s | TTFA short s | TTFA paragraph s | RTF long | Peak MB |
|---|---|---|---|---|---|---|---|
| Piper | CPU | 0 / 2681 | 0.11 | 0.054 | 0.093 | **0.021** | 369 |
| Piper | Core ML (MLProgram: ANE, GPU or ALL) | | | **fails to load** (`narrowing_error`) | | | |
| Piper | Core ML (NeuralNetwork, ANE) | | | **crashed** the process | | | |
| Kokoro int8 | CPU | 0 / 3396 | 0.25 | 0.422 | 0.662 | **0.138** | 632 |
| Kokoro int8 | Core ML (MLProgram: ANE, GPU or ALL) | 1738 / 1658 | 6.6–7.1 | **fails at run time** | | | |
| Kokoro int8 | Core ML (NeuralNetwork, ANE) | 1304 / 2092 | 2.22 | 0.484 | 0.763 | 0.149 | 1442 |
| Kokoro fp32 | CPU | 0 / 2256 | 0.55 | 0.762 | 1.232 | 0.239 | 984 |
| Kokoro fp32 | Core ML (MLProgram: ANE, GPU or ALL) | 1363 / 893 | 3.3–3.8 | **fails at run time** | | | |
| Kokoro fp32 | Core ML (NeuralNetwork, ANE) | 1038 / 1218 | 2.36 | 0.821 | 1.200 | 0.243 | 1659 |

The MLProgram failures are the Core ML EP rejecting a zero-length dynamic tensor inside Kokoro's
iSTFT vocoder (`_decoder_generator_istft_stft_Slice_2_output_0 ... has zero elements. This is not
supported by the CoreML EP`). Where Core ML does run (the older NeuralNetwork format), only about half
the graph goes to it, it is slightly *slower* than the CPU, takes 2+ s longer to load and uses more than
twice the memory. Same conclusion as the Snapdragon NPU: the vocoder's output length depends on the
input, so accelerators get only the encoder.

## Swift app path (readaloud-cli, ONNX Runtime C API, CPU)

| Voice | Intra-op threads | TTFA short s | TTFA paragraph s | RTF paragraph | RTF long | Peak MB |
|---|---|---|---|---|---|---|
| Kokoro int8 | default (10) | 0.33 | 0.54 | 0.108 | 0.106 | 558 |
| Kokoro int8 | 2 | | 0.65 | 0.131 | 0.131 | |
| Kokoro int8 | **4 (= performance cores, app default)** | | **0.48** | **0.099** | **0.099** | |
| Kokoro int8 | 6 | | 0.51 | 0.109 | 0.110 | |
| Piper | default | 0.052 | 0.083 | 0.020 | 0.021 | 332 |

The Swift path is faster than Python (no NumPy/phonemizer overhead): Kokoro runs about **10× faster
than real time** and Piper about **50×**. Using only the performance cores is about 7% faster than
letting ONNX Runtime spread onto the efficiency cores.

In the packaged app, measured end to end from `speak()` to the first buffer handed to `AVAudioEngine`
(including sentence splitting and phonemization): Kokoro **0.39 s**, Piper **0.12 s**.

## Not measured

- **MLX (Metal GPU) Kokoro via `mlx-audio`:** its English G2P (`misaki[en]`) needs spaCy, which does not
  build on Python 3.14, the only Python on the Mac. Worth a look only if Kokoro on the CPU ever feels
  slow; at RTF 0.1 it doesn't.

## Decision

The app uses ONNX Runtime on the **CPU**, with one thread per performance core. The `--backend coreml`
switch stays in `readaloud-cli` for re-testing with future ONNX Runtime releases; the app doesn't offer it.
