#!/usr/bin/env python3
"""Builds Ferry's website into build/site/.

The site is three pages in two languages: the home page, privacy/ and
support/, in English at the root and in Chinese under zh/. Every page in both
languages is made from the same template, so they cannot drift apart.

    Scripts/site.py                build
    Scripts/site.py --serve        build, then serve it on http://127.0.0.1:4173/
    Scripts/site.py --serve 8080   the same, on another port

What it reads, all under website/:

    template.html   what every page shares: the head, the top and the
                    footer. {{>page}} is where the page goes.
    pages/          each page's own part (listed in PAGES below). In both,
                    {{key}} is a text from copy.json, {{@name}} a value this
                    script works out (listed in `values` below), and
                    <!--if name-->...<!--else-->...<!--end--> keeps one half;
                    conditions may nest. {{phrases:key}} is a text whose
                    lines may only break after a Chinese comma: browsers do
                    not agree on where else a Chinese headline may break.
    copy.json       every text on the pages: where it appears, English, Chinese.
    site.json       the address the site is published at, the version on the
                    download buttons, the three download links, the GitHub
                    repository and the support email. A download link may
                    hold {version}; an empty version is the one in
                    Support/Release.conf. A link left empty shows "not
                    available yet" in its place, or is left out.
    static/         copied as it is.

For a test, FERRY_SITE_JSON names another site.json and FERRY_SITE_OUT
another folder to build into.

It refuses to build when the template names a text copy.json lacks, when a
text is empty in one language, or when copy.json holds a text nothing uses.
"""
import functools
import hashlib
import os
import html
import http.server
import json
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "website"
OUT = Path(os.environ.get("FERRY_SITE_OUT") or ROOT / "build" / "site")
CONFIG = Path(os.environ.get("FERRY_SITE_JSON") or SOURCE / "site.json")
RELEASE = ROOT / "Support" / "Release.conf"

# The page's languages: its code in copy.json, the lang attribute, the folder
# it is built into, and its own name for the link that leads to it.
LANGUAGES = [
    {"code": "en", "tag": "en", "folder": "", "name": "English"},
    {"code": "zh", "tag": "zh-Hans", "folder": "zh/", "name": "中文"},
]

# The pages: the folder each is built into under its language's folder, the
# file under website/pages/ that holds it, and the texts that are its title
# and its description.
PAGES = [
    {"folder": "", "file": "home.html", "title": "meta.title", "desc": "meta.desc"},
    {"folder": "privacy/", "file": "privacy.html", "title": "privacy.meta.title", "desc": "privacy.meta.desc"},
    {"folder": "support/", "file": "support.html", "title": "support.meta.title", "desc": "support.meta.desc"},
]

# A condition with no other condition inside it; nested ones are resolved
# from the inside out.
_FLAT = r"(?:(?!<!--if ).)*?"
CONDITION = re.compile(rf"<!--if (\w+)-->({_FLAT})(?:<!--else-->({_FLAT}))?<!--end-->", re.S)
PLACEHOLDER = re.compile(r"\{\{(@|phrases:)?([\w.]+)\}\}")


def fail(message):
    sys.exit(f"site.py: {message}")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()[:10]


