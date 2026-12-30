"""Every text on screen has an entry in the string catalogs, in every language, with the same blanks."""
import json, pathlib, re, sys

LANGUAGES = "cs da de es es-419 fi fr fr-CA hi id it ja ko ms nb nl pl pt-BR pt-PT ru sv th tr uk vi zh-HK zh-Hans zh-Hant".split()
APP, WIDGET = pathlib.Path("iOS/App"), pathlib.Path("iOS/Controls")
# Kept, but not built into the app. Its words stay ready beside it.
SHELF = pathlib.Path("iOS/TokenQiao")
# Names and samples that read the same everywhere.
SAME = {"NiuDive", "NiuMemo", "GitHub", "OpenRouter", "OpenAI", "ChatGPT", "ElevenLabs", "Skydive", "TokenQiao", "USD", "%@", "%lld", "%@ %@"}
# For the AI or a report, never on screen.
HIDDEN = {"Not done yet. Look at the new screen first.", "Self check", "Opened \0."}
# Where SwiftUI and our own views look a text up by its English words.
SHOWN = re.compile(r'(?:\b(?:Text|Button|Label|Toggle|TextField|SecureField|Section|Menu|LabeledContent|ProgressView|Pick|Switch|Fix|Outside|FlightRow|RowValue|FlightSection|LocalizedStringKey|LocalizedStringResource|IntentDescription|alert|confirmationDialog|accessibility(?:Label|Value|Hint)|navigationTitle)\((?:\s*(?:title|value):)?'
                   r'|String\(localized:|\b(?:title|note|footer|words|question): |: LocalizedStringKey = )\s*$')
# Steps, samples and answers that our own views look up later.
LISTS = re.compile(r'(?:\b(?:steps|todo)\s*[:=]\s*|\ball = )\[|\.(?:steps\.insert|failed|said|told)\(')
BLANK = re.compile(r"%(?:(\d+)\$)?(@|lld|arg)|\$\{\w+\}")
problems = []

def literals(source):
    """Each literal with what stands before it. Interpolations become \\0."""
    i, found = 0, []
    def read(i):
        start, i, words = i, i + 1, ""
        while source[i] != '"':
            if source.startswith("\\(", i):
                depth, i = 1, i + 2
                while depth:
                    if source[i] == '"': i = read(i); continue
                    depth += {"(": 1, ")": -1}.get(source[i], 0); i += 1
                words += "\0"
            elif source[i] == "\\":
                if source[i + 1] == "u": end = source.index("}", i); words += chr(int(source[i + 3:end], 16)); i = end + 1
                else: words += {"n": "\n", "t": "\t", "r": "\r"}.get(source[i + 1], source[i + 1]); i += 2
            else: words += source[i]; i += 1
        found.append((start, words)); return i + 1
    while i < len(source):
        if source.startswith("//", i): i = source.find("\n", i) % (len(source) + 1)
        elif source.startswith('"""', i): i = source.index('"""', i + 3) + 3
        elif source.startswith('#"', i): i = source.index('"#', i + 2) + 2
        elif source[i] == '"': i = read(i)
        else: i += 1
    return found

def listed(source, texts):
    """Where the texts inside such lists and answers start."""
    inside = set()
    for found in LISTS.finditer(source):
        if "//" in source[source.rfind("\n", 0, found.start()) + 1:found.start()]: continue
        depth, quoted, i = 1, False, found.end()
        while depth and i < len(source):
            if source[i] == "\\" and source[i + 1] != "(": i += 1
            elif source[i] == '"': quoted = not quoted
            elif not quoted: depth += {"(": 1, "[": 1, ")": -1, "]": -1}.get(source[i], 0)
            i += 1
        inside.update(start for start, _ in texts if found.end() <= start < i)
    return inside

def plain(words): return BLANK.sub("\0", words).replace("%%", "%")

def units(entry):
    if "stringUnit" in entry and "substitutions" not in entry: yield entry["stringUnit"]["value"]
    for part in entry.get("substitutions", {}).values():
        for unit in part["variations"]["plural"].values(): yield unit["stringUnit"]["value"].replace("%arg", f"%{part['argNum']}$lld")
    for unit in entry.get("variations", {}).get("plural", {}).values(): yield unit["stringUnit"]["value"]

def blanks(words): return sorted((m[1] or str(n), m[2] or m[0]) for n, m in enumerate(BLANK.finditer(words), 1))

def catalog(path):
    strings = json.loads(path.read_text())["strings"]
    for key, entry in strings.items():
        for language in LANGUAGES:
            if language not in entry["localizations"]: problems.append(f"{path}: {key[:60]!r} has no {language}"); continue
            for words in units(entry["localizations"][language]):
                english = next(units(entry["localizations"]["en"]), key) if path.stem == "InfoPlist" else key
                if not words.strip(): problems.append(f"{path}: {key[:60]!r} is empty in {language}")
                elif blanks(words) != blanks(english): problems.append(f"{path}: {key[:60]!r} has other blanks in {language}: {words[:60]}")
    return {plain(key) for key in strings}

for name in ("InfoPlist", "AppShortcuts"): catalog(APP / f"{name}.xcstrings")
app, widget = catalog(APP / "Localizable.xcstrings"), catalog(WIDGET / "Localizable.xcstrings")
shelf = app | catalog(SHELF / "Words.xcstrings")
layouts = json.loads((APP / "KeyboardLayouts.json").read_text())
missing = {plain(layout["name"]) for layout in layouts} - catalog(APP / "Keyboards.xcstrings")
problems += [f"iOS/App/Keyboards.xcstrings: no {name}" for name in sorted(missing)]
# What the app and the website say to Siri has to be what the shortcut listens for.
def words(path): return json.loads(path.read_text())["strings"]
taught, heard = words(APP / "Localizable.xcstrings"), words(APP / "AppShortcuts.xcstrings")["Start ${applicationName}"]
for language in LANGUAGES:
    # Siri doesn't speak these, so its owner says it in English.
    phrase = "Start ${applicationName}" if language in {"cs", "hi", "id", "pl", "uk"} else heard["localizations"][language]["stringUnit"]["value"]
    page = json.loads(pathlib.Path(f"Website/text/{language}.json").read_text())["siri_quote"]
    for said in [page] + [taught[key]["localizations"][language]["stringUnit"]["value"] for key in ("Say **“Hey Siri, start NiuDive.”**", "“Hey Siri, start NiuDive.”")]:
        if phrase.replace("${applicationName}", "NiuDive").lower() not in said.lower(): problems.append(f"{language}: {said} is not what Siri listens for")
shared = {"CallControl.swift", "CallStage.swift"}
count = 0
for file in sorted([*APP.glob("*.swift"), *WIDGET.glob("*.swift"), *SHELF.glob("*.swift")]):
    source = file.read_text()
    texts = literals(source)
    lists = listed(source, texts)
    for start, words in texts:
        if start not in lists and not SHOWN.search(source[max(0, start - 80):start]) or not re.search("[A-Za-z]{2}", words) or words in HIDDEN | {plain(s) for s in SAME}: continue
        count += 1
        places = ([app] if file.parent == APP else []) + ([shelf] if file.parent == SHELF else []) + ([widget] if file.parent == WIDGET or file.name in shared else [])
        if any(words not in place for place in places): problems.append(f"{file}:{source.count(chr(10), 0, start) + 1}: “{words[:80]}” is in no catalog".replace("\0", "…"))
print("\n".join(problems[:40]))
if problems: sys.exit(f"{len(problems)} texts need work. See Docs/Development.md, Languages.")
print(f"{count} texts on screen, {len(app)} entries, {len(LANGUAGES) + 1} languages")
