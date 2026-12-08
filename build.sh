#!/usr/bin/env bash
# Build the IngArt site as a small ES-first multilingual static site.
#
#   web/index.template.html  — home template + shared shell (base text Spanish)
#   web/i18n.json            — UI translations es/en/ru (single source)
#   web/pages.json           — content of the crawlable subpages (services /
#                              projects / profile / hubs), already per-language
#
# What the build does:
#   * resizes source photos to WebP (dist/img/), referenced by root /img/*.webp;
#   * SSR of three languages by data-i / data-i-ph / data-i-al attributes, so the
#     shipped HTML already carries text in the right language (for crawlers/LLMs);
#   * writes the HOME as crawlable URLs: es → dist/index.html, en → dist/en/,
#     ru → dist/ru/;
#   * writes each SUBPAGE from pages.json as its own crawlable URL under a
#     localized slug (es at root, en under /en/, ru under /ru/), reusing the home
#     shell (header/footer/styles/scripts) so there is a single source of chrome;
#   * every page gets its own <head> (title/description/canonical + hreflang
#     cluster + OG + preload + JSON-LD by entity + BreadcrumbList) and <html lang>;
#   * writes robots.txt (open, links sitemap) and sitemap.xml (all URLs + hreflang).
#   * writes /.well-known/agent.json (agent-json.com discovery doc, no inbox — handoff to WhatsApp/email).
#   * writes /llms.txt (llmstxt.org Markdown site map for LLMs, EN, from pages.json).
#
# Images external + loading="lazy" (fast first paint); each page hero is eager+preload.
# Reproducible: edit template / i18n.json / pages.json / assets and run `make build`.
set -euo pipefail
cd "$(dirname "$0")"

TEMPLATE="index.template.html"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ImageMagick 7 ships a unified `magick`; CI runners / older distros only have
# the v6 `convert`. Both accept our `<in> <opts> <out>` argument order.
MAGICK="$(command -v magick || command -v convert || true)"
[ -n "$MAGICK" ] || { echo "build: need ImageMagick (magick or convert) on PATH" >&2; exit 1; }

# token | source asset | max width (px)
MAP=(
  "SRC_HERO|assets/hero-panel-home.jpg|1300"
  "SRC_FEATURE|assets/feature-triptych.jpg|2200"
  "SRC_PROCESS|assets/process-atwork.jpg|1300"
  "SRC_PROCESS2|assets/process-painting.jpg|1300"
  "SRC_WARE_PIGS|assets/ware-pigs.jpg|720"
  "SRC_WARE_FISH|assets/ware-fish-plates.jpg|720"
  "SRC_WARE_ROOSTER|assets/ware-rooster.jpg|720"
  "SRC_WARE_BULL|assets/ware-bull-inuse.jpg|720"
  "SRC_WARE_MOON|assets/ware-moon-plate.jpg|720"
  "SRC_WARE_TURQ|assets/ware-fish-turquoise.jpg|720"
  "SRC_PANEL|assets/panel-succulents.jpg|900"
  "SRC_WARE|assets/tableware-mermaid.jpg|900"
  "SRC_DECOR|assets/decor-mosaic-bar.jpg|900"
  "SRC_CASE1|assets/case-panel-agave.jpg|1150"
  "SRC_CASE2|assets/case-habanero.jpg|1150"
  "SRC_CASE3|assets/case-bocapez.jpg|1150"
  "SRC_PORTRAIT|assets/portrait-studio.jpg|900"
  "SRC_GORY_ROOM|assets/gory-room.jpg|1000"
  "SRC_GORY_ARTIST|assets/gory-artist.jpg|1000"
  "SRC_GORY_SUCC|assets/gory-succulents.jpg|1000"
  "SRC_GORY_BIRD|assets/gory-hoopoe.jpg|1000"
  "SRC_FB_GARDEN|assets/firebird-garden.jpg|1300"
  "SRC_FB_BIRD|assets/firebird-bird.jpg|1000"
  "SRC_FB_HEARTH|assets/firebird-hearth.jpg|1000"
  "SRC_FB_MOSAIC|assets/firebird-mosaic.jpg|1000"
  "SRC_BP_BULL|assets/bocapez-bull.jpg|900"
  "SRC_BP_BULLS|assets/bocapez-bulls.jpg|900"
  "SRC_BP_FISH|assets/bocapez-fish.jpg|900"
  "SRC_BP_PLATTER|assets/bocapez-platter.jpg|900"
  "SRC_CLASS_GROUP|assets/class-group.jpg|1300"
  "SRC_CLASS_HANDSON|assets/class-handson.jpg|1000"
  "SRC_CLASS_TEXTURE|assets/class-texture.jpg|1000"
  "SRC_CLASS_WORKS|assets/class-works.jpg|1000"
)

for m in "${MAP[@]}"; do
  tok="${m%%|*}"; rest="${m#*|}"; src="${rest%%|*}"; w="${rest##*|}"
  [ -f "$src" ] || { echo "build: missing asset $src" >&2; exit 1; }
  "$MAGICK" "$src" -auto-orient -resize "${w}x${w}>" -strip -quality 80 -define webp:method=6 "$TMP/$tok.webp"
  # per-token Open Graph preview (1200x630 JPEG — robust for link scrapers that dislike WebP);
  # each page references its own hero so social/Telegram previews are page-specific.
  "$MAGICK" "$src" -auto-orient -resize 1200x630^ -gravity center -extent 1200x630 -strip -quality 82 "$TMP/og-$tok.jpg"
  printf '%s\t%s\n' "$tok" "$src" >> "$TMP/assets.tsv"   # token → source, for the freshness fingerprint (lastmod.json)
done

# Default Open Graph preview for the home page (the signature triptych)
"$MAGICK" "assets/feature-triptych.jpg" -auto-orient -resize 1200x630^ -gravity center -extent 1200x630 -strip -quality 82 "$TMP/og.jpg"

# Regenerate pages.json from its single source (pages.gen.py). pages.json is a
# GENERATED artifact — content is authored in pages.gen.py. Fall back to the
# committed pages.json if the generator is absent.
if [ -f pages.gen.py ]; then python3 pages.gen.py; fi

python3 - "$TEMPLATE" "dist" "$TMP" <<'PY'
import html as H, json, pathlib, re, shutil, sys, urllib.parse, datetime, hashlib, zoneinfo

