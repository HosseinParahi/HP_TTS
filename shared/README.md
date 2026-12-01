# shared/

Data every platform uses. **This folder is the source of truth.** If a platform needs a copy, copy it
from here; don't edit the copy.

| File | What it is |
|---|---|
| `models.json` | Voice model URLs, sizes and SHA-256s, plus the espeak-ng wheel for each OS/arch. Fetch scripts read it. Models themselves are never committed. |
| `texts.json` | Standard test texts (short / paragraph / long) for benchmarks and self-tests. |
| `kokoro/kokoro_vocab.json` | Kokoro phoneme → token-id vocabulary (from kokoro-onnx). Embedded into the Windows app. |
| `kokoro/kokoro_reference.json` | Parity reference: 10 sentences with the phonemes/tokens Python kokoro-onnx produces. Every port must match it exactly. |
| `kokoro/make_reference.py` | Regenerates the reference (run with the `bench/.venv` Python). |
| `kokoro/voices.txt` | The voice ids inside `voices-v1.0.bin` (default `af_heart`). |
