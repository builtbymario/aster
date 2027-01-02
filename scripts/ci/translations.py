#!/usr/bin/env python3
"""Checks that every text for the person has its English translation, and that both take the same values.

usage: translations.py [--list MODULE]   prints as JSON the texts of a module that have no translation
"""
import glob, json, os, re, sys

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), "../.."))
QUOTED = r'"(?:[^"\\\n]|\\.)*"'
CALL = re.compile(r"(?<![\w.])LF?\(\s*")
BLOCK = re.compile(r'"""\n(.*?)\n([ \t]*)"""', re.S)
ESCAPES = {"n": "\n", "t": "\t", '"': '"', "\\": "\\", "0": "\0", "'": "'"}

# Files that hand a variable to L or LF, with the way to find the texts that variable can hold.
TABLES = {
    "Sources/AsterPolicy/StepReviewer.swift": r"(?:\bask\(|case [.\w, ]+:)\s*",
    "Sources/AsterMac/Services/Tools/CommandRisk.swift": r'"[\w-]+": ',
    "Sources/AsterAI/Connections/BuiltInPresets.swift": r"(?:\bnote: |\blabel: |\bregion = )",
    "Sources/AsterAI/Plans/PlanPresets.swift": r"\b(?:note|plan|reason): ",
    "Sources/AsterAI/Plans/ChatGPT/ChatGPTProvider.swift": r"\bnote: ",
    "Sources/AsterAI/Plans/Agents/AgentPlan.swift": r"\blabel: ",
    "Sources/AsterAI/OnDevice/OnDeviceProvider.swift": r"\bnote: ",
    "Sources/AsterAI/Wire/ProviderFailure.swift": r'\("[\w-]*(?:requests|tokens)[\w-]*", ',
    "Sources/AsterAI/Connections/QuotaReader.swift": r'\("(?:rolling|weekly|monthly)", |_end_time", |"end_time", ',
    "Sources/AsterAI/Wire/WireCodec.swift": r"\bsearching = ",
    "Sources/AsterMac/Services/Remote/Shared/*.swift": r"\bRemoteError\(",
}
# The places that do it with texts of the files above.
READERS = {"Sources/AsterApp/Settings/ModelsPane.swift", "Sources/AsterAI/Plans/PlanDirectory.swift", "Sources/AsterAI/Plans/Agents/CodexEvents.swift", "Sources/AsterAI/Wire/AnthropicCodec.swift",
           "Sources/AsterAI/Wire/GeminiCodec.swift", "Sources/AsterAI/Wire/ResponsesCodec.swift", "Sources/AsterAI/Connections/Endpoint.swift", "Sources/AsterMac/Services/Remote/RemoteHost.swift"}
VARIABLE = re.compile(r"(?<![\w.])(?<!func )LF?\(\s*[$\w.]+\s*[,)]")

def plain(text): return re.sub(r"\\(u\{([0-9a-fA-F]+)\}|.)", lambda m: chr(int(m[2], 16)) if m[2] else ESCAPES[m[1]], text)

def texts(source):
    """The literals of the first argument of each L( or LF(: one, or the two of a condition."""
    for call in CALL.finditer(source):
        at = call.end()
        if block := BLOCK.match(source, at):
            yield plain("\n".join(line.removeprefix(block[2]) for line in block[1].split("\n"))); continue
        depth, end = 0, at
        while end < len(source):
            if source[end] == '"':
                end = re.compile(QUOTED).match(source, end).end() if re.compile(QUOTED).match(source, end) else end + 1
                continue
            if source[end] in "([{": depth += 1
            elif source[end] in ")]}":
                if depth == 0: break
                depth -= 1
            elif source[end] == "," and depth == 0: break
            end += 1
        first = source[at:end]
        # In a condition only what follows ? and : is shown; the rest may be compared with other texts.
        found = [re.fullmatch(QUOTED, first.strip())] if first.strip().startswith('"') and "?" not in re.sub(QUOTED, "", first) else re.finditer(rf"[?:]\s*({QUOTED})", first)
        for literal in found:
            if literal: yield plain((literal[1] if literal.re.groups else literal[0])[1:-1])

def values(text): return sorted(re.findall(r"%(?:\d+\$)?[@dfs]|%(?:\d+\$)?\.\d+f", text.replace("%%", "")))

english = {}
for file in sorted(glob.glob("Sources/AsterApp/Resources/en*.json")): english |= json.load(open(file))
missing, unlisted = {}, []
tables = {file: re.compile(rf"(?:{rule})({QUOTED})") for pattern, rule in TABLES.items() for file in glob.glob(pattern)}
for file in sorted(glob.glob("Sources/**/*.swift", recursive=True)):
    # The command line tool speaks Spanish only: it does not carry the app's resources.
    if file.startswith("Sources/AsterCLI/"): continue
    source = re.sub(r"(?m)^\s*//.*", "", open(file).read())
    if VARIABLE.search(source) and file not in tables and file not in READERS: unlisted.append(file)
    for text in [*texts(source), *(plain(found[1][1:-1]) for found in (tables[file].finditer(source) if file in tables else []))]:
        if text not in english and re.search(r"[^\W\d_]", re.sub(r"%(\d+\$)?@", "", text)): missing.setdefault(text, file)

if sys.argv[1:2] == ["--list"]:
    print(json.dumps([t for t, f in missing.items() if f.split("/")[1] == sys.argv[2]], ensure_ascii=False, indent=0)); sys.exit()
different = [t for t, e in english.items() if len(values(t)) != len(values(e))]
for text, file in missing.items(): print(f"{file}: error: no translation for {text!r}")
for text in different: print(f"error: the translation takes other values: {text!r}")
for file in unlisted: print(f"{file}: error: gives a variable to L; add it to TABLES in this script, so that its texts are checked")
print(f"{len(english)} translations, {len(missing)} missing, {len(different)} with other values")
sys.exit(1 if missing or different or unlisted else 0)
