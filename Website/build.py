#!/usr/bin/env python3
"""Builds the site in 29 languages from src/ and text/ into public/. No packages needed.

build.py          write the pages
build.py --check  fail if public/ is out of date, a text is missing or a link is broken
build.py --serve  preview at http://localhost:8916 with the same addresses and headers as the live site
"""
import html, http.server, json, pathlib, re, sys, unicodedata

HERE = pathlib.Path(__file__).resolve().parent
PUBLIC, SITE = HERE / "public", "https://niudive.com"
CODE = "https://github.com/yohomobile/niudive"
# Text file, its own name, and the address search engines should offer it for.
LANGUAGES = [("en", "English"), ("cs", "Čeština"), ("da", "Dansk"), ("de", "Deutsch"), ("es", "Español (España)"), ("es-419", "Español (Latinoamérica)"),
    ("fi", "Suomi"), ("fr", "Français"), ("fr-CA", "Français (Canada)"), ("hi", "हिन्दी"), ("id", "Bahasa Indonesia"), ("it", "Italiano"), ("ja", "日本語"),
    ("ko", "한국어"), ("ms", "Bahasa Melayu"), ("nb", "Norsk bokmål"), ("nl", "Nederlands"), ("pl", "Polski"), ("pt-BR", "Português (Brasil)"),
    ("pt-PT", "Português (Portugal)"), ("ru", "Русский"), ("sv", "Svenska"), ("th", "ไทย"), ("tr", "Türkçe"), ("uk", "Українська"), ("vi", "Tiếng Việt"),
    ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文（台灣）"), ("zh-HK", "繁體中文（香港）")]
HREFLANG = {"es": "es-ES", "es-419": "es"}
LINKS = {"openai": "https://openai.com/policies/privacy-policy/", "apple": "https://www.apple.com/legal/privacy/",
    "github": "https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement", "jsdelivr": "https://www.jsdelivr.com/terms/privacy-policy",
    "openrouter": "https://openrouter.ai/privacy", "elevenlabs": "https://elevenlabs.io/privacy-policy",
    "code": CODE, "compare": CODE + "#without-a-chatgpt-plan",
    "fix": CODE + "/blob/main/Docs/Troubleshooting.md", "coffee": "https://buy.stripe.com/28EeVdgx83lS7Z64haeZ201"}
# Lines in src/ that begin with {{?store}}, {{?soon}} or {{?mail}} stay only while that is so.
STORE = ""   # The App Store address, once the app is there.
MAIL = "support@niudive.com"   # Where people write for help. The support page leaves that part out until there is one.
LINKS |= {"store": STORE, "mail": "mailto:" + MAIL}
SHOWN = {"store": bool(STORE), "soon": not STORE, "mail": bool(MAIL)}
PAGES = {"home": "index.html", "privacy": "privacy.html", "support": "support.html", "missing": "404.html"}
# The phones on the page say what the app says.
APP = json.loads((HERE.parent / "iOS/App/Localizable.xcstrings").read_text())["strings"]

def folder(code): return "" if code == "en" else "/" + code.lower()
def address(code, page): return folder(code) + {"home": "/", "privacy": "/privacy", "support": "/support", "missing": "/404"}[page]
def width(text): return sum(2 if unicodedata.east_asian_width(c) in "WF" else 0 if unicodedata.combining(c) else 1 for c in text)

def rich(text):
    text = html.escape(text, quote=False).replace("\n", "<br>")
    text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", text)
    return re.sub(r"\[(.+?)\]\((\w+)\)", lambda m: f'<a href="{LINKS[m[2]]}">{m[1]}</a>', text)

def source(name):
    lines = [re.match(r"(?:\{\{\?(\w+)\}\})?(.*)", line) for line in (HERE / "src" / name).read_text().split("\n")]
    return "\n".join(m[2] for m in lines if not m[1] or SHOWN[m[1]])

def page(code, name):
    text = json.loads((HERE / f"text/{code}.json").read_text())
    def app(key):
        if code == "en": return key
        return APP[key]["localizations"][code]["stringUnit"]["value"]
    def fill(match):
        kind, key = match[1] or "", match[2].strip()
        if kind == "+": return re.sub(PATTERN, fill, source(key).strip())
        if kind == "@": return app(key.replace("\\n", "\n")) if key in ("Try “%@”",) else rich(app(key.replace("\\n", "\n")))
        if kind == "=": return html.escape(values[key] if key in values else text[key])
        if kind == "/": return address(code, key) if key in PAGES else LINKS[key]
        if kind == "!":   # A headline whose full stop is the logo's gold dot.
            words = app(key[1:].replace("\\n", "\n")) if key[0] == "@" else text[key]
            return rich(words[:-1]) + '<i class="dot">.</i>' if words.endswith(".") else rich(words)
        if kind == "#":   # How long the headline is, so CSS can pick its size.
            words = app(key[1:].replace("\\n", "\n")) if key[0] == "@" else text[key]
            longest = max(map(width, words.split()))
            return " long" if width(words) > 26 or (longest > 11 and longest == width(max(words.split(), key=width)) and not re.search("[\u3040-\u9fff]", words)) else ""
        return values[key] if key in values else rich(text[key])
    text["hero_plain"] = text["hero_title"].replace("用\n", "用 ").replace("\n", "")
    title = {"home": "NiuDive · " + text["hero_plain"].rstrip(".。।"), "privacy": text["privacy"] + " · NiuDive", "support": text["support"] + " · NiuDive", "missing": text["not_found"].rstrip(".。।") + " · NiuDive"}[name]
    about = {"home": text["hero_body"], "privacy": text["p_intro"], "support": text["s_intro"], "missing": text["not_found"]}[name]
    others = "".join(f'<link rel="alternate" hreflang="{HREFLANG.get(c, c)}" href="{SITE}{address(c, name)}">\n' for c, _ in LANGUAGES)
    others += f'<link rel="alternate" hreflang="x-default" href="{SITE}{address("en", name)}">'
    choices = "".join(f'<li><a href="{address(c, "home" if name == "missing" else name)}" lang="{c}" hreflang="{c}"{" aria-current=true" if c == code else ""}>{n}</a></li>' for c, n in LANGUAGES)
    values = {"lang": code, "title": title, "about": about, "url": SITE + address(code, name), "mail": MAIL, "page": name, "languages": choices, "own": dict(LANGUAGES)[code],
        "alternates": '<meta name="robots" content="noindex">' if name == "missing" else f'<link rel="canonical" href="{SITE}{address(code, name)}">\n{others}',
        "first": '<script src="/lang.js"></script>\n' if code == "en" and name != "missing" else "",
        "example": rich(app("Try “%@”").replace("%@", text["help.example1"].strip("“”„«»「」\"  "))),
        "main": f"{{{{+{name}.html}}}}"}
    PATTERN = r"\{\{([+@=/!#]?)(.+?)\}\}"
    out = source("frame.html")
    out = out.replace("{{main}}", values["main"])
    return re.sub(PATTERN, fill, out)

def build():
    made = {}
    for code, _ in LANGUAGES:
        for name, file in PAGES.items(): made[(folder(code) + "/" + file).lstrip("/")] = page(code, name)
    rows = "".join(f"  <url><loc>{SITE}{address(c, p)}</loc></url>\n" for c, _ in LANGUAGES for p in ("home", "privacy", "support"))
    made["sitemap.xml"] = f'<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n{rows}</urlset>\n'
    return made

def check(made):
    problems = [f"{f} is out of date, run build.py" for f, words in made.items() if not (PUBLIC / f).is_file() or (PUBLIC / f).read_text() != words]
    keys = json.loads((HERE / "text/en.json").read_text())
    for code, _ in LANGUAGES:
        text = json.loads((HERE / f"text/{code}.json").read_text())
        for key, english in keys.items():
            if not text.get(key, "").strip(): problems.append(f"text/{code}.json: no {key}")
            elif sorted(re.findall(r"\]\(\w+\)|\*\*", text[key])) != sorted(re.findall(r"\]\(\w+\)|\*\*", english)): problems.append(f"text/{code}.json: {key} lost a link or bold")
    for file, words in made.items():
        if "{{" in words: problems.append(f"{file}: an unfilled {{{{")
        if file.endswith(".xml"): continue
        ids = re.findall(r'\bid="([^"]+)"', words)
        problems += [f"{file}: two of #{i}" for i in {i for i in ids if ids.count(i) > 1}]
        if re.search(r"<style|\sstyle=|\son\w+=", words): problems.append(f"{file}: inline style or script, which the headers forbid")
        for link in re.findall(r'(?:href|src)="([^"]+)"', words):
            if link.startswith("#") and link[1:] not in ids: problems.append(f"{file}: {link} leads nowhere")
            if link.startswith("/"):
                place, _, spot = link[1:].partition("#")
                target = next((t for t in (place, place + "index.html", place + ".html") if (PUBLIC / t).is_file()), None)
                if not target: problems.append(f"{file}: {link} is missing")
                elif spot and f'id="{spot}"' not in made.get(target, ""): problems.append(f"{file}: {link} leads nowhere")
    size = sum(f.stat().st_size for f in PUBLIC.glob("*.*") if f.suffix != ".html")
    if size > 700_000: problems.append(f"pictures and styles are {size} bytes")
    print("\n".join(sorted(set(problems))[:40]))
    if problems: sys.exit(1)
    print(f"{len(made) - 1} pages, {len(LANGUAGES)} languages, {size // 1000} KB of shared files")

class Preview(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a): super().__init__(*a, directory=str(PUBLIC))
    def log_message(self, *a): pass
    def send_head(self):
        path = self.path.split("?")[0].split("#")[0]
        if not (PUBLIC / path[1:]).exists() and (PUBLIC / (path[1:] + ".html")).is_file(): self.path = path + ".html"
        elif not (PUBLIC / path[1:]).exists():
            own = PUBLIC / path.split("/")[1] / "404.html"
            body = (own if own.is_file() else PUBLIC / "404.html").read_bytes()
            self.send_response(404); self.send_header("Content-Type", "text/html; charset=utf-8"); self.send_header("Content-Length", str(len(body))); self.end_headers()
            self.wfile.write(body); return None
        return super().send_head()
    def end_headers(self):
        for line in (PUBLIC / "_headers").read_text().split("\n\n")[0].split("\n")[1:]:
            name, value = line.strip().split(": ", 1); self.send_header(name, value)
        super().end_headers()

if __name__ == "__main__":
    if "--serve" in sys.argv: http.server.ThreadingHTTPServer(("127.0.0.1", 8916), Preview).serve_forever()
    made = build()
    if "--check" not in sys.argv:
        for file, words in made.items(): (PUBLIC / file).parent.mkdir(exist_ok=True); (PUBLIC / file).write_text(words)
    check(made)
