#!/usr/bin/env python3
"""Automated SEO & GEO Quality Gate for https://dictazero.mykkai.com/"""
import json
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parent.parent
SITE = ROOT / "site"
BASE_URL = "https://dictazero.mykkai.com"

errors = []


def read_version() -> str:
    txt = (ROOT / "VERSION").read_text(encoding="utf-8")
    m = re.search(r"^VERSION=([^\s]+)", txt, re.M)
    return m.group(1) if m else ""


def page_url(html_path: pathlib.Path) -> str:
    rel = html_path.relative_to(SITE).as_posix()
    if rel == "index.html":
        return BASE_URL + "/"
    if rel.endswith("/index.html"):
        return BASE_URL + "/" + rel[: -len("index.html")]
    return BASE_URL + "/" + rel


def main() -> int:
    ver = read_version()
    html_files = sorted(
        p for p in SITE.rglob("*.html") if not p.name.startswith("google")
    )
    if not html_files:
        errors.append("No HTML pages found under site/")

    expected_urls = set()
    for p in html_files:
        rel = p.relative_to(ROOT).as_posix()
        txt = p.read_text(encoding="utf-8")
        url = page_url(p)
        expected_urls.add(url)

        # 1. Title
        titles = re.findall(r"<title>(.*?)</title>", txt, re.S)
        if len(titles) != 1 or not titles[0].strip():
            errors.append(f"{rel}: expected exactly 1 non-empty <title>, found {len(titles)}")

        # 2. Meta description
        desc_m = re.search(r'<meta\s+name="description"\s+content="([^"]+)"', txt)
        if not desc_m or len(desc_m.group(1).strip()) < 30:
            errors.append(f"{rel}: missing or too-short meta description")

        # 3. Canonical matches exact URL
        can_m = re.search(r'<link\s+rel="canonical"\s+href="([^"]+)"', txt)
        if not can_m or can_m.group(1) != url:
            errors.append(f"{rel}: canonical={can_m.group(1) if can_m else 'missing'} != {url}")

        # 4. Single H1
        h1s = re.findall(r"<h1[\s>]", txt)
        if len(h1s) != 1:
            errors.append(f"{rel}: expected exactly 1 <h1>, found {len(h1s)}")

        # 5. Valid JSON-LD
        ld_blocks = re.findall(
            r'<script\s+type="application/ld\+json">\s*(.*?)\s*</script>', txt, re.S
        )
        if not ld_blocks:
            errors.append(f"{rel}: missing JSON-LD structured data")
        for idx, blk in enumerate(ld_blocks, 1):
            try:
                json.loads(blk)
            except json.JSONDecodeError as exc:
                errors.append(f"{rel}: invalid JSON-LD block #{idx}: {exc}")

    # 6. Sitemap 100% coverage
    sm_path = SITE / "sitemap.xml"
    if not sm_path.exists():
        errors.append("site/sitemap.xml missing")
    else:
        tree = ET.parse(sm_path)
        ns = {"sm": "http://www.sitemaps.org/schemas/sitemap/0.9"}
        sm_urls = {el.text.strip() for el in tree.findall(".//sm:url/sm:loc", ns) if el.text}
        missing_in_sm = expected_urls - sm_urls
        extra_in_sm = sm_urls - expected_urls
        if missing_in_sm:
            errors.append(f"sitemap.xml missing pages: {sorted(missing_in_sm)}")
        if extra_in_sm:
            errors.append(f"sitemap.xml contains non-existent pages: {sorted(extra_in_sm)}")

    # 7. GEO files (llms.txt, llms-full.txt, robots.txt, feed.xml)
    for geo_file in ["llms.txt", "llms-full.txt"]:
        gp = SITE / geo_file
        if not gp.exists():
            errors.append(f"site/{geo_file} missing")
        else:
            gt = gp.read_text(encoding="utf-8")
            if ver and f"v{ver}" not in gt:
                errors.append(f"site/{geo_file} missing current version v{ver}")
            for kw in ("言说输入法", "DictaZero", "言出法随"):
                if kw not in gt:
                    errors.append(f"site/{geo_file} missing brand entity token: {kw}")

    robots = (SITE / "robots.txt").read_text(encoding="utf-8")
    for token in ["Sitemap:", "GPTBot", "ClaudeBot", "PerplexityBot"]:
        if token not in robots:
            errors.append(f"site/robots.txt missing {token}")

    if not (SITE / "feed.xml").exists():
        errors.append("site/feed.xml missing")

    if errors:
        for e in errors:
            print(f"  ✗ [SEO/GEO] {e}", file=sys.stderr)
        return 1

    print(
        f"  ✓ SEO/GEO audit passed: {len(html_files)} pages, 100% sitemap parity, valid JSON-LD, llms.txt & llms-full.txt synced on v{ver}."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
