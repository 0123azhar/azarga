#!/bin/bash
# Fetch the embedding model for semantic search and convert it to Core ML. Usage: studio/app/embed_model.sh [--force]  (one-off; build_app.sh then bundles the result into the app)
# Output: $GAME_STUDIO_HOME/models/embed/{model.mlmodelc, vocab.txt, info.json}. The model is never stored in git.
set -euo pipefail
MODEL="BAAI/bge-small-en-v1.5"                       # MIT licence, 384 dimensions, 512 tokens
REV="5c38ec7c405ec4b44b94cc5a9bb96e735b38267a"       # pinned revision; change it together with ID below
ID="bge-small-en-v1.5@5c38ec7"                       # stored with every vector; a new ID re-embeds the corpus
OUT="${GAME_STUDIO_HOME:-$HOME/.game-studio}/models/embed"
if [ -f "$OUT/info.json" ] && grep -q "\"$ID\"" "$OUT/info.json" && [ "${1:-}" != "--force" ]; then echo "OK: $ID already in $OUT"; exit 0; fi
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
python3 -m venv "$WORK/venv" >/dev/null
"$WORK/venv/bin/pip" install -q --disable-pip-version-check "torch==2.5.1" "transformers==4.46.3" "coremltools==8.3.0" "numpy<2" > "$WORK/pip.log" 2>&1 \
  || { tail -5 "$WORK/pip.log"; echo "FAIL: could not install the conversion tools"; exit 1; }
TOKENIZERS_PARALLELISM=false HF_HOME="$WORK/hf" MODEL="$MODEL" REV="$REV" ID="$ID" WORK="$WORK" "$WORK/venv/bin/python" - > "$WORK/convert.log" 2>&1 <<'PY' || { tail -15 "$WORK/convert.log"; echo "FAIL: conversion"; exit 1; }
import json, os
import numpy as np, torch, coremltools as ct
from transformers import AutoModel, AutoTokenizer
name, rev, work = os.environ["MODEL"], os.environ["REV"], os.environ["WORK"]
tok = AutoTokenizer.from_pretrained(name, revision=rev)
model = AutoModel.from_pretrained(name, revision=rev, torchscript=True).eval()

class Sentence(torch.nn.Module):          # CLS pooling + L2 normalisation, so the app gets a unit vector
    def __init__(self, m): super().__init__(); self.m = m
    def forward(self, input_ids, attention_mask):
        return torch.nn.functional.normalize(self.m(input_ids=input_ids, attention_mask=attention_mask)[0][:, 0], dim=-1)

wrapped = Sentence(model).eval()
ex = tok("a short example sentence", return_tensors="pt", padding="max_length", max_length=64)
traced = torch.jit.trace(wrapped, (ex["input_ids"], ex["attention_mask"]))
seq = ct.RangeDim(1, 512, default=64)
ml = ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS14, compute_precision=ct.precision.FLOAT16,
                inputs=[ct.TensorType("input_ids", shape=(1, seq), dtype=np.int32), ct.TensorType("attention_mask", shape=(1, seq), dtype=np.int32)],
                outputs=[ct.TensorType("embedding")])
ml.save(f"{work}/model.mlpackage")
# Parity check against the original model, and reference token ids for the Swift tokenizer.
texts = ["How do I save the player's progress?", "func loadGame(_ slot: Int) throws -> SaveData { // naïve café"]
check = []
for t in texts:
    e = tok(t, return_tensors="pt")
    ref = wrapped(e["input_ids"], e["attention_mask"])[0].detach().numpy()
    got = ml.predict({"input_ids": e["input_ids"].numpy().astype(np.int32), "attention_mask": e["attention_mask"].numpy().astype(np.int32)})["embedding"][0]
    cos = float(np.dot(ref, got))
    assert cos > 0.999, f"Core ML output differs from the original model (cosine {cos})"
    check.append({"text": t, "ids": e["input_ids"][0].tolist(), "head": [round(float(x), 4) for x in got[:4]]})
tok.save_vocabulary(work)                    # writes vocab.txt
json.dump({"id": os.environ["ID"], "model": name, "revision": rev, "dim": int(got.shape[0]), "max_tokens": 512, "lowercase": True,
           "query_prefix": "Represent this sentence for searching relevant passages: ", "check": check}, open(f"{work}/info.json", "w"), indent=1)
PY
xcrun coremlcompiler compile "$WORK/model.mlpackage" "$WORK" > "$WORK/compile.log" 2>&1 || { tail -5 "$WORK/compile.log"; echo "FAIL: coremlcompiler"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
mv "$WORK/model.mlmodelc" "$WORK/vocab.txt" "$WORK/info.json" "$OUT/"
echo "OK: $ID in $OUT ($(du -sh "$OUT" | cut -f1))"