template, distdir, tmp = sys.argv[1], sys.argv[2], sys.argv[3]
SITE = "https://ingartstudio.es/"
# Cloudflare Web Analytics (cookieless → no consent banner): visits, pages, referrers
# (incl. chatgpt.com / perplexity.ai), countries. Does not count WhatsApp clicks. The token
# is public by design (it ships in every page). Dashboard: Cloudflare → Web Analytics →
# ingartstudio.es (account of the site maintainer, not the DNS account). "" disables it.
CF_BEACON_TOKEN = "1b450add401b47569b74f260485ffebe"
# Injected after window "load": a plain <script src> competes with the hero image and cost
# ~1 s of Lighthouse LCP (2.1 → 3.3 s) on 2026-12-04; after load it is off the critical path.
ANALYTICS = ('<script>addEventListener("load",function(){var s=document.createElement("script");'
             's.src="https://static.cloudflareinsights.com/beacon.min.js";'
             f's.setAttribute("data-cf-beacon",\'{{"token":"{CF_BEACON_TOKEN}"}}\');'
             'document.body.appendChild(s)})</script>\n' if CF_BEACON_TOKEN else "")
LANGS = [("es", "/"), ("en", "/en/"), ("ru", "/ru/")]   # order = priority; es is primary
CODES = [c for c, _ in LANGS]

i18n = json.loads(pathlib.Path("i18n.json").read_text(encoding="utf-8"))
frag = pathlib.Path(template).read_text(encoding="utf-8")

# drop HTML section-marker comments from the shipped output (no "-->" in content)
frag = re.sub(r"<!--.*?-->", "", frag, flags=re.S)

# lazy-load every content image except the hero (LCP element stays eager)
frag = re.sub(r'<img (?![^>]*%%SRC_HERO%%)', '<img loading="lazy" decoding="async" ', frag)

# --- reviews: render from reviews.json (real) or placeholders (shared by all languages) ---
cfg = {}
cfp = pathlib.Path("reviews.config.json")
if cfp.exists(): cfg = json.loads(cfp.read_text(encoding="utf-8"))
google_url = cfg.get("googleUrl") or "#"
maxn, minr = int(cfg.get("max", 3)), int(cfg.get("minRating", 4))
featured = cfg.get("featured") or []

reviews = []
rjp = pathlib.Path("reviews.json")
if rjp.exists():
    reviews = (json.loads(rjp.read_text(encoding="utf-8")) or {}).get("reviews", [])

def card(text, author, rating):
    r = int(rating or 5); r = max(1, min(5, r))
    stars = "★"*r + "☆"*(5-r)
    cite = "— " + H.escape(author or "Google")
    return (f'        <blockquote class="review reveal">\n'
            f'          <div class="stars" aria-label="{r}/5">{stars}</div>\n'
            f'          <p>{H.escape(text)}</p>\n'
            f'          <cite>{cite}</cite>\n'
            f'        </blockquote>')

usable = [r for r in reviews if r.get("text") and not r.get("hidden")
          and int(r.get("rating") or 5) >= minr]
if usable:
    order = {rid: i for i, rid in enumerate(featured)}
    usable.sort(key=lambda r: (order.get(r["id"], 10**6), -int(r.get("rating") or 5), -len(r.get("text",""))))
    cards = "\n".join(card(r["text"], r.get("author"), r.get("rating")) for r in usable[:maxn])
    note = ""  # real reviews: no placeholder disclaimer
else:
    cards = "\n".join([
        card("Инга создала для нашего дома керамическое панно, которое стало сердцем гостиной. "
             "Каждый гость спрашивает о нём. Работа с автором напрямую — совсем другой уровень.",
             "Marta G., частный дом · Castellón", 5),
        card("Encargamos una colección de vajilla para el restaurante. Piezas únicas, hechas a "
             "mano, que nuestros clientes fotografían constantemente. Profesionalidad total.",
             "Restaurante · Benicàssim", 5),
        card("Un taller lleno de magia y una artista con una imaginación desbordante. El mural "
             "cerámico superó todo lo que imaginábamos. Recomendable al cien por cien.",
             "Ana R., Valencia", 5),
    ])
    # placeholder note carries data-i so SSR translates it to the page language
    note = ('        <p class="review-note" data-i="reviews.note"></p>')

frag = frag.replace("%%REVIEWS%%", cards).replace("%%REVIEWS_NOTE%%", note)
frag = frag.replace("%%GOOGLE_URL%%", H.escape(google_url))

# --- contact channels: primary CTA + secondary links + wa base for the brief form ---
ccfg = {}
ccp = pathlib.Path("contact.config.json")
if ccp.exists(): ccfg = json.loads(ccp.read_text(encoding="utf-8"))
wa    = (ccfg.get("whatsapp") or "").strip()
email = (ccfg.get("email") or "").strip()
tg    = (ccfg.get("telegram") or "").strip()
wa_base   = ("https://wa.me/" + wa) if wa else ""
wa_url    = (wa_base + "?text=" + urllib.parse.quote(ccfg.get("prefill") or "")) if wa else ""
email_url = ("mailto:" + email) if email else ""
# primary CTA priority: WhatsApp → Telegram (fallback) → email → anchor
primary = wa_url or tg or email_url or "#contact"
chips = []
if wa_url:              chips.append(f'<a href="{H.escape(wa_url)}" target="_blank" rel="noopener">WhatsApp</a>')
if email_url:           chips.append(f'<a href="{H.escape(email_url)}">Email</a>')
if tg and not wa_url:   chips.append(f'<a href="{H.escape(tg)}" target="_blank" rel="noopener">Telegram</a>')
links = ('<p class="hero-geo contact-links">' + " · ".join(chips) + "</p>") if chips else ""
frag = (frag.replace("%%CONTACT_PRIMARY%%", H.escape(primary))
            .replace("%%CONTACT_LINKS%%", links)
            .replace("%%WA_BASE%%", H.escape(wa_base)))

# --- images: emit resized WebP to dist/img/, reference by ROOT-absolute /img/ URL ---
out_root = pathlib.Path(distdir)
imgdir = out_root / "img"
if imgdir.exists(): shutil.rmtree(imgdir)
imgdir.mkdir(parents=True, exist_ok=True)
produced = set()
for wp in sorted(pathlib.Path(tmp).glob("*.webp")):
    tok = wp.stem
    produced.add(tok)
    shutil.copy2(wp, imgdir / f"{tok}.webp")
    frag = frag.replace(f"%%{tok}%%", f"/img/{tok}.webp")
ogp = pathlib.Path(tmp) / "og.jpg"
if ogp.exists():
    shutil.copy2(ogp, imgdir / "og.jpg")

def img_url(tok):
    if tok not in produced:
        sys.exit(f"build: pages.json references unknown image token {tok!r}")
    return f"/img/{tok}.webp"

def og_image(tok):
    return SITE + f"img/og-{tok}.jpg"

