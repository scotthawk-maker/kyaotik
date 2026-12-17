"""Check a Kyaotik node against the LM Studio REST API (v1, LM Studio 0.4+) and the OpenAI-compatible routes
that LM Studio clients and Open WebUI use. Field lists follow lmstudio.ai/docs/developer/rest (2026-12).

usage: python -I tools/lmstudio_check.py <node-ip> [--chat-model reese] [--embed-model <key>]
Prints one PASS/FAIL line per check. Read-only except for one load/unload of the embedding model.
"""
import argparse
import json
import urllib.error
import urllib.request

RESULTS = []


def call(ip, method, path, body=None, timeout=300):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(f"http://{ip}:8080{path}", data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, raw[:200]


def check(name, ok, detail=""):
    ok = bool(ok)
    RESULTS.append(ok)
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  -- {detail}" if detail and not ok else ""))


def missing(obj, keys):
    return [k for k in keys if not isinstance(obj, dict) or k not in obj]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ip")
    ap.add_argument("--chat-model", default="reese")
    ap.add_argument("--embed-model", default=None)
    a = ap.parse_args()

    # --- LM Studio v1: GET /api/v1/models
    st, d = call(a.ip, "GET", "/api/v1/models")
    models = d.get("models", []) if isinstance(d, dict) else []
    check("v1 models: 200 + models[]", st == 200 and isinstance(models, list) and len(models) > 0, f"status {st}")
    need = ["type", "publisher", "key", "display_name", "quantization", "size_bytes", "loaded_instances",
            "max_context_length", "format"]
    bad = {m.get("key", "?"): missing(m, need) for m in models if missing(m, need)}
    check("v1 models: every model has the documented fields", not bad, json.dumps(bad)[:300])
    types = sorted({m.get("type") for m in models})
    check("v1 models: type is llm | embedding | decision", set(types) <= {"llm", "embedding", "decision"}, str(types))
    q_bad = [m.get("key") for m in models if missing(m.get("quantization"), ["name", "bits_per_weight"])]
    check("v1 models: quantization {name, bits_per_weight}", not q_bad, str(q_bad)[:200])
    li_bad = [m.get("key") for m in models for li in m.get("loaded_instances", [])
              if missing(li, ["id", "config"]) or missing(li.get("config"), ["context_length"])]
    check("v1 models: loaded_instances[] {id, config.context_length}", not li_bad, str(li_bad)[:200])

    # --- LM Studio v1: load / unload (embedding model: does not disturb the chat lane)
    # only a model typed "embedding" (never the "decision" guard model, which other lanes depend on)
    emb = a.embed_model or next((m["key"] for m in models if m.get("type") == "embedding"), None)
    if emb:
        st, d = call(a.ip, "POST", "/api/v1/models/load", {"model": emb})
        check("v1 load: 200 + {type, instance_id, load_time_seconds, status=loaded}",
              st == 200 and not missing(d, ["type", "instance_id", "load_time_seconds", "status"])
              and d.get("status") == "loaded", f"status {st} {str(d)[:200]}")
        check("v1 load: type is embedding for an embedding model", isinstance(d, dict) and d.get("type") == "embedding",
              str(d.get("type") if isinstance(d, dict) else d))
        st, d = call(a.ip, "POST", "/api/v1/models/unload", {"instance_id": emb})
        check("v1 unload: 200", st == 200, f"status {st} {str(d)[:200]}")
    else:
        check("v1 load/unload: an embedding model to test with", False, "none found")

    # --- LM Studio v1: POST /api/v1/chat {model, input}
    st, d = call(a.ip, "POST", "/api/v1/chat", {"model": a.chat_model, "input": "Say hello in one short sentence.",
                                                "max_output_tokens": 40})
    check("v1 chat: 200", st == 200, f"status {st} {str(d)[:200]}")
    out = d.get("output") if isinstance(d, dict) else None
    # a thinking model can spend the whole budget reasoning: then the message is empty and a reasoning item carries it
    check("v1 chat: output[] with a message item (text, or reasoning when cut off)",
          isinstance(out, list) and any(o.get("type") == "message" for o in out)
          and any(o.get("content") for o in out if o.get("type") in ("message", "reasoning")),
          f"got keys {list(d.keys()) if isinstance(d, dict) else d}")
    check("v1 chat: stats {input_tokens, total_output_tokens, tokens_per_second}",
          isinstance(d, dict) and not missing(d.get("stats"), ["input_tokens", "total_output_tokens", "tokens_per_second"]),
          str(d.get("stats") if isinstance(d, dict) else None)[:200])
    check("v1 chat: model_instance_id", isinstance(d, dict) and "model_instance_id" in d)

    # --- OpenAI-compatible routes (LM Studio serves these too; Open WebUI uses them)
    st, d = call(a.ip, "GET", "/v1/models")
    check("openai /v1/models: data[] with id", st == 200 and isinstance(d, dict)
          and all("id" in m for m in d.get("data", [])) and d.get("data"), f"status {st}")
    st, d = call(a.ip, "POST", "/v1/chat/completions", {"model": a.chat_model, "max_tokens": 30,
                 "messages": [{"role": "user", "content": "Say hello in one short sentence."}]})
    check("openai /v1/chat/completions: choices[0].message", st == 200 and isinstance(d, dict)
          and d.get("choices") and "message" in d["choices"][0], f"status {st} {str(d)[:200]}")

    print(f"\n{sum(RESULTS)}/{len(RESULTS)} checks passed")


if __name__ == "__main__":
    main()