def render(template, page, language, copy, site):
    other = next(l for l in LANGUAGES if l is not language)
    base = site["base"]
    depth = (language["folder"] + page["folder"]).count("/")
    up = "../" * depth or "./"                       # from this page to the site's root
    github = site["github"].rstrip("/")

    def text(name):
        if name not in copy:
            fail(f"the template uses {{{{{name}}}}}, which copy.json lacks")
        words = copy[name][language["code"]].replace("{version}", site["version"])
        # A › between two names never starts a line.
        return " ".join(words.split()).replace(" ›", "\u00a0›")

    values = {
        "lang": language["tag"],
        "root": up,
        "page": page["folder"],
        # From this page to the home page in its language, and what goes
        # before a #section of the home page.
        "home": "../" if page["folder"] else "./",
        "anchor": "../" if page["folder"] else "",
        "title": text(page["title"]),
        "desc": text(page["desc"]),
        "base": base,
        "self": base + language["folder"] + page["folder"],
        "other_href": up + other["folder"] + page["folder"],
        "other_tag": other["tag"],
        "other_code": other["code"],
        "other_name": other["name"],
        "version": site["version"],
        "ferry_download": site["ferry_download"].replace("{version}", site["version"]),
        "app_store": site["app_store"],
        "github": github,
        "issues": github and github + "/issues",
        "readme": github and github + "#readme",
        "contact": site["contact"],
        # Somewhere to ask: GitHub's issues or the email.
        "reach": "yes" if github or site["contact"] else "",
        "css": digest(SOURCE / "static/site.css"),
        "js": digest(SOURCE / "static/site.js"),
        # Only the English pages send a visitor on to their language.
        "is_en": "" if language["folder"] else "yes",
    }
    for l in LANGUAGES:
        values["url_" + l["code"]] = base + l["folder"] + page["folder"]

    def choose(match):
        name, kept, otherwise = match.group(1), match.group(2), match.group(3) or ""
        if name not in values:
            fail(f"the template asks <!--if {name}-->, which is not a value")
        return kept if values[name] else otherwise

    def fill(match):
        kind, name = match.group(1), match.group(2)
        if kind == "@":
            if name not in values:
                fail(f"the template uses {{{{@{name}}}}}, which is not a value")
            return html.escape(values[name])
        words = html.escape(text(name))
        phrases = [phrase for phrase in re.split(r"(?<=，)", words) if phrase]
        if kind == "phrases:" and len(phrases) > 1:
            return "".join(f'<span class="phrase">{phrase}</span>' for phrase in phrases)
        return words

    while CONDITION.search(template):
        template = CONDITION.sub(choose, template)
    if "<!--if " in template or "<!--end-->" in template or "<!--else-->" in template:
        fail(f"{page['file']}: a condition is not closed")
    return PLACEHOLDER.sub(fill, template)


def build():
    copy = json.loads((SOURCE / "copy.json").read_text())
    site = json.loads(CONFIG.read_text())
    if not site["version"]:
        found = re.search(r"^FERRY_VERSION=\$\{FERRY_VERSION:-([^}]+)\}", RELEASE.read_text(), re.M)
        if not found:
            fail(f"site.json has no version and {RELEASE.name} has no FERRY_VERSION")
        site["version"] = found.group(1)
    layout = (SOURCE / "template.html").read_text()
    if not site["base"].endswith("/"):
        fail("site.json: base must end in a slash")
    if "{{>page}}" not in layout:
        fail("template.html has no {{>page}}")
    for key, entry in copy.items():
        for field in ["where"] + [l["code"] for l in LANGUAGES]:
            if not entry.get(field, "").strip():
                fail(f"copy.json: {key} has no {field}")

    if OUT.exists():
        shutil.rmtree(OUT)
    shutil.copytree(SOURCE / "static", OUT / "static", ignore=shutil.ignore_patterns(".DS_Store"))
    mentioned = set()
    for page in PAGES:
        template = layout.replace("{{>page}}", (SOURCE / "pages" / page["file"]).read_text().strip("\n"))
        # Every text the template mentions, in either half of a condition.
        mentioned |= {name for kind, name in PLACEHOLDER.findall(template) if kind != "@"}
        mentioned |= {page["title"], page["desc"]}
        for language in LANGUAGES:
            target = OUT / language["folder"] / page["folder"] / "index.html"
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(render(template, page, language, copy, site))
    unused = sorted(set(copy) - mentioned)
    if unused:
        fail("copy.json holds texts the template does not use: " + ", ".join(unused))

    pages = [site["base"] + l["folder"] + page["folder"] for page in PAGES for l in LANGUAGES]
    (OUT / "robots.txt").write_text(f"User-agent: *\nAllow: /\nSitemap: {site['base']}sitemap.xml\n")
    (OUT / "sitemap.xml").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
        + "".join(f"  <url><loc>{html.escape(page)}</loc></url>\n" for page in pages)
        + "</urlset>\n")
    print(f"built: {OUT}")


def serve(port):
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(OUT))
    with http.server.ThreadingHTTPServer(("127.0.0.1", port), handler) as server:
        print(f"serving: http://127.0.0.1:{port}/  (ctrl-C stops it)")
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    arguments = sys.argv[1:]
    if arguments and arguments[0] not in ("--serve",):
        sys.exit(__doc__)
    build()
    if arguments:
        serve(int(arguments[1]) if len(arguments) > 1 else 4173)