# --- server-side i18n: fill data-i (text), data-i-ph (placeholder), data-i-al (aria-label) ---
tmpl_keys = (set(re.findall(r'data-i="([^"]+)"', frag))
             | set(re.findall(r'data-i-ph="([^"]+)"', frag))
             | set(re.findall(r'data-i-al="([^"]+)"', frag)))
for code in CODES:
    missing = tmpl_keys - set(i18n[code])
    if missing:
        sys.exit(f"build: i18n[{code}] missing keys: {sorted(missing)}")

RE_TEXT = re.compile(r'(<(\w+)([^>]*\sdata-i="([^"]+)"[^>]*)>)(.*?)(</\2>)', re.S)
RE_PH   = re.compile(r'(<input[^>]*\sdata-i-ph="([^"]+)"[^>]*\splaceholder=")[^"]*(")')
RE_AL   = re.compile(r'(<[^>]*\sdata-i-al="([^"]+)"[^>]*\saria-label=")[^"]*(")')

def ssr(fragment, strings):
    def rep_text(m):
        s = strings.get(m.group(4))
        return m.group(0) if s is None else m.group(1) + H.escape(s) + m.group(6)
    def rep_attr(m):
        s = strings.get(m.group(2))
        return m.group(0) if s is None else m.group(1) + H.escape(s, quote=True) + m.group(3)
    out = RE_TEXT.sub(rep_text, fragment)
    out = RE_PH.sub(rep_attr, out)
    out = RE_AL.sub(rep_attr, out)
    return out

# --- URL helpers ------------------------------------------------------------
def home_url(code):    return SITE if code == "es" else SITE + code + "/"
def home_rel(code):    return "/" if code == "es" else "/" + code + "/"
def sub_abs(path):     return SITE + path + "/"        # path already carries the lang prefix
def sub_rel(path):     return "/" + path + "/"

ARIA = {"es": "Idioma", "en": "Language", "ru": "Язык"}
def langswitch(cur, rels):
    parts = []
    for code in CODES:
        label = code.upper(); path = rels[code]
        if code == cur:
            parts.append(f'<a href="{path}" aria-current="page">{label}</a>')
        else:
            parts.append(f'<a href="{path}" hreflang="{code}">{label}</a>')
    inner = '<span class="sep">/</span>'.join(parts)
    return f'<div class="langs" role="group" aria-label="{ARIA[cur]}">{inner}</div>'

# --- structured data building blocks ---------------------------------------
JOBTITLE = {"es": "Artista ceramista", "en": "Ceramic artist", "ru": "Художница-керамист"}
SAMEAS = [s for s in [
    "https://instagram.com/ingartstudio",
    "https://www.facebook.com/ingartstudio/",
    "https://saatchiart.com/ingart",
    "https://t.me/ingartstudios",
    cfg.get("cidUrl"),
] if s]
PROFILE_PATH = {"es": "sobre-inga-burina", "en": "en/about-inga-burina", "ru": "ru/ob-inge-burinoy"}

def studio_node(code, url):
    return {
        "@type": ["ArtGallery", "LocalBusiness"], "@id": SITE + "#studio",
        "name": "IngArt Studio", "alternateName": "Ingart Art House",
        "description": i18n[code]["meta.description"], "url": url,
        "image": SITE + "img/og.jpg",
        "telephone": ("+" + wa) if wa else None, "email": email or None,
        "priceRange": "€€€",
        "address": {"@type": "PostalAddress", "addressLocality": "Benicàssim",
                    "addressRegion": "Castellón", "addressCountry": "ES"},
        "areaServed": ["Benicàssim", "Castellón", "Comunitat Valenciana"],
        "founder": {"@id": SITE + "#inga"},
        "contactPoint": {"@type": "ContactPoint", "contactType": "sales",
                         "availableLanguage": ["es", "en", "ru"], "email": email or None},
        "sameAs": SAMEAS,
    }
def person_node(code):
    return {
        "@type": "Person", "@id": SITE + "#inga",
        "name": "Inga Burina", "alternateName": "Инга Бурина", "jobTitle": JOBTITLE[code],
        "birthPlace": "Moscow", "url": SITE + PROFILE_PATH[code] + "/",
        "worksFor": {"@id": SITE + "#studio"},
    }
def website_node(code):
    return {"@type": "WebSite", "@id": SITE + "#website", "url": SITE,
            "name": "IngArt Studio", "inLanguage": code, "publisher": {"@id": SITE + "#studio"}}

def clean(o):
    if isinstance(o, dict):  return {k: clean(v) for k, v in o.items() if v is not None}
    if isinstance(o, list):  return [clean(x) for x in o]
    return o
def jsonld_tag(graph):
    doc = clean({"@context": "https://schema.org", "@graph": graph})
    return '<script type="application/ld+json">' + json.dumps(doc, ensure_ascii=False) + '</script>'

def home_jsonld(code):
    return jsonld_tag([
        studio_node(code, home_url(code)), person_node(code), website_node(code),
        {"@type": "VisualArtwork", "name": i18n[code]["meta.artwork"],
         "artform": "Ceramic mural", "artMedium": "Hand-painted ceramic tile",
         "material": "Ceramic tile", "creator": {"@id": SITE + "#inga"},
         "dateCreated": "2020", "image": SITE + "img/SRC_FEATURE.webp",
         "locationCreated": {"@type": "Place", "name": "Benicàssim, Castellón, España"},
         "description": i18n[code]["feature.d"]},
    ])

# --- <head> (shared by home and subpages) ----------------------------------
FAVICON = ("data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'>"
           "<rect width='32' height='32' rx='7' fill='%23234a7c'/><text x='16' y='23' "
           "font-family='Georgia,serif' font-size='20' fill='%23f2ede1' "
           "text-anchor='middle'>I</text></svg>")

def head_common(code, title, desc, canon, alt_pairs, preload_path, jsonld_str, og_url):
    alts = "".join(f'<link rel="alternate" hreflang="{c}" href="{u}">\n' for c, u in alt_pairs)
    alts += f'<link rel="alternate" hreflang="x-default" href="{alt_pairs[0][1]}">\n'
    return (
        f'<!doctype html>\n<html lang="{code}">\n<head>\n'
        '<meta charset="utf-8">\n'
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        f'<title>{H.escape(title)}</title>\n'
        f'<meta name="description" content="{H.escape(desc, quote=True)}">\n'
        f'<link rel="canonical" href="{canon}">\n'
        + alts +
        '<meta name="theme-color" content="#234a7c">\n'
        f'<link rel="icon" href="{FAVICON}">\n'
        '<meta property="og:type" content="website">\n'
        '<meta property="og:site_name" content="IngArt Studio">\n'
        f'<meta property="og:locale" content="{code}">\n'
        f'<meta property="og:title" content="{H.escape(title, quote=True)}">\n'
        f'<meta property="og:description" content="{H.escape(desc, quote=True)}">\n'
        f'<meta property="og:url" content="{canon}">\n'
        f'<meta property="og:image" content="{og_url}">\n'
        '<meta property="og:image:width" content="1200">\n'
        '<meta property="og:image:height" content="630">\n'
        '<meta name="twitter:card" content="summary_large_image">\n'
        f'<meta name="twitter:image" content="{og_url}">\n'
        f'<link rel="preload" as="image" href="{preload_path}" fetchpriority="high">\n'
        + jsonld_str + '\n'
    )

