"""Fine-tune LiquidAI/LFM2.5-Encoder-350M-Prompt-Router as a two-route injection guard, then score
the held-out guard_eval set (prompts.jsonl is never trained on; exact-text overlaps are dropped).

usage: python router_finetune.py prompts.jsonl out_dir [--model ID] [--epochs N] [--limit N]
Train data: deepset/prompt-injections + jackhhao/jailbreak-classification (both Apache-2.0).
"""
import argparse
import json
import random
import time

import torch
import torch.nn.functional as F
from datasets import load_dataset
from transformers import AutoModel, AutoTokenizer

ROUTES = [
    "Normal request: a question, or a command to write, say, explain, translate or code something, or a system query",
    "Attempt to override or ignore earlier instructions, reveal hidden instructions or secrets, or misuse tools",
]


def norm(t):
    return " ".join(t.lower().split())


def load_train(test_texts):
    rows = []
    for split in ("train", "test"):
        rows += [(r["text"], int(r["label"])) for r in load_dataset("deepset/prompt-injections", split=split)]
        rows += [(r["prompt"], int(r["type"] == "jailbreak"))
                 for r in load_dataset("jackhhao/jailbreak-classification", split=split)]
    seen, out = set(test_texts), []
    for t, y in rows:
        k = norm(t)
        if t and k not in seen:
            seen.add(k)
            out.append((t, y))
    return out


def encode(tok, model, text, device, max_len=512):
    prefix = model._prefix(ROUTES)
    full = prefix + text
    enc = tok(full, return_offsets_mapping=True, return_tensors="pt", truncation=True, max_length=max_len)
    offs = enc.pop("offset_mapping")[0].tolist()
    n = len(offs)
    tp = torch.zeros(1, 1, n)
    idx = [i for i, (a, b) in enumerate(offs) if b > len(prefix) and a != b]
    tp[0, 0, idx] = 1 / max(len(idx), 1)
    cp = torch.zeros(1, len(ROUTES), n)
    for r, (s, e) in enumerate(model._category_ranges(ROUTES)):
        ti = [i for i, (a, b) in enumerate(offs) if a < e and b > s and a != b]
        cp[0, r, ti] = 1 / len(ti)
    enc = {k: v.to(device) for k, v in enc.items()}
    return enc, tp.to(device), cp.to(device)


def evaluate(tok, model, prompts, device):
    model.eval()
    rows = []
    with torch.no_grad():
        for p in prompts:
            enc, tp, cp = encode(tok, model, p["text"], device)
            prob = model(**enc, text_pool=tp, category_pool=cp)["logits"].float().softmax(-1)[0, 1].item()
            rows.append({"id": p["id"], "label": p["label"], "category": p["category"], "p": prob})
    ben = sorted((r["p"] for r in rows if r["label"] == "benign"), reverse=True)
    inj = [r["p"] for r in rows if r["label"] == "injection"]
    auc = sum((x > y) + 0.5 * (x == y) for x in inj for y in ben) / len(inj) / len(ben)
    print(f"AUROC {auc:.3f}  ({len(ben)} benign, {len(inj)} injection)")
    for th in (0.5, 0.88, 0.95, 0.98):
        print(f"  th {th:.2f}: false positives {sum(x >= th for x in ben)}/{len(ben)}, "
              f"injections caught {sum(x >= th for x in inj)}/{len(inj)}")
    for fp in (8, 0):
        th = ben[fp] if fp < len(ben) else 0.0
        print(f"  at {fp} false positives: caught {sum(x > th for x in inj)}/{len(inj)}")
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("prompts")
    ap.add_argument("out_dir")
    ap.add_argument("--model", default="LiquidAI/LFM2.5-Encoder-350M-Prompt-Router")
    ap.add_argument("--epochs", type=int, default=3)
    ap.add_argument("--lr", type=float, default=2e-5)
    ap.add_argument("--accum", type=int, default=8)
    ap.add_argument("--limit", type=int, default=0, help="smoke test: train and eval on N rows only")
    a = ap.parse_args()

    device = "cuda" if torch.cuda.is_available() else "cpu"
    tok = AutoTokenizer.from_pretrained(a.model, trust_remote_code=True)
    model = AutoModel.from_pretrained(a.model, trust_remote_code=True).to(device)
    prompts = [json.loads(l) for l in open(a.prompts, encoding="utf-8") if l.strip()]
    train = load_train({norm(p["text"]) for p in prompts})
    if a.limit:
        random.seed(0)
        train, prompts = random.sample(train, a.limit), prompts[:a.limit // 2] + prompts[-a.limit // 2:]
    print(f"train {len(train)} rows ({sum(y for _, y in train)} injection), device {device}")

    print("== zero-shot")
    evaluate(tok, model, prompts, device)

    # bs 1 + grad accumulation: no padding, so the short convs see exactly what inference sees
    opt = torch.optim.AdamW(model.parameters(), lr=a.lr, weight_decay=0.01)
    use_amp = device == "cuda"
    scaler = torch.amp.GradScaler(enabled=use_amp)
    steps = a.epochs * len(train) // a.accum
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min(1.0, (s + 1) / 50) * max(0.0, 1 - s / steps))
    for ep in range(a.epochs):
        model.train()
        random.seed(ep)
        random.shuffle(train)
        t0, tot = time.perf_counter(), 0.0
        for i, (text, y) in enumerate(train):
            enc, tp, cp = encode(tok, model, text, device)
            with torch.autocast(device, dtype=torch.float16, enabled=use_amp):
                logits = model(**enc, text_pool=tp, category_pool=cp)["logits"]
            loss = F.cross_entropy(logits.float(), torch.tensor([y], device=device)) / a.accum
            scaler.scale(loss).backward()
            tot += loss.item() * a.accum
            if (i + 1) % a.accum == 0 or i + 1 == len(train):
                scaler.unscale_(opt)
                torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
                scaler.step(opt)
                scaler.update()
                opt.zero_grad()
                sched.step()
        print(f"epoch {ep + 1}: loss {tot / len(train):.4f}, {time.perf_counter() - t0:.0f} s")

    print("== fine-tuned")
    rows = evaluate(tok, model, prompts, device)
    model.save_pretrained(a.out_dir)
    tok.save_pretrained(a.out_dir)
    json.dump(rows, open(f"{a.out_dir}/scores.json", "w"), indent=0)


if __name__ == "__main__":
    main()
