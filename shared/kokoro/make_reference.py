"""Dump reference phonemes/tokens from the Python stack (kokoro-onnx + phonemizer)
so ports can be checked for parity:  bench\.venv\Scripts\python shared/kokoro/make_reference.py
"""
import json, sys
from pathlib import Path
from kokoro_onnx.tokenizer import Tokenizer
from kokoro_onnx.config import DEFAULT_VOCAB

here = Path(__file__).resolve().parent
sentences = [
    "The quick brown fox jumps over the lazy dog.",
    "Hello, world! How are you today?",
    "Reading aloud is one of the oldest ways people have shared stories and ideas.",
    "It costs $3.50, about 20% less than last year's price.",
    "Dr. Smith arrived at 10:30 a.m.; nobody expected him.",
    "Wait... what? \"Really,\" she said (quietly).",
    "Modern speech synthesis runs entirely on your own computer, so nothing you read is sent to the cloud.",
    "Laptops built on Arm processors now include a dedicated neural processing unit.",
    "I can't believe it's already 2026!",
    "Email me at the address on file — or don't.",
]
tok = Tokenizer(vocab=DEFAULT_VOCAB)
out = []
for s in sentences:
    ph = tok.phonemize(s, "en-us")
    ph = " ".join(ph.split())
    out.append({"text": s, "phonemes": ph, "tokens": tok.tokenize(ph)})
(here / "kokoro_reference.json").write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
(here / "kokoro_vocab.json").write_text(json.dumps(DEFAULT_VOCAB, ensure_ascii=False), encoding="utf-8")
print(len(out), "sentences")