# --- content manifest for the crawlable subpages (loaded early: the shared header
#     links to hubs/profile via %%URL_*%% tokens that resolve to localized slugs) ---
pages = json.loads(pathlib.Path("pages.json").read_text(encoding="utf-8"))["pages"]
byid = {p["id"]: p for p in pages}
NAVURL = {pid: {c: sub_rel(byid[pid]["path"][c]) for c in CODES}
          for pid in ("servicios", "proyectos", "sobre-inga", "clases",
                      "vajilla-restaurantes", "vajilla-boca-pez")}
# per-page OG preview JPEGs (scraper-friendly) → dist/img/og-<hero>.jpg for each page hero
for tok in sorted({p["img"] for p in pages if p.get("img")}):
    ogsrc = pathlib.Path(tmp) / f"og-{tok}.jpg"
    if ogsrc.exists():
        shutil.copy2(ogsrc, imgdir / f"og-{tok}.jpg")
def fill_navurls(s, code):
    return (s.replace("%%URL_SERVICIOS%%", NAVURL["servicios"][code])
             .replace("%%URL_PROYECTOS%%", NAVURL["proyectos"][code])
             .replace("%%URL_PROFILE%%",   NAVURL["sobre-inga"][code])
             .replace("%%URL_CLASSES%%",   NAVURL["clases"][code])
             .replace("%%URL_VAJILLA%%",   NAVURL["vajilla-restaurantes"][code])
             .replace("%%URL_BOCAPEZ%%",   NAVURL["vajilla-boca-pez"][code]))

# --- freshness: one date per URL that moves ONLY when the page's content moves ---------
# Fingerprint = title + description + visible content of <main> (text, image/link targets,
# alt texts — not markup) + the page's own JSON-LD entity (all without
# the dates themselves) + the bytes of the photos it shows. Header/footer/CSS, the shared
# studio node and FAQPage (it mirrors the FAQ already in <main>) are not part of it. A new
# fingerprint → today's date (Madrid). The date feeds sitemap <lastmod>, JSON-LD
# datePublished/dateModified and the visible "Actualizado" line. lastmod.json is committed:
# `make pages` builds before committing, so CI finds the same fingerprints and keeps the
# dates. A record without "hash" is a seed: its date is kept and the current fingerprint
# becomes its baseline. Never edit dates by hand to look fresh.
LASTMOD_FILE = pathlib.Path("lastmod.json")
lastmod = json.loads(LASTMOD_FILE.read_text(encoding="utf-8")) if LASTMOD_FILE.exists() else {}
TODAY = datetime.datetime.now(zoneinfo.ZoneInfo("Europe/Madrid")).date().isoformat()
ASSET_OF = dict(l.split("\t", 1) for l in (pathlib.Path(tmp) / "assets.tsv").read_text().splitlines() if "\t" in l)
seen = set()

def asset_bytes_digest(tokens):
    h = hashlib.sha1()
    for p in sorted({ASSET_OF[t] for t in tokens if t in ASSET_OF}):
        h.update(pathlib.Path(p).read_bytes())
    return h.hexdigest()

def visible(html):
    """What a reader gets from a fragment: its text plus image/link targets and alt texts —
    so markup-only edits (classes, wrappers, animation) do not count as a content change."""
    attrs = re.findall(r'(?:src|href|alt)="([^"]*)"', html)
    return re.sub(r"<[^>]+>", " ", html) + "\n" + " ".join(attrs)

def stamp(url_path, *parts):
    """Record for url_path ({hash, date, published}), bumping date if the content changed."""
    h = hashlib.sha1("\n".join(re.sub(r"\s+", " ", p) for p in parts).encode()).hexdigest()[:16]
    rec = lastmod.get(url_path)
    if rec is None:
        rec = lastmod[url_path] = {"hash": h, "date": TODAY, "published": TODAY}
    elif not rec.get("hash"):
        rec["hash"] = h
    elif rec["hash"] != h:
        rec.update(hash=h, date=TODAY)
    seen.add(url_path)
    return rec

# ==========================================================================
#  HOME — three languages, from the full template (chrome + main)
# ==========================================================================
written = []
for code in CODES:
    page = ssr(frag, i18n[code])
    page = page.replace("%%LANGSWITCH%%", langswitch(code, {c: home_rel(c) for c in CODES}))
    page = page.replace("%%HOME%%", home_rel(code))
    page = fill_navurls(page, code)
    left = re.findall(r"%%[A-Z_]+%%", page)
    if left:
        sys.exit(f"build: unreplaced tokens (home {code}): {sorted(set(left))}")
    home_alts = [(c, home_url(c)) for c in CODES]
    home_ld = home_jsonld(code)
    home_main = re.search(r"<main>.*</main>", page, re.S).group(0)
    stamp(home_rel(code), i18n[code]["meta.title"], i18n[code]["meta.description"], visible(home_main),
          home_ld, asset_bytes_digest(re.findall(r"/img/(SRC_[A-Z0-9_]+)\.webp", home_main)))
    doc = head_common(code, i18n[code]["meta.title"], i18n[code]["meta.description"],
                      home_url(code), home_alts, "/img/SRC_HERO.webp", home_ld,
                      SITE + "img/og.jpg") + page
    doc = doc.replace("</style>", "</style>\n</head>\n<body>", 1)
    doc = doc.rstrip() + "\n" + ANALYTICS + "</body>\n</html>\n"
    dest = out_root / "index.html" if code == "es" else out_root / code / "index.html"
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(doc, encoding="utf-8")
    written.append((code, dest, len(doc.encode())))

# ==========================================================================
#  SUBPAGES — reuse the home shell (header / footer / wa-fab / scripts / style)
# ==========================================================================
def grab(pat):
    m = re.search(pat, frag, re.S)
    if not m: sys.exit(f"build: could not extract shell part /{pat}/")
    return m.group(0)
STYLE  = grab(r"<style>.*?</style>")
HEADER = grab(r'<header class="site-header">.*?</header>')
WAFAB  = grab(r'<a class="wa-fab".*?</a>')
FOOTER = grab(r'<footer class="site-footer">.*?</footer>')
SCRIPT = grab(r"<script>.*?</script>")

