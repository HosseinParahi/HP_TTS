"""Benchmark Kokoro-82M and Piper on an Apple Silicon Mac: ONNX Runtime CPU vs the Core ML
execution provider (Neural Engine / GPU).

One configuration per process, so peak memory is per configuration:
    .venv/bin/python mac_bench.py --model kokoro-int8 --ep cpu
    .venv/bin/python mac_bench.py --all          # every combination, writes results.json

Text is split into sentences and synthesized one at a time, the way the app streams it.
TTFA = time until the first sentence's audio is ready (session loaded, one warm-up run).
RTF = synthesis time / audio duration (lower is better).
"""
from __future__ import annotations

import argparse
import json
import re
import resource
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import onnxruntime as ort
import soundfile as sf

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
MODELS = ROOT / "models"
OUT = HERE / "out"
TEXTS = json.loads((ROOT / "shared" / "texts.json").read_text(encoding="utf-8"))

MODEL_FILES = {
    "piper": MODELS / "en_US-lessac-medium.onnx",
    "kokoro-int8": MODELS / "kokoro-v1.0.int8.onnx",
    "kokoro-fp32": MODELS / "kokoro-v1.0.onnx",
}
# Core ML EP variants: (model format, compute units)
EPS = {
    "cpu": None,
    "coreml-ane": ("MLProgram", "CPUAndNeuralEngine"),
    "coreml-gpu": ("MLProgram", "CPUAndGPU"),
    "coreml-all": ("MLProgram", "ALL"),
    "coreml-nn-ane": ("NeuralNetwork", "CPUAndNeuralEngine"),
}


def espeak_backend():
    import espeakng_loader
    from phonemizer.backend import EspeakBackend
    from phonemizer.backend.espeak.wrapper import EspeakWrapper

    EspeakWrapper.set_library(espeakng_loader.get_library_path())
    EspeakWrapper.set_data_path(espeakng_loader.get_data_path())
    return EspeakBackend("en-us", preserve_punctuation=True, with_stress=True)


def split_sentences(text: str) -> list[str]:
    return [p for p in re.split(r"(?<=[.!?])\s+", text.strip()) if p]


def make_session(path: Path, ep: str):
    so = ort.SessionOptions()
    so.log_severity_level = 3
    so.add_session_config_entry("session.record_ep_graph_assignment_info", "1")
    if EPS[ep] is None:
        providers = ["CPUExecutionProvider"]
    else:
        fmt, units = EPS[ep]
        providers = [
            ("CoreMLExecutionProvider", {
                "ModelFormat": fmt,
                "MLComputeUnits": units,
                "RequireStaticInputShapes": "0",
                "EnableOnSubgraphs": "0",
            }),
            "CPUExecutionProvider",
        ]
    t = time.perf_counter()
    sess = ort.InferenceSession(str(path), so, providers=providers)
    return sess, time.perf_counter() - t


def node_counts(sess) -> dict:
    counts: dict[str, int] = {}
    try:
        for sg in sess.get_provider_graph_assignment_info():
            counts[sg.ep_name] = counts.get(sg.ep_name, 0) + len(sg.get_nodes())
    except Exception as e:  # noqa: BLE001
        counts["error"] = str(e)[:200]
    return counts


class Piper:
    def __init__(self, sess):
        cfg = json.loads((MODELS / "en_US-lessac-medium.onnx.json").read_text(encoding="utf-8"))
        self.sr = cfg["audio"]["sample_rate"]
        self.m = cfg["phoneme_id_map"]
        inf = cfg.get("inference", {})
        self.scales = np.array([inf.get("noise_scale", 0.667), inf.get("length_scale", 1.0),
                                inf.get("noise_w", 0.8)], dtype=np.float32)
        self.sess = sess
        self.espeak = espeak_backend()

    def synth(self, s: str) -> np.ndarray:
        ph = self.espeak.phonemize([s], strip=True)[0]
        m = self.m
        ids = list(m["^"]) + list(m["_"])
        for ch in ph:
            if ch in m:
                ids += list(m[ch]) + list(m["_"])
        ids += list(m["$"])
        feeds = {"input": np.array([ids], dtype=np.int64),
                 "input_lengths": np.array([len(ids)], dtype=np.int64), "scales": self.scales}
        return self.sess.run(None, feeds)[0].squeeze().astype(np.float32)


class Kokoro:
    def __init__(self, sess):
        from kokoro_onnx import Kokoro as K

        self.k = K.from_session(sess, str(MODELS / "voices-v1.0.bin"))
        self.sr = 24000

    def synth(self, s: str) -> np.ndarray:
        audio, self.sr = self.k.create(s, voice="af_heart", speed=1.0, lang="en-us")
        return np.asarray(audio, dtype=np.float32)


def run(model: str, ep: str) -> dict:
    r: dict = {"model": model, "ep": ep, "ok": False}
    try:
        sess, r["session_load_s"] = make_session(MODEL_FILES[model], ep)
        r["nodes_per_ep"] = node_counts(sess)
        eng = Piper(sess) if model == "piper" else Kokoro(sess)
        t = time.perf_counter()
        eng.synth("Warm up.")
        r["first_inference_s"] = time.perf_counter() - t
        OUT.mkdir(exist_ok=True)
        runs = []
        for name, text in TEXTS.items():
            sents = split_sentences(text)
            chunks, ttfa = [], None
            t0 = time.perf_counter()
            for s in sents:
                chunks.append(eng.synth(s))
                if ttfa is None:
                    ttfa = time.perf_counter() - t0
            total = time.perf_counter() - t0
            audio = np.concatenate(chunks)
            dur = len(audio) / eng.sr
            sf.write(OUT / f"{model}_{ep}_{name}.wav", audio, eng.sr)
            runs.append({"text": name, "sentences": len(sents), "ttfa_s": ttfa, "total_s": total,
                         "audio_s": dur, "rtf": total / dur})
        r["runs"] = runs
        r["ok"] = True
    except Exception as e:  # noqa: BLE001
        r["error"] = f"{type(e).__name__}: {e}"[:600]
    r["peak_mem_mb"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20  # bytes on macOS
    return r


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", choices=MODEL_FILES)
    ap.add_argument("--ep", choices=EPS)
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--models", default=",".join(MODEL_FILES))
    ap.add_argument("--eps", default=",".join(EPS))
    a = ap.parse_args()
    if not a.all:
        print(json.dumps(run(a.model, a.ep)))
        return
    results = []
    for m in a.models.split(","):
        for ep in a.eps.split(","):
            print(f"== {m} / {ep}", file=sys.stderr, flush=True)
            try:
                p = subprocess.run([sys.executable, __file__, "--model", m, "--ep", ep],
                                   capture_output=True, text=True, timeout=1800)
                line = (p.stdout.strip().splitlines() or ["{}"])[-1]
                res = json.loads(line)
            except Exception as e:  # noqa: BLE001
                res = {"model": m, "ep": ep, "ok": False, "error": f"{type(e).__name__}: {e}"[:600]}
            results.append(res)
            print(json.dumps(res), file=sys.stderr, flush=True)
    (HERE / "results.json").write_text(json.dumps(results, indent=1), encoding="utf-8")


if __name__ == "__main__":
    main()
