"""Prefill and decode measured separately on the Tier-2 chat lane (CPU path), same prompts and settings each
time: kaos_generate with temperature 0 and the prompt cache off, then the node's own timers from /health
(prefill_ms / prefill_tokens; last_ms includes prefill, so decode = last_tokens / (last_ms - prefill_ms)).

usage: python -I tools/prefill_decode_bench.py <node-ip> [--decode 128] [--runs 2]
"""
import argparse
import json
import urllib.request

PARA = ("A homelab is a small collection of computers, storage and network gear that people run at home to "
        "learn, test and host their own services, such as media servers, backups, home automation and local AI. ")


def mcp(ip, name, args):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                       "params": {"name": name, "arguments": args}}).encode()
    req = urllib.request.Request(f"http://{ip}:8080/mcp", body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=900) as r:
        return json.loads(r.read())


def tier2(ip):
    with urllib.request.urlopen(f"http://{ip}:8080/health", timeout=30) as r:
        return json.loads(r.read())["tier2"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ip")
    ap.add_argument("--decode", type=int, default=128)
    ap.add_argument("--runs", type=int, default=2)
    a = ap.parse_args()
    print(f"{'prompt':>8} {'prefill tok':>11} {'prefill ms':>10} {'prefill tok/s':>13} {'decode tok':>10} {'decode tok/s':>12}")
    for reps in (0, 2, 12, 25):
        prompt = (PARA * reps) + "Explain what a homelab is in two sentences."
        best = None
        for _ in range(a.runs):
            mcp(ip=a.ip, name="kaos_generate", args={"model": "tier2", "prompt": prompt, "max_tokens": a.decode,
                                                     "temperature": 0, "prompt_cache": False})
            t = tier2(a.ip)
            dec_ms = max(t["last_ms"] - t["prefill_ms"], 1e-3)
            row = (t["prefill_tokens"], t["prefill_ms"], t["prefill_tokens"] * 1000 / max(t["prefill_ms"], 1e-3),
                   t["last_tokens"], t["last_tokens"] * 1000 / dec_ms)
            if best is None or row[4] > best[4]:
                best = row
        print(f"{len(prompt):>7}c {best[0]:>11} {best[1]:>10.0f} {best[2]:>13.1f} {best[3]:>10} {best[4]:>12.1f}")


if __name__ == "__main__":
    main()