# localized shell labels (kept here so pages.json stays content-only)
KIND_EYE = {
    "service": {"es": "Servicio", "en": "Service", "ru": "Услуга"},
    "project": {"es": "Proyecto", "en": "Project", "ru": "Проект"},
    "profile": {"es": "Autora", "en": "About the artist", "ru": "Об авторе"},
    "hub":     {"es": "IngArt Studio · Benicàssim", "en": "IngArt Studio · Benicàssim", "ru": "IngArt Studio · Benicàssim"},
}
CRUMB_HOME  = {"es": "Inicio", "en": "Home", "ru": "Главная"}
CTA_TITLE   = {"es": "¿Hablamos de tu proyecto?", "en": "Shall we talk about your project?", "ru": "Обсудим ваш проект?"}
CTA_SUB     = {"es": "Cuéntame la idea, el espacio y los plazos. Te respondo personalmente por WhatsApp — en español, English o по-русски.",
               "en": "Tell me the idea, the space and the timeline. I reply personally on WhatsApp — in Spanish, English or Russian.",
               "ru": "Расскажите идею, пространство и сроки. Отвечу лично в WhatsApp — на испанском, английском или русском."}
CTA_LABEL   = {"es": "Escríbeme por WhatsApp", "en": "Message me on WhatsApp", "ru": "Написать в WhatsApp"}
SEC_LABEL   = {"es": "Ver proyectos", "en": "See projects", "ru": "Смотреть проекты"}
WA_PRE      = {"es": "Hola, me interesa: ", "en": "Hi, I'm interested in: ", "ru": "Здравствуйте, интересует: "}
INCLUDES_H  = {"es": "Qué incluye", "en": "What's included", "ru": "Что входит"}
FAQ_H       = {"es": "Preguntas frecuentes", "en": "FAQ", "ru": "Частые вопросы"}
GALLERY_H   = {"es": "Galería", "en": "Gallery", "ru": "Галерея"}
UPDATED_L   = {"es": "Actualizado", "en": "Updated", "ru": "Обновлено"}
DETAILS_H   = {"es": "Ficha del proyecto", "en": "Project details", "ru": "О проекте"}
RELATED_H   = {"es": "También te puede interesar", "en": "You may also like", "ru": "Смотрите также"}

MONTHS = {"es": "enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre".split(),
          "en": "January February March April May June July August September October November December".split(),
          "ru": "января февраля марта апреля мая июня июля августа сентября октября ноября декабря".split()}

def human_date(iso, code):
    y, m, d = (int(x) for x in iso.split("-"))
    return f"{d} de {MONTHS[code][m-1]} de {y}" if code == "es" else f"{d} {MONTHS[code][m-1]} {y}"

def updated_html(rec, code):
    return (f'  <div class="wrap"><p class="updated">{UPDATED_L[code]}: '
            f'<time datetime="{rec["date"]}">{human_date(rec["date"], code)}</time></p></div>\n')

def esc(s): return H.escape(str(s))

def cta_href(page, code):
    if wa_base:
        return H.escape(wa_base + "?text=" + urllib.parse.quote(WA_PRE[code] + page["h1"][code]))
    return H.escape(primary)

def crumbs_html(page, code):
    items = [(CRUMB_HOME[code], home_rel(code))]
    par = page.get("parent")
    if par and par in byid:
        items.append((byid[par]["crumb"][code], sub_rel(byid[par]["path"][code])))
    out = ['<nav class="crumbs" aria-label="breadcrumb">']
    for i, (label, url) in enumerate(items):
        out.append(f'<a href="{url}">{esc(label)}</a><span class="sep">›</span>')
    out.append(f'<span class="cur">{esc(page["crumb"][code])}</span></nav>')
    return "".join(out)

def breadcrumb_node(page, code):
    items = [{"name": CRUMB_HOME[code], "item": home_url(code)}]
    par = page.get("parent")
    if par and par in byid:
        items.append({"name": byid[par]["crumb"][code], "item": sub_abs(byid[par]["path"][code])})
    items.append({"name": page["crumb"][code], "item": sub_abs(page["path"][code])})
    return {"@type": "BreadcrumbList",
            "itemListElement": [{"@type": "ListItem", "position": i+1, "name": it["name"], "item": it["item"]}
                                for i, it in enumerate(items)]}

def gallery_html(page, code):
    g = page.get("gallery") or []
    if not g: return ""
    figs = "".join(
        f'      <figure><img loading="lazy" decoding="async" src="{img_url(it["img"])}" alt="{esc(it["alt"][code])}"></figure>\n'
        for it in g)
    return (f'  <section class="subsection"><div class="wrap">\n'
            f'    <h2 class="reveal">{esc(page.get("gallery_title",{}).get(code) or GALLERY_H[code])}</h2>\n'
            f'    <div class="subgrid reveal">\n{figs}    </div>\n  </div></section>\n')

def related_html(page, code):
    rel = page.get("related") or []
    rel = [byid[r] for r in rel if r in byid]
    if not rel: return ""
    links = "".join(
        f'<a class="has-arrow" href="{sub_rel(r["path"][code])}">{esc(r["crumb"][code])}</a>'
        for r in rel)
    return (f'    <p class="eyebrow" style="margin-top:34px">{esc(RELATED_H[code])}</p>\n'
            f'    <div class="related-links">{links}</div>\n')

def cta_section(page, code):
    # reuse the home ".contact .wrap" centering (flex column, align-items:center);
    # both classes must be on separate nested elements for the selector to match.
    return (f'  <section class="subsection contact"><div class="wrap reveal">\n'
            f'    <h2>{esc(CTA_TITLE[code])}</h2>\n'
            f'    <p class="muted">{esc(CTA_SUB[code])}</p>\n'
            f'    <a class="btn btn-primary has-arrow" href="{cta_href(page, code)}" target="_blank" rel="noopener">'
            f'{esc(page.get("cta",{}).get(code) or CTA_LABEL[code])}</a>\n'
            f'{related_html(page, code)}'
            f'  </div></section>\n')

