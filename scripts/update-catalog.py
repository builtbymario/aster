#!/usr/bin/env python3
"""Rebuilds Sources/AsterAI/Resources/catalog.json from a checkout of models.dev.

    git clone --depth 1 https://github.com/anomalyco/models.dev /some/folder
    scripts/update-catalog.py /some/folder

models.dev is MIT licensed; the notice travels inside the file. Prices are US dollars per million
tokens at the standard tier. Every fact keeps the date of the commit it comes from. The "tiers" part
is written by hand and is kept as it is.
"""
import json, pathlib, re, subprocess, sys, tomllib

# models.dev provider → what Aster reads it for. Resellers list prices and capabilities live, so they are not here.
PROVIDERS = ["anthropic", "openai", "google", "xai", "mistral", "deepseek", "groq", "cerebras", "togetherai", "fireworks-ai", "cohere",
             "moonshotai", "alibaba", "zai", "minimax", "nvidia", "sambanova", "kimi-code-plan-global", "opencode-go"]
OTHER_USES = re.compile(r"(^|[-/.])(tts|asr|live|voice|realtime|transcribe|image|imagine|video|translate|ocr|guard|embed|embedding|omni|lyria|genie|decision|banana)([-/.]|$)")
OUT = pathlib.Path(__file__).resolve().parent.parent / "Sources/AsterAI/Resources/catalog.json"


def load(path):
    return tomllib.loads(path.read_text())


def merged(base, own):
    out = dict(base)
    for key, value in own.items():
        out[key] = merged(out[key], value) if isinstance(value, dict) and isinstance(out.get(key), dict) else value
    return out


def prices(cost, above=None):
    """[input, output, cached input, cache write], with null for what is unknown."""
    def part(name):
        table = cost.get(name) or {}
        if above is None:
            return table
        found = [o for o in table.get("overrides", []) if (o.get("when", {}).get("context") or {}).get("gt") == above]
        return merged({k: v for k, v in table.items() if k != "overrides"}, found[0]) if found else table
    entry, exit_ = part("input"), part("output")
    if entry.get("price") is None or exit_.get("price") is None:
        return None
    cache = entry.get("cache") or {}
    write = cache.get("write")
    if isinstance(write, dict):
        write = write.get("5m", min(write.values()) if write else None)
    out = [entry["price"], exit_["price"], cache.get("read"), write]
    while out[-1] is None:
        out.pop()
    return out


def compact(provider, name, model):
    inputs, outputs = (model.get("modalities") or {}).get("input", []), (model.get("modalities") or {}).get("output", [])
    if outputs != ["text"] or "text" not in inputs or OTHER_USES.search(name.lower()):
        return None
    caps, limit, cost = model.get("capabilities") or {}, model.get("limit") or {}, model.get("cost") or {}
    reasoning = caps.get("reasoning") or {}
    reasoning = reasoning if isinstance(reasoning, dict) else {"supported": bool(reasoning)}
    tools = caps.get("tools") or {}
    has = lambda kind: any(i == kind or i.startswith(kind + "/") for i in inputs)
    flags = "".join(letter for letter, on in [
        ("t", tools.get("supported") if isinstance(tools, dict) else tools), ("v", has("image")), ("r", reasoning.get("supported")), ("w", "web_search" in cost),
        ("s", caps.get("structured_output")), ("f", has("application/pdf") or "pdf" in inputs), ("a", has("audio"))] if on)
    out = {"n": model.get("name", name), "k": flags}
    if limit.get("context"): out["c"] = limit["context"]
    if limit.get("output"): out["o"] = limit["output"]
    efforts = [e for e in reasoning.get("effort") or [] if e not in ("default", "disabled")]
    if efforts: out["e"] = efforts
    text = cost.get("text") or {}
    if price := prices(text):
        out["p"] = price
        steps = sorted({o["when"]["context"]["gt"] for side in ("input", "output") for o in (text.get(side) or {}).get("overrides", []) if (o.get("when", {}).get("context") or {}).get("gt")})
        if steps and (long := prices(text, steps[0])) and long != price: out["l"] = [steps[0]] + long
    if model.get("release_date"): out["r"] = model["release_date"]
    if model.get("status") == "deprecated": out["d"] = True
    if provider == "anthropic":
        adaptive = bool(efforts) and not name.startswith("claude-opus-4-5")
        out["x"] = (["adaptive"] if adaptive else ["budget"] if reasoning.get("supported") else []) + (["thinking-off"] if adaptive and reasoning.get("toggle") else [])
    return out


def main():
    root = pathlib.Path(sys.argv[1])
    commit, date = subprocess.run(["git", "-C", root, "log", "-1", "--format=%H %cs"], check=True, capture_output=True, text=True).stdout.split()
    providers = {}
    for provider in PROVIDERS:
        folder = root / "providers" / provider / "models"
        table = {}
        for path in sorted(folder.rglob("*.toml")):
            own, name = load(path), str(path.relative_to(folder))[:-5]
            base = root / "models" / (own.get("base_model", "-") + ".toml")
            if entry := compact(provider, name, merged(load(base), own) if base.exists() else own): table[name] = entry
        if not table: sys.exit(f"models.dev has no models for {provider}")
        providers[provider] = table
    tiers = json.loads(OUT.read_text()).get("tiers", {})
    head = {"source": "models.dev", "commit": commit, "date": date, "license": (root / "LICENSE").read_text(), "tiers": tiers}
    lines = [json.dumps(head, ensure_ascii=False)[:-1] + ', "providers": {']
    for index, (provider, table) in enumerate(providers.items()):
        body = ",\n".join(f"  {json.dumps(name)}: {json.dumps(entry, ensure_ascii=False, separators=(',', ':'))}" for name, entry in table.items())
        lines.append(f"{json.dumps(provider)}: {{\n{body}\n}}" + ("," if index < len(providers) - 1 else ""))
    OUT.write_text("\n".join(lines) + "\n}}\n")
    print({name: len(table) for name, table in providers.items()}, OUT.stat().st_size, "bytes")


main()
