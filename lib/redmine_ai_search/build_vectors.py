#!/usr/bin/env python3
"""Build local e5 vectors from corpus.jsonl."""
import argparse
import json
import os

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

CHUNK = 400
OVERLAP = 80
BATCH = 8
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


def chunks_for(text):
    text = " ".join((text or "").split())
    if not text:
        return [" "]
    if len(text) <= CHUNK:
        return [text]
    parts = []
    start = 0
    while start < len(text):
        parts.append(text[start : start + CHUNK])
        if start + CHUNK >= len(text):
            break
        start += CHUNK - OVERLAP
    return parts


def encode_batch(tokenizer, texts):
    encoded = [tokenizer.encode(f"passage: {text}") for text in texts]
    ids = [item.ids[:MAX_TOKENS] for item in encoded]
    masks = [item.attention_mask[:MAX_TOKENS] for item in encoded]
    width = max(len(item) for item in ids)
    id_arr = np.zeros((len(ids), width), dtype=np.int64)
    mask_arr = np.zeros((len(ids), width), dtype=np.int64)
    for index, (row_ids, row_mask) in enumerate(zip(ids, masks)):
        id_arr[index, : len(row_ids)] = row_ids
        mask_arr[index, : len(row_mask)] = row_mask
    return id_arr, mask_arr


def embed_batch(session, tokenizer, texts):
    ids, mask = encode_batch(tokenizer, texts)
    inputs = {"input_ids": ids, "attention_mask": mask}
    if "token_type_ids" in {item.name for item in session.get_inputs()}:
        inputs["token_type_ids"] = np.zeros_like(ids)
    outputs = session.run(None, inputs)
    vectors = mean_pool(outputs[0], mask)
    norms = np.linalg.norm(vectors, axis=1, keepdims=True)
    norms = np.clip(norms, 1e-9, None)
    return (vectors / norms).astype(np.float32)


def write_chunks(corpus_path, chunks_path):
    count = 0
    with open(corpus_path, encoding="utf-8") as source, open(chunks_path, "w", encoding="utf-8") as out:
        for line in source:
            record = json.loads(line)
            for index, piece in enumerate(chunks_for(record.get("text"))):
                out.write(json.dumps({
                    "type": record["type"],
                    "id": record["id"],
                    "project_id": record["project_id"],
                    "title": record.get("title"),
                    "chunk_index": index,
                    "text": piece
                }, ensure_ascii=False) + "\n")
                count += 1
    return count


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dir", required=True)
    parser.add_argument("--model", default="multilingual-e5-small")
    parser.add_argument("--dim", type=int, default=384)
    parser.add_argument("--chunks-only", action="store_true")
    args = parser.parse_args()
    model_dir = os.path.join(args.dir, "model", "onnx")
    corpus_path = os.path.join(args.dir, "corpus.jsonl")
    chunks_path = os.path.join(args.dir, "chunks.jsonl")
    vectors_path = os.path.join(args.dir, "vectors.f32")
    index_path = os.path.join(args.dir, "index.json")

    chunk_count = write_chunks(corpus_path, chunks_path)
    if args.chunks_only:
        print(f"chunked={chunk_count}", flush=True)
        return

    tokenizer = Tokenizer.from_file(os.path.join(model_dir, "tokenizer.json"))
    session = ort.InferenceSession(
        find_onnx(model_dir),
        providers=["CPUExecutionProvider"],
    )

    written = 0
    batch = []
    with open(chunks_path, encoding="utf-8") as handle, open(vectors_path, "wb") as out:
        for line in handle:
            batch.append(json.loads(line)["text"])
            if len(batch) < BATCH:
                continue
            vectors = embed_batch(session, tokenizer, batch)
            if vectors.shape[1] != args.dim:
                raise SystemExit(f"dim {vectors.shape[1]}")
            out.write(vectors.tobytes())
            written += len(batch)
            batch = []
            if written % 80 == 0:
                print(f"built={written}/{chunk_count}", flush=True)
        if batch:
            vectors = embed_batch(session, tokenizer, batch)
            if vectors.shape[1] != args.dim:
                raise SystemExit(f"dim {vectors.shape[1]}")
            out.write(vectors.tobytes())
            written += len(batch)

    with open(index_path, "w", encoding="utf-8") as handle:
        json.dump({"model": args.model, "dim": args.dim, "chunks": written}, handle)
    print(f"finished chunks={written}", flush=True)


if __name__ == "__main__":
    main()
