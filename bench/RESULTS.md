# Local TTS benchmark: CPU vs Qualcomm NPU (Snapdragon X)

Run on 2026-11-30.

## System

| | |
|---|---|
| Machine | ASUS Zenbook A14 UX3407QA |
| CPU | Snapdragon X X1-26-100, Qualcomm Oryon, 8 cores |
| RAM | 16 GB |
| OS | Windows 11 Home, build 26300.10075 (26H2), ARM64 |
| NPU | Qualcomm Hexagon NPU, driver 30.0.220.3000 (Device Manager → ComputeAccelerator) |
| Python | 3.12 ARM64 native |
| Runtime | onnxruntime 1.32.0 + onnxruntime-qnn 2.8.0 (plugin EP, QNN SDK 2.41, `QnnHtp.dll`) |

`onnxruntime-qnn` 2.x is a **plugin execution provider**. It does not show up in
`get_available_providers()`. You have to register it with
`ort.register_execution_provider_library("QNNExecutionProvider", onnxruntime_qnn.get_library_path())`,
then pick the NPU device from `ort.get_ep_devices()` with `SessionOptions.add_provider_for_devices(...)`
and the options `backend_path=QnnHtp.dll`, `enable_htp_fp16_precision=1`, `htp_performance_mode=burst`.
To see which nodes ran on the NPU and which fell back to the CPU, I set
`session.record_ep_graph_assignment_info=1` and read `get_provider_graph_assignment_info()`.

## Method

- The bench turns text into phonemes with espeak-ng (`espeakng-loader` + `phonemizer`). Piper's own
  `espeakbridge` extension doesn't build on win-arm64, so Piper's phoneme IDs are mapped from the voice's
  `phoneme_id_map`.
- Text is split into sentences and synthesized one sentence at a time, the way a read-aloud app would stream it.
- **TTFA** (time to first audio) is how long the first sentence takes, measured after the session is loaded
  and one warm-up run. **RTF** (real-time factor) is synthesis time divided by audio duration; lower is
  better, and below 1 means faster than real time.
- **Peak MB** is the process peak working set. Each model/backend combination runs in its own process.
- Texts are in `texts.json`: short is 1 sentence, paragraph is 4 sentences (about 20 s of audio), long is
  3 paragraphs and 12 sentences (about 65 s of audio).
- Models:
  - Piper `en_US-lessac-medium`, 22.05 kHz, from Hugging Face `rhasspy/piper-voices`.
  - Kokoro-82M v1.0, voice `af_heart`, 24 kHz, fp32 and int8. Downloaded from the `kokoro-onnx` GitHub
    release `model-files-v1.0`.
- `piper-static` is Piper with a fixed 256-phoneme input and 24 zero-length `Slice` ops removed (see below).
  It's built by `make_piper_static.py`.

## Results

| Model | Backend | Nodes NPU / CPU | Session load s | Text | TTFA s | Total s | Audio s | RTF | Peak MB |
|---|---|---|---|---|---|---|---|---|---|
| piper | CPU | 0 / 2681 | 0.39 | short | 0.086 | 0.09 | 2.7 | 0.032 | 329 |
| piper | CPU | 0 / 2681 | 0.39 | paragraph | 0.124 | 0.58 | 20.3 | 0.029 | 329 |
| piper | CPU | 0 / 2681 | 0.39 | long | 0.128 | 2.06 | 63.4 | 0.033 | 329 |
| piper | NPU | **failed to compile** (see errors) | | | | | | | 343 |
| piper-static | CPU | 0 / 1928 | 0.45 | short | 0.117 | 0.12 | 2.6 | 0.045 | 332 |
| piper-static | CPU | 0 / 1928 | 0.45 | paragraph | 0.153 | 0.66 | 20.1 | 0.033 | 332 |
| piper-static | CPU | 0 / 1928 | 0.45 | long | 0.126 | 1.87 | 63.2 | 0.030 | 332 |
| piper-static | NPU+CPU | 989 / 958 | 4.00 | short | 0.074 | 0.07 | 2.6 | 0.028 | 608 |
| piper-static | NPU+CPU | 989 / 958 | 4.00 | paragraph | 0.107 | 0.55 | 19.9 | 0.027 | 608 |
| piper-static | NPU+CPU | 989 / 958 | 4.00 | long | 0.113 | 1.74 | 63.0 | 0.028 | 608 |
| kokoro fp32 | CPU | 0 / 2256 | 0.61 | short | 0.760 | 0.76 | 2.7 | 0.285 | 802 |
| kokoro fp32 | CPU | 0 / 2256 | 0.61 | paragraph | 1.318 | 5.92 | 21.7 | 0.273 | 802 |
| kokoro fp32 | CPU | 0 / 2256 | 0.61 | long | 1.246 | 17.76 | 67.3 | 0.264 | 802 |
| kokoro fp32 | NPU+CPU | 586 / 1692 | 3.34 | short | 0.805 | 0.80 | 2.7 | 0.302 | 995 |
| kokoro fp32 | NPU+CPU | 586 / 1692 | 3.34 | paragraph | 1.274 | 5.73 | 21.7 | 0.264 | 995 |
| kokoro fp32 | NPU+CPU | 586 / 1692 | 3.34 | long | 1.303 | 18.30 | 67.3 | 0.272 | 995 |
| kokoro int8 | CPU | 0 / 3396 | 0.43 | short | 0.669 | 0.67 | 2.6 | 0.253 | 513 |
| kokoro int8 | CPU | 0 / 3396 | 0.43 | paragraph | 1.096 | 4.89 | 21.7 | 0.225 | 513 |
| kokoro int8 | CPU | 0 / 3396 | 0.43 | long | 1.115 | 15.43 | 67.4 | 0.229 | 513 |
| kokoro int8 | NPU+CPU | 1288 / 2130 | 4.67 | short | 0.694 | 0.69 | 2.6 | 0.262 | 952 |
| kokoro int8 | NPU+CPU | 1288 / 2130 | 4.67 | paragraph | 1.121 | 4.66 | 21.7 | 0.215 | 952 |
| kokoro int8 | NPU+CPU | 1288 / 2130 | 4.67 | long | 0.993 | 14.02 | 67.3 | 0.208 | 952 |