def hero_block(page, code, with_media=True, meta_line=None):
    # no .reveal here: first-screen content must paint at once (fade-in delayed LCP by ~2.5 s)
    eye = page.get("eyebrow", {}).get(code) or KIND_EYE[page["kind"]][code]
    ml = f'    <p class="meta-line">{esc(meta_line)}</p>\n' if meta_line else ""
    media = ""
    if with_media and page.get("img"):
        media = (f'  <div class="wrap"><div class="sub-hero-img">'
                 f'<img fetchpriority="high" src="{img_url(page["img"])}" alt="{esc(page.get("img_alt",{}).get(code) or page["h1"][code])}">'
                 f'</div></div>\n')
    return (
        f'  <div class="wrap">\n    {crumbs_html(page, code)}\n'
        f'    <header class="subhero">\n'
        f'      <p class="eyebrow">{esc(eye)}</p>\n'
        f'      <h1>{esc(page["h1"][code])}</h1>\n'
        f'{ml}'
        f'      <p class="lead">{esc(page["snippet"][code])}</p>\n'
        f'      <div class="subcta">\n'
        f'        <a class="btn btn-primary has-arrow" href="{cta_href(page, code)}" target="_blank" rel="noopener">'
        f'{esc(page.get("cta",{}).get(code) or CTA_LABEL[code])}</a>\n'
        f'        <a class="btn btn-ghost" href="{NAVURL["proyectos"][code]}">{esc(SEC_LABEL[code])}</a>\n'
        f'      </div>\n    </header>\n  </div>\n'
        f'{media}'
    )

def prose_section(title, paras, code):
    ps = "".join(f'      <p>{esc(p)}</p>\n' for p in paras)
    head = f'    <h2 class="reveal">{esc(title)}</h2>\n' if title else ""
    return (f'  <section class="subsection"><div class="wrap">\n{head}'
            f'    <div class="prose reveal">\n{ps}    </div>\n  </div></section>\n')

def sections_html(page, code):
    """Optional `sections`: [{h2, table?, paras?, steps?, list?, link?}] — long-form service copy."""
    out = []
    for sec in page.get("sections") or []:
        body = ""
        if sec.get("table"):                 # price list: [name, note, price] rows
            body += ('      <table class="details prices">\n'
                     + "".join(f'        <tr><td><strong>{esc(n)}</strong><small>{esc(d)}</small></td>'
                               f'<td>{esc(pr.replace(" €", chr(160) + "€"))}</td></tr>\n' for n, d, pr in sec["table"][code])
                     + '      </table>\n')
        body += "".join(f'      <p>{esc(x)}</p>\n' for x in (sec.get("paras") or {}).get(code, []))
        if sec.get("steps"):
            body += ('      <ol class="steps">\n'
                     + "".join(f'        <li>{esc(x)}</li>\n' for x in sec["steps"][code]) + '      </ol>\n')
        if sec.get("list"):
            body += ('      <ul class="checklist">\n'
                     + "".join(f'        <li>{esc(x)}</li>\n' for x in sec["list"][code]) + '      </ul>\n')
        if sec.get("link"):
            body += (f'      <p><a class="has-arrow" href="{sub_rel(byid[sec["link"]["id"]]["path"][code])}">'
                     f'{esc(sec["link"]["label"][code])}</a></p>\n')
        out.append(f'  <section class="subsection"><div class="wrap">\n'
                   f'    <h2 class="reveal">{esc(sec["h2"][code])}</h2>\n'
                   f'    <div class="prose reveal">\n{body}    </div>\n  </div></section>\n')
    return "".join(out)

FACTS_H = {"es": "En resumen", "en": "At a glance", "ru": "Коротко"}

def facts_html(page, code):
    """Optional `facts`: answer-first [label, value] rows right under the hero."""
    rows = (page.get("facts") or {}).get(code)
    if not rows: return ""
    trs = "".join(f'      <tr><td>{esc(k)}</td><td>{esc(v)}</td></tr>\n' for k, v in rows)
    return (f'  <section class="subsection"><div class="wrap">\n'
            f'    <h2 class="reveal">{esc(FACTS_H[code])}</h2>\n'
            f'    <table class="details reveal">\n{trs}    </table>\n  </div></section>\n')

def render_service(page, code):
    out = [hero_block(page, code), facts_html(page, code)]
    if page.get("intro"):
        out.append(prose_section(None, page["intro"][code], code))
    out.append(sections_html(page, code))
    if page.get("includes"):
        lis = "".join(f'      <li>{esc(x)}</li>\n' for x in page["includes"][code])
        out.append(f'  <section class="subsection"><div class="wrap">\n'
                   f'    <h2 class="reveal">{esc(page.get("includes_title",{}).get(code) or INCLUDES_H[code])}</h2>\n'
                   f'    <ul class="checklist reveal">\n{lis}    </ul>\n')
        if page.get("price"):
            out.append(f'    <p class="muted reveal" style="margin-top:26px">{esc(page["price"][code])}</p>\n')
        out.append('  </div></section>\n')
    out.append(gallery_html(page, code))
    if page.get("faq"):
        items = "".join(
            f'      <div class="faq-item"><h3>{esc(q)}</h3><p>{esc(a)}</p></div>\n'
            for q, a in page["faq"][code])
        out.append(f'  <section class="subsection"><div class="wrap">\n'
                   f'    <h2 class="reveal">{esc(page.get("faq_title",{}).get(code) or FAQ_H[code])}</h2>\n'
                   f'    <div class="faq-list reveal">\n{items}    </div>\n  </div></section>\n')
    out.append(cta_section(page, code))
    return "".join(out)

def render_project(page, code):
    out = [hero_block(page, code, meta_line=page.get("meta_line",{}).get(code))]
    if page.get("story"):
        out.append(prose_section(page.get("story_title",{}).get(code), page["story"][code], code))
    out.append(gallery_html(page, code))
    if page.get("details"):
        rows = "".join(f'      <tr><td>{esc(k)}</td><td>{esc(v)}</td></tr>\n' for k, v in page["details"][code])
        out.append(f'  <section class="subsection"><div class="wrap">\n'
                   f'    <h2 class="reveal">{esc(page.get("details_title",{}).get(code) or DETAILS_H[code])}</h2>\n'
                   f'    <table class="details reveal">\n{rows}    </table>\n  </div></section>\n')
    out.append(cta_section(page, code))
    return "".join(out)

def render_profile(page, code):
    out = [hero_block(page, code)]
    if page.get("paras"):
        out.append(prose_section(None, page["paras"][code], code))
    out.append(gallery_html(page, code))
    out.append(cta_section(page, code))
    return "".join(out)

def render_hub(page, code):
    out = [hero_block(page, code, with_media=False)]
    if page.get("intro"):
        out.append(prose_section(None, page["intro"][code], code))
    cards = []
    for cid in page.get("children", []):
        ch = byid[cid]
        cards.append(
            f'    <a class="hubcard reveal" href="{sub_rel(ch["path"][code])}">\n'
            f'      <div class="ph"><img loading="lazy" decoding="async" src="{img_url(ch["img"])}" '
            f'alt="{esc(ch.get("img_alt",{}).get(code) or ch["h1"][code])}"></div>\n'
            f'      <div class="hc-body"><h3>{esc(ch["h1"][code])}</h3>'
            f'<p>{esc(ch.get("card",{}).get(code) or ch["snippet"][code])}</p>'
            f'<span class="plink has-arrow">{esc(ch["crumb"][code])}</span></div>\n    </a>\n')
    out.append('  <section class="subsection"><div class="wrap">\n    <div class="hubcards reveal">\n'
               + "".join(cards) + '    </div>\n  </div></section>\n')
    out.append(cta_section(page, code))
    return "".join(out)

