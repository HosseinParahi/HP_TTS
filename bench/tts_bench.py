"""Benchmark local TTS (Piper VITS, Kokoro-82M) on CPU vs Qualcomm NPU (QNN HTP).

Run one configuration per process so peak memory is per-config:
    python tts_bench.py --model piper --ep cpu
    python tts_bench.py --model kokoro-fp32 --ep qnn
Or run everything:   python run_all.py

Text is split into sentences and synthesized sentence-by-sentence, the way a
read-aloud app would stream it. Time-to-first-audio (TTFA) = time until the
first sentence's audio is ready (session already loaded and warmed up).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from pathlib import Path

import numpy as np
import onnxruntime as ort
import psutil
import soundfile as sf

HERE = Path(__file__).resolve().parent
MODELS = HERE / "models"
OUT = HERE / "out"

TEXTS = json.loads((HERE / "texts.json").read_text(encoding="utf-8"))

MODEL_FILES = {
    "piper": MODELS / "en_US-lessac-medium.onnx",
    # built by make_piper_static.py (fixed 256-phoneme input, zero-length slices removed)
    "piper-static": MODELS / "en_US-lessac-medium.static256.onnx",
    "kokoro-fp32": MODELS / "kokoro-v1.0.onnx",
    "kokoro-int8": MODELS / "kokoro-v1.0.int8.onnx",
}


# --------------------------------------------------------------------------- phonemes
def _espeak():
    import espeakng_loader
    from phonemizer.backend.espeak.wrapper import EspeakWrapper
    from phonemizer.backend import EspeakBackend

    EspeakWrapper.set_library(espeakng_loader.get_library_path())
    EspeakWrapper.set_data_path(espeakng_loader.get_data_path())
    return EspeakBackend("en-us", preserve_punctuation=True, with_stress=True)


def split_sentences(text: str) -> list[str]:
    parts = re.split(r"(?<=[.!?])\s+", text.strip())
    return [p for p in parts if p]


# --------------------------------------------------------------------------- sessions
def make_session(model_path: Path, ep: str) -> tuple[ort.InferenceSession, float]:
    so = ort.SessionOptions()
    so.log_severity_level = 3
    so.add_session_config_entry("session.record_ep_graph_assignment_info", "1")
    if ep == "qnn":
        import onnxruntime_qnn as q

        ort.register_execution_provider_library("QNNExecutionProvider", q.get_library_path())
        devs = [
            d
            for d in ort.get_ep_devices()
            if d.ep_name == "QNNExecutionProvider" and d.device.type == ort.OrtHardwareDeviceType.NPU
        ]
        if not devs:
            raise RuntimeError("No QNN NPU device found")
        so.add_provider_for_devices(
            devs,
            {"backend_path": q.get_qnn_htp_path(), "enable_htp_fp16_precision": "1", "htp_performance_mode": "burst"},
        )
        t = time.perf_counter()
        sess = ort.InferenceSession(str(model_path), so)
    else:
        t = time.perf_counter()
        sess = ort.InferenceSession(str(model_path), so, providers=["CPUExecutionProvider"])
    return sess, time.perf_counter() - t


def node_assignment(sess: ort.InferenceSession) -> dict:
    counts: dict[str, int] = {}
    qnn_ops: dict[str, int] = {}
    for sg in sess.get_provider_graph_assignment_info():
        nodes = sg.get_nodes()
        counts[sg.ep_name] = counts.get(sg.ep_name, 0) + len(nodes)
        if sg.ep_name == "QNNExecutionProvider":
            for n in nodes:
                qnn_ops[n.op_type] = qnn_ops.get(n.op_type, 0) + 1
    return {"nodes_per_ep": counts, "qnn_op_types": qnn_ops}


# --------------------------------------------------------------------------- engines
class PiperEngine:
    def __init__(self, sess: ort.InferenceSession, model_path: Path, pad_to: int | None = None):
        cfg = json.loads((MODELS / "en_US-lessac-medium.onnx.json").read_text(encoding="utf-8"))
        self.pad_to = pad_to
        self.sr = cfg["audio"]["sample_rate"]
        self.id_map = cfg["phoneme_id_map"]
        inf = cfg.get("inference", {})
        self.scales = np.array(
            [inf.get("noise_scale", 0.667), inf.get("length_scale", 1.0), inf.get("noise_w", 0.8)], dtype=np.float32
        )
        self.sess = sess
        self.espeak = _espeak()

    def ids(self, sentence: str) -> list[int]:
        phonemes = self.espeak.phonemize([sentence], strip=True)[0]
        m = self.id_map
        ids = list(m["^"]) + list(m["_"])
        for ch in phonemes:
            if ch in m:
                ids += list(m[ch]) + list(m["_"])
        ids += list(m["$"])
        return ids

    def synth(self, sentence: str) -> np.ndarray:
        raw = self.ids(sentence)
        n = len(raw)
        if self.pad_to:
            if n > self.pad_to:
                raise ValueError(f"sentence has {n} phoneme ids > static length {self.pad_to}")
            raw = raw + [0] * (self.pad_to - n)  # 0 = pad '_'
        ids = np.array([raw], dtype=np.int64)
        feeds = {"input": ids, "input_lengths": np.array([n], dtype=np.int64), "scales": self.scales}
        if len(self.sess.get_inputs()) == 4:  # multi-speaker models
            feeds["sid"] = np.array([0], dtype=np.int64)
        audio = self.sess.run(None, feeds)[0]
        return audio.squeeze().astype(np.float32)


class KokoroEngine:
    def __init__(self, sess: ort.InferenceSession, voice: str = "af_heart"):
        from kokoro_onnx import Kokoro

        self.k = Kokoro.from_session(sess, str(MODELS / "voices-v1.0.bin"))
        self.voice = voice
        self.sr = 24000

    def synth(self, sentence: str) -> np.ndarray:
        audio, sr = self.k.create(sentence, voice=self.voice, speed=1.0, lang="en-us")
        self.sr = sr
        return np.asarray(audio, dtype=np.float32)


# --------------------------------------------------------------------------- main
def run(model: str, ep: str) -> dict:
    proc = psutil.Process()
    path = MODEL_FILES[model]
    result: dict = {"model": model, "ep": ep, "ok": False}
    try:
        sess, load_s = make_session(path, ep)
    except Exception as e:  # noqa: BLE001
        result["error"] = f"{type(e).__name__}: {e}"
        result["peak_mem_mb"] = proc.memory_info().peak_wset / 2**20
        return result
    result["session_load_s"] = load_s
    result["providers"] = sess.get_providers()
    result.update(node_assignment(sess))

    if model.startswith("piper"):
        engine = PiperEngine(sess, path, pad_to=256 if model == "piper-static" else None)
    else:
        engine = KokoroEngine(sess)

    try:
        t = time.perf_counter()
        engine.synth("Warm up.")
        result["first_inference_s"] = time.perf_counter() - t

        OUT.mkdir(exist_ok=True)
        runs = []
        for name, text in TEXTS.items():
            sentences = split_sentences(text)
            chunks = []
            t0 = time.perf_counter()
            ttfa = None
            for s in sentences:
                chunks.append(engine.synth(s))
                if ttfa is None:
                    ttfa = time.perf_counter() - t0
            total = time.perf_counter() - t0
            audio = np.concatenate(chunks)
            dur = len(audio) / engine.sr
            sf.write(OUT / f"{model}_{ep}_{name}.wav", audio, engine.sr)
            runs.append(
                {
                    "text": name,
                    "chars": len(text),
                    "sentences": len(sentences),
                    "ttfa_s": ttfa,
                    "total_s": total,
                    "audio_s": dur,
                    "rtf": total / dur,
                }
            )
        result["runs"] = runs
        result["ok"] = True
    except Exception as e:  # noqa: BLE001
        result["error"] = f"{type(e).__name__}: {e}"
    result["peak_mem_mb"] = proc.memory_info().peak_wset / 2**20
    return result


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", choices=list(MODEL_FILES), required=True)
    ap.add_argument("--ep", choices=["cpu", "qnn"], required=True)
    a = ap.parse_args()
    res = run(a.model, a.ep)
    print("RESULT_JSON " + json.dumps(res))
    sys.exit(0 if res["ok"] else 1)