Raw numbers are in `out/results.json`, and the WAVs are in `out/<model>_<backend>_<text>.wav`. Both are
gitignored. The output audio was checked: no NaNs, and NPU and CPU outputs have matching length and loudness.

### Did QNN actually run on the NPU?

The QNN HTP backend loaded and ran on the NPU in every successful QNN session. But **no model ran fully on
the NPU**. Every one was split into many small NPU pieces with CPU fallback in between. The `piper-static`
graph, for example, ended up as about 990 partitions.

- **Piper (static):** the NPU took the text encoder, the duration predictor and some convolutions
  (69 Conv, 24 MatMul). The HiFi-GAN decoder's length depends on the predicted durations, so its shapes
  aren't known ahead of time. Most of its 60 Conv/ConvTranspose nodes therefore fell back to CPU.
- **Kokoro fp32:** the NPU took only the ALBERT text encoder (73 Gemm, plus layernorm and slicing ops).
  The prosody LSTMs and the iSTFTNet decoder, which are most of the compute, stayed on CPU.
- **Kokoro int8:** same split. The NPU even accepted the encoder's dynamic-quant `MatMulInteger` ops, but the
  decoder stayed on CPU.

### Errors

Piper as published, on QNN, failed while the session was being created:

```
EPFail: [ONNXRuntimeError] : 11 : EP_FAIL : QNN HTP's StridedSlice rejects a zero-sized output dimension, and this Slice's output cannot be safely elided (its only consumer must be Concat, and it must not be a graph output).
```

Fixing the input shape alone (free-dimension overrides) and turning off graph optimizations both gave the same
error. The zero-length slices are shape math in the stochastic duration predictor
(`/dp/flows.{3,5,7}/Slice_*`). Removing them from their `Concat` inputs (`make_piper_static.py`) let the
model compile.

There's also harmless noise on stderr from every QNN session: `DSP_INFO UNSUPPORTED_KEY: 49/50/51` and a
warning that `EPContext encryption config unavailable`.

## Recommendation

**The NPU gives no meaningful benefit for this read-aloud use case. Step 2 should use CPUExecutionProvider.**

- NPU vs CPU speed is within run-to-run noise: Piper 1.74 s vs 1.87 s, Kokoro int8 14.0 s vs 15.4 s on the
  long text. The NPU costs **+3 to 4 s of session load** (graph compile) and **+190 to 440 MB of RAM**.
  To get a real NPU win you would have to re-export the models, splitting out the vocoder and running it on
  fixed-size frame chunks, and probably QDQ-quantize them. That's a project in its own right and isn't needed
  for performance.
- **Piper lessac-medium on CPU** is extremely fast: about 33× real time (RTF about 0.03), about 0.1 s to the
  first audio, about 330 MB of RAM. It's the best fit for snappy, low-power read-aloud.
- **Kokoro int8 on CPU** sounds noticeably more natural and still runs about 4.4× real time (RTF about 0.23).
  But the first audio takes about 0.7 to 1.1 s, and it uses about 510 MB. The int8 model is faster and smaller
  than fp32 at about the same quality. Use int8 over fp32.
- **Suggested for step 2:** default to Kokoro int8 on CPU for quality, synthesizing sentence by sentence and
  generating the next sentence while the current one plays, which hides the latency. Offer Piper as a
  "fast / low power" voice. Keep QNN out of the first version. Listen to the `out/*.wav` files to confirm the
  quality preference.

## Reproduce

```powershell
py -3.12-arm64 -m venv bench\.venv
bench\.venv\Scripts\python.exe -m pip install -r bench\requirements.txt
# download the models into bench\models (URLs above), then:
bench\.venv\Scripts\python.exe bench\make_piper_static.py bench\models\en_US-lessac-medium.onnx 256
bench\.venv\Scripts\python.exe bench\run_all.py
```