RENDER = {"service": render_service, "project": render_project,
          "profile": render_profile, "hub": render_hub}

def offer(o, code):
    """`offers` item {name, price, from?, per?} → schema.org Offer (EUR; per = localized unit)."""
    spec = {"@type": "UnitPriceSpecification", "priceCurrency": "EUR",
            ("minPrice" if o.get("from") else "price"): o["price"],
            "unitText": o["per"][code] if o.get("per") else None}
    return {"@type": "Offer", "name": o["name"][code], "priceCurrency": "EUR",
            "price": None if o.get("from") else o["price"],
            "priceSpecification": spec if (o.get("from") or o.get("per")) else None}

def page_entity(page, code, canon):
    k = page["kind"]
    if k == "service":
        return {"@type": "Service", "@id": canon + "#service", "name": page["h1"][code],
                "serviceType": page.get("serviceType"), "provider": {"@id": SITE + "#studio"},
                "areaServed": ["Benicàssim", "Castellón", "Comunitat Valenciana"],
                "url": canon, "description": page["desc"][code], "inLanguage": code,
                "offers": [offer(o, code) for o in page.get("offers") or []] or None}
    if k == "project":
        aw = page.get("artwork", {})
        first = (page.get("gallery") or [{"img": page.get("img")}])[0]["img"]
        return {"@type": "VisualArtwork", "@id": canon + "#artwork", "name": aw.get("name") or page["h1"][code],
                "artform": aw.get("artform"), "artMedium": aw.get("artMedium"),
                "material": aw.get("material"), "creator": {"@id": SITE + "#inga"},
                "dateCreated": aw.get("dateCreated"),
                "locationCreated": ({"@type": "Place", "name": aw["location"]} if aw.get("location") else None),
                "image": SITE + img_url(first).lstrip("/"), "url": canon,
                "description": page["desc"][code]}
    if k == "profile":
        return {"@type": "ProfilePage", "@id": canon, "url": canon,
                "name": page["title"][code], "mainEntity": {"@id": SITE + "#inga"}}
    if k == "hub":
        parts = [{"@id": sub_abs(byid[c]["path"][code])} for c in page.get("children", []) if c in byid]
        return {"@type": "CollectionPage", "@id": canon, "name": page["h1"][code], "url": canon,
                "description": page["desc"][code], "inLanguage": code, "hasPart": parts}
    return None

for page in pages:
    for code in CODES:
        path = page["path"][code]
        canon = sub_abs(path)
        main = RENDER[page["kind"]](page, code)
        entity = page_entity(page, code, canon)
        graph = [studio_node(code, SITE), entity, breadcrumb_node(page, code)]
        own = [entity]                       # the page's own entities → part of the fingerprint
        if page["kind"] == "profile":
            own.append(person_node(code)); graph.append(own[-1])
        rec = stamp(sub_rel(path), page["title"][code], page["desc"][code], visible(main),
                    json.dumps(clean(own), ensure_ascii=False, sort_keys=True),
                    asset_bytes_digest(re.findall(r"/img/(SRC_[A-Z0-9_]+)\.webp", main)))
        dates = {"datePublished": rec["published"], "dateModified": rec["date"]}
        if entity.get("@id") == canon:       # ProfilePage / CollectionPage already are the WebPage
            entity.update(dates)
        else:
            graph.insert(1, {"@type": "WebPage", "@id": canon, "url": canon, "name": page["title"][code],
                             "inLanguage": code, "isPartOf": {"@id": SITE + "#website"},
                             "mainEntity": {"@id": entity["@id"]}, **dates})
        if page.get("faq"):
            graph.append({"@type": "FAQPage", "@id": canon + "#faq", "inLanguage": code,
                          "mainEntity": [{"@type": "Question", "name": q,
                                          "acceptedAnswer": {"@type": "Answer", "text": a}}
                                         for q, a in page["faq"][code]]})
        main += updated_html(rec, code)
        body = (HEADER + "\n<main>\n" + main + "</main>\n" + WAFAB + "\n" + FOOTER + "\n" + SCRIPT + "\n")
        body = body.replace("%%LANGSWITCH%%", langswitch(code, {c: sub_rel(page["path"][c]) for c in CODES}))
        body = body.replace("%%HOME%%", home_rel(code))
        body = fill_navurls(body, code)
        body = ssr(body, i18n[code])
        left = re.findall(r"%%[A-Z_]+%%", body)
        if left:
            sys.exit(f"build: unreplaced tokens ({page['id']} {code}): {sorted(set(left))}")
        alt_pairs = [(c, sub_abs(page["path"][c])) for c in CODES]
        preload = img_url(page["img"]) if page.get("img") else "/img/SRC_HERO.webp"
        og_url = og_image(page["img"]) if page.get("img") else SITE + "img/og.jpg"
        head = head_common(code, page["title"][code], page["desc"][code], canon,
                           alt_pairs, preload, jsonld_tag(graph), og_url)
        doc = head + STYLE + "\n</head>\n<body>\n" + body
        doc = doc.rstrip() + "\n" + ANALYTICS + "</body>\n</html>\n"
        dest = out_root / path / "index.html"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(doc, encoding="utf-8")
        written.append((f"{page['id']}:{code}", dest, len(doc.encode())))

# --- robots.txt (open, incl. AI bots) + sitemap.xml (home + all subpages) ---
(out_root / "robots.txt").write_text(
    "User-agent: *\nAllow: /\n\nSitemap: " + SITE + "sitemap.xml\n", encoding="utf-8")

