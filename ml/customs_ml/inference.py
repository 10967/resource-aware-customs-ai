"""Offline inference only. Load trusted packages once, outside request processing."""
import hashlib
import json
import math
import re
from datetime import date
from pathlib import Path

import joblib
import numpy as np
import pandas as pd
from scipy.special import softmax

ROOT = Path(__file__).resolve().parents[1]
A_FIELDS = ("Date", "Office ID", "Import Type", "Import Use", "Payment Type",
            "Mode of Transport", "HS6 Code", "Country of Departure", "Country of Origin",
            "Tax Rate", "Tax Type", "Country of Origin Indicator", "Net Mass", "Item Price")


def verify(profile):
    """Use a trusted manifest. Hash matching is an integrity check, not authentication."""
    manifest = json.loads((ROOT/"deployment_manifest.json").read_text(encoding="utf8"))
    entry = manifest["profiles"][profile]
    for name in entry["files"]:
        with (ROOT/name).open("rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != manifest["files"][name]["sha256"]:
                raise ValueError(f"Integrity mismatch: {name}")
    return ROOT/entry["artifact"]


def load_model(profile):
    path = verify(profile)
    if path.suffix == ".joblib":
        return joblib.load(path)
    from .commodity import TemperaturePipeline
    selected = ROOT/"artifacts/commodity/distilbert/selected"
    decision = json.loads((selected/"decision.json").read_text())
    engine = TextEngine(path, selected)
    return dict(calibrated_pipeline=TemperaturePipeline(engine, decision["temperature"]),
                model_version=profile+"-hs4-v1", **decision)


class TextEngine:
    """Local inference with the exact frozen tokenizer and CPU batching policy."""
    def __init__(self, path, selected):
        from tokenizers import Tokenizer
        self.classes_ = np.array(json.loads((selected/"labels.json").read_text()))
        cfg = json.loads((selected/"config.json").read_text())
        if cfg["label2id"] != {k:i for i,k in enumerate(self.classes_)} or len(self.classes_) != 197:
            raise ValueError("Unexpected HS4 mapping")
        self.tok = Tokenizer.from_file(str(selected/"tokenizer.json"))
        self.tok.no_padding()
        self.tok.enable_truncation(max_length=128)
        if path.suffix == ".onnx":
            import onnxruntime as ort
            opts = ort.SessionOptions()
            opts.intra_op_num_threads = opts.inter_op_num_threads = 1
            opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
            opts.enable_cpu_mem_arena = False
            session = ort.InferenceSession(str(path), opts, providers=["CPUExecutionProvider"])
            self.forward = lambda inputs: session.run(["logits"], inputs)[0]
        else:
            import torch
            from transformers import DistilBertForSequenceClassification
            torch.set_num_threads(1)
            model = DistilBertForSequenceClassification.from_pretrained(
                selected, local_files_only=True, use_safetensors=True, attn_implementation="eager").eval()

            @torch.inference_mode()
            def forward(inputs):
                return model(**{k:torch.from_numpy(v) for k,v in inputs.items()}).logits.numpy()
            self.forward = forward

    def predict_proba(self, texts):
        ids = [e.ids for e in self.tok.encode_batch(list(texts))]
        order = sorted(range(len(ids)), key=lambda i:len(ids[i]))
        result = np.empty((len(ids),len(self.classes_)),dtype=np.float32)
        for start in range(0,len(ids),8):
            ix = order[start:start+8]
            width = (max(len(ids[i]) for i in ix)+7)//8*8
            a = np.zeros((len(ix),width),dtype=np.int64)
            for j,i in enumerate(ix):
                a[j,:len(ids[i])] = ids[i]
            result[ix] = self.forward({"input_ids":a, "attention_mask":(a!=0).astype(np.int64)})
        return softmax(result.astype(float),axis=1)


def score_fraud(package, payload):
    """Strict single-row adapter for the saved fraud pipeline."""
    from .fraud import predict
    row = {k:payload.get(k) for k in A_FIELDS}
    for key, value in row.items():
        if key == "Date":
            if not isinstance(value,str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
                raise ValueError("Date must use YYYY-MM-DD")
            date.fromisoformat(value)
        elif key == "HS6 Code":
            if not isinstance(value,str) or not re.fullmatch(r"[0-9]{6}", value):
                raise ValueError("HS6 Code must be a six-digit string")
            row[key] = int(value)
        elif key in A_FIELDS[1:6]:
            if type(value) is not int:
                raise ValueError(f"Integer required for {key}")
        elif key in ("Net Mass","Item Price","Tax Rate"):
            if type(value) not in (int,float) or not math.isfinite(value):
                raise ValueError(f"Finite number required for {key}")
        elif not isinstance(value,str) or not value.strip():
            raise ValueError(f"Non-empty string required for {key}")
    scores, decisions = predict(package,pd.DataFrame([row]))
    return dict(score=float(scores[0]), decision=int(decisions[0]), threshold=float(package["threshold"]))


def score_valuation(model, payload):
    from .valuation import predict_one
    return predict_one(model,payload)


def classify_hs4(package, description, declared_hs, top_k=5):
    from .commodity import predict_one
    return predict_one(package,description,declared_hs,top_k)

