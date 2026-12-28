#!/usr/bin/env python3
"""Rank local e5 chunks for one question."""
import argparse
import json
import os
import sys

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

MAX_TOKENS = 512


def mean_pool(last_hidden, attention_mask):
    mask = attention_mask[..., None].astype(np.float32)
    summed = (last_hidden * mask).sum(axis=1)
    counts = np.clip(mask.sum(axis=1), 1e-9, None)
    return summed / counts


def find_onnx(model_dir):
    for name in ("model_O4.onnx", "model.onnx"):
        path = os.path.join(model_dir, name)
        if os.path.isfile(path):
            return path
    found = sorted(
        os.path.join(model_dir, name)
        for name in os.listdir(model_dir)
        if name.endswith(".onnx")
    )
    if not found:
        raise SystemExit("onnx model is missing")
    return found[0]


def embed_query(session, tokenizer, text):
    encoded = tokenizer.encode(f"query: {text}")
    ids = np.array([encoded.ids[:MAX_TOKENS]], dtype=np.int64)
    mask = np.array([encoded.attention_mask[:MAX_TOKENS]], dtype=np.int64)
    inputs = {"input_ids": ids, "attention_mask": mask}
    if "token_type_ids" in {item.name for item in session.get_inputs()}:
        inputs["token_type_ids"] = np.zeros_like(ids)
    outputs = session.run(None, inputs)
    vector = mean_pool(outputs[0], mask)[0]
    norm = np.linalg.norm(vector)
    return vector / norm if norm else vector


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dir", required=True)
    parser.add_argument("--projects", default="")
    parser.add_argument("--limit", type=int, default=12)
    parser.add_argument("--dim", type=int, required=True)
    args = parser.parse_args()
    question = sys.stdin.read().strip()
    if not question:
        json.dump([], sys.stdout)
        return

    model_dir = os.path.join(args.dir, "model", "onnx")
    chunks_path = os.path.join(args.dir, "chunks.jsonl")
    vectors_path = os.path.join(args.dir, "vectors.f32")
    allowed = {int(item) for item in args.projects.split(",") if item.strip()}

    chunks = []
    with open(chunks_path, encoding="utf-8") as handle:
        for line in handle:
            chunks.append(json.loads(line))
    vectors = np.fromfile(vectors_path, dtype=np.float32)
    if vectors.size != len(chunks) * args.dim:
        raise SystemExit("vector size mismatch")
    vectors = vectors.reshape(len(chunks), args.dim)

    tokenizer = Tokenizer.from_file(os.path.join(model_dir, "tokenizer.json"))
    session = ort.InferenceSession(
        find_onnx(model_dir),
        providers=["CPUExecutionProvider"],
    )
    query = embed_query(session, tokenizer, question).astype(np.float32)
    if query.shape[0] != args.dim:
        raise SystemExit(f"dim {query.shape[0]}")
    scores = vectors @ query

    best = {}
    for index, chunk in enumerate(chunks):
        project_id = int(chunk.get("project_id") or 0)
        if allowed and project_id not in allowed:
            continue
        key = (chunk["type"], int(chunk["id"]))
        score = float(scores[index])
        current = best.get(key)
        if current is None or score > current:
            best[key] = score

    ranked = sorted(best.items(), key=lambda item: (-item[1], item[0][0], item[0][1]))
    result = [{"type": key[0], "id": key[1], "score": score} for key, score in ranked[: args.limit]]
    json.dump(result, sys.stdout)


if __name__ == "__main__":
    main()