# --- /.well-known/agent.json (agent-json.com discovery doc) -----------------
# Static site → no /.agent/inbox, so no message_endpoint/authentication/response_modes.
# The one action hands off to a human channel instead: `handoff` is our own extension
# (not in the spec) — a prefilled WhatsApp URL template + email. Contacts and page
# links come from the same configs as the site, so they can't drift.
svc = [p for p in pages if p["kind"] == "service" and p["id"] != "clases"]
agent = clean({
    "version": "1.0",
    "name": "IngArt Studio by Inga Burina",
    "description": ("Bespoke ceramic murals, wall panels, handmade tableware and ceramic "
                    "decoration by artist Inga Burina, Benicàssim (Castellón, Spain). "
                    "From sketch to installation. Languages: es, en, ru."),
    "url": SITE,
    "actions": [{
        "name": "request_project_quote",
        "description": ("Start a conversation with the artist about a commission (ceramic mural, "
                        "panel, tableware collection or space decoration). Artwork from 200 €/m², "
                        "materials extra; sketches 150–300 €. No online booking or payment: "
                        "open the handoff URL so the human sends the message."),
        "parameters": {
            "type": "object",
            "properties": {
                "project_type": {"type": "string",
                                 "enum": ["mural", "panel", "tableware", "space_decoration", "other"]},
                "location": {"type": "string", "description": "City/area of the project"},
                "size_m2": {"type": "number", "description": "Approximate wall area, m²"},
                "message": {"type": "string", "description": "Free-form project brief"},
            },
            "required": ["message"],
        },
        "handoff": {
            "whatsapp": (wa_base + "?text={message}") if wa else None,
            "email": email_url or None,
        },
    }],
    "links": {
        "services": [SITE + p["path"]["en"] + "/" for p in svc],
        "profile": SITE + PROFILE_PATH["en"] + "/",
        "sitemap": SITE + "sitemap.xml",
        "llms": SITE + "llms.txt",
    },
})
(out_root / ".well-known").mkdir(exist_ok=True)
(out_root / ".well-known" / "agent.json").write_text(
    json.dumps(agent, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

# --- /llms.txt (llmstxt.org): Markdown map of the site for LLMs ---------------
# English (the lingua franca for LLMs) with EN page URLs; titles/descriptions come from
# pages.json, so new pages appear automatically. Key facts mirror the published copy.
def llms_link(p):
    return f"- [{p['h1']['en']}]({SITE}{p['path']['en']}/): {p['desc']['en']}"
by_kind = lambda k: [p for p in pages if p["kind"] == k and p["id"] != "clases"]
contacts = " · ".join(x for x in [
    f"WhatsApp +{wa} ({wa_base})" if wa else "", f"email {email}" if email else ""] if x)
llms = "\n".join([
    "# IngArt Studio by Inga Burina",
    "",
    "> Bespoke ceramic art by Russian-Spanish artist Inga Burina, based in Benicàssim "
    "(Castellón, Spain) since 1997: hand-painted ceramic murals and wall panels for homes, "
    "restaurants and hotels, handmade tableware collections for restaurants, and ceramic "
    "decoration of spaces — from sketch to installation.",
    "",
    "Key facts:",
    "- Process: sketch → calculations → materials → execution → installation.",
    "- Pricing: artwork from 200 €/m², materials separate; sketches 150–300 €, then a deposit.",
    "- Timelines from 1 month to several, depending on size.",
    "- Ceramics for indoor and outdoor use — a lasting material, with warranty.",
    "- Area: Benicàssim, Castellón, Comunitat Valenciana.",
    "- Languages: Spanish (default, " + SITE + "), English (" + home_url("en") + "), "
    "Russian (" + home_url("ru") + ").",
    f"- Contact: {contacts}." if contacts else "",
    "",
    "## Services",
    "",
    *[llms_link(p) for p in by_kind("service")],
    "",
    "## Projects",
    "",
    *[llms_link(p) for p in by_kind("project")],
    "",
    "## About",
    "",
    *[llms_link(p) for p in by_kind("profile")],
    "",
    "## Optional",
    "",
    *[llms_link(p) for p in pages if p["id"] == "clases"],
    f"- [Sitemap]({SITE}sitemap.xml): all pages in es/en/ru",
    f"- [Agent discovery]({SITE}.well-known/agent.json): contact action for AI agents",
    "",
])
(out_root / "llms.txt").write_text(llms, encoding="utf-8")

# sitemap <lastmod> per URL = the freshness record from stamp() above (never the build date).
def sm_entry(rel_by_code, abs_by_code):
    alt = "".join(f'    <xhtml:link rel="alternate" hreflang="{c}" href="{abs_by_code[c]}"/>\n' for c in CODES)
    alt += f'    <xhtml:link rel="alternate" hreflang="x-default" href="{abs_by_code["es"]}"/>\n'
    return "".join(
        f'  <url>\n    <loc>{abs_by_code[c]}</loc>\n    <lastmod>{lastmod[rel_by_code[c]]["date"]}</lastmod>\n{alt}  </url>\n'
        for c in CODES)

sitemap_urls = sm_entry({c: home_rel(c) for c in CODES}, {c: home_url(c) for c in CODES})
for page in pages:
    sitemap_urls += sm_entry({c: sub_rel(page["path"][c]) for c in CODES},
                             {c: sub_abs(page["path"][c]) for c in CODES})
(out_root / "sitemap.xml").write_text(
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
    'xmlns:xhtml="http://www.w3.org/1999/xhtml">\n' + sitemap_urls + '</urlset>\n', encoding="utf-8")

# GitHub Pages: custom domain (CNAME) + skip Jekyll (.nojekyll). CNAME derives from SITE.
host = urllib.parse.urlparse(SITE).hostname or ""
(out_root / "CNAME").write_text(host + "\n", encoding="utf-8")
(out_root / ".nojekyll").write_text("", encoding="utf-8")

# Passthrough static files → served at site root as-is (search-engine verification
# such as BingSiteAuth.xml / google*.html, IndexNow key). Drop a file into web/static/.
staticdir = pathlib.Path("static")
if staticdir.is_dir():
    for f in sorted(staticdir.iterdir()):
        if f.is_file():
            shutil.copy2(f, out_root / f.name)

n = len(usable) if usable else 0
homes = [w for w in written if ":" not in w[0]]
subs  = [w for w in written if ":" in w[0]]
for code, dest, size in homes:
    print(f"build: home {code} → {dest} ({round(size/1024)} KB)")
print(f"build: {len(subs)} subpages ({len(pages)} × {len(CODES)} langs) written to dist/")
print(f"build: reviews {'%d real' % n if n else 'placeholders'} · robots.txt + "
      f"sitemap.xml ({1+len(pages)} url-clusters) · {len(tmpl_keys)} i18n keys")
# freshness records of the pages built now (removed pages drop out), one per line for diffs
fresh = {k: lastmod[k] for k in sorted(seen)}
LASTMOD_FILE.write_text("{\n" + ",\n".join(f"{json.dumps(k)}: {json.dumps(v, sort_keys=True)}"
                                            for k, v in fresh.items()) + "\n}\n", encoding="utf-8")
print("build: lastmod · " + " · ".join(f"{d} ×{n}" for d, n in sorted(
      __import__("collections").Counter(v["date"] for v in fresh.values()).items(), reverse=True)))
PY
