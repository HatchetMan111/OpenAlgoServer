#!/usr/bin/env python3
"""Mobiler UI-Check für OpenAlgo (Playwright/Chromium).

Prüft eine laufende Instanz bei 320 / 360 / 375 / 390 / 414 / 430 px auf den
öffentlichen Seiten (/setup, /login, /):
  - kein horizontales Scrollen (scrollWidth ≤ innerWidth, scrollX bleibt 0)
  - html/body: overflow-x clip (oder hidden, ohne Scrollfläche),
    overscroll-behavior-x none
  - innere horizontale Scroller: overscroll-behavior-x contain
  - sichtbare Eingabefelder ≥ 16px Schrift (kein iOS-Safari-Auto-Zoom)
  - sichtbare Touch-Ziele (Buttons/Links/Eingaben) ≥ 40px hoch
  - keine JS-Fehler auf der Seite
Screenshots (optional) landen in $SHOTS_DIR.

Usage:
  BASE_URL=http://10.120.1.50:8080 SHOTS_DIR=/tmp/openalgo-shots python3 harness/ui_check.py
"""

from __future__ import annotations

import json
import os
import sys

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:8080").rstrip("/")
SHOTS = os.environ.get("SHOTS_DIR", "")
WIDTHS = [320, 360, 375, 390, 414, 430]
ROUTES = [
    ("setup", "/setup"),
    ("login", "/login"),
    ("home", "/"),
]

CHECK_JS = r"""
() => {
  const iw = window.innerWidth;
  const de = document.documentElement;
  const body = document.body;
  const out = {
    iw,
    scrollWidth: de.scrollWidth,
    bodyScrollWidth: body ? body.scrollWidth : 0,
    scrollX: 0,
    htmlOverflowX: getComputedStyle(de).overflowX,
    htmlOverscrollX: getComputedStyle(de).overscrollBehaviorX,
    bodyOverflowX: body ? getComputedStyle(body).overflowX : "",
    smallInputs: [],
    overflowing: [],
    smallTargets: [],
    badScrollers: [],
    text: document.title || "",
  };
  window.scrollTo(200, 0);
  out.scrollX = window.scrollX;

  const visible = (el) => {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) return false;
    const cs = getComputedStyle(el);
    return cs.visibility !== "hidden" && cs.display !== "none" && parseFloat(cs.opacity) > 0;
  };

  const inHorizontalScroller = (el) => {
    let p = el.parentElement;
    while (p && p !== body) {
      const cs = getComputedStyle(p);
      if ((cs.overflowX === "auto" || cs.overflowX === "scroll") && p.scrollWidth > p.clientWidth + 1) {
        return p;
      }
      p = p.parentElement;
    }
    return null;
  };

  for (const el of document.querySelectorAll("input, select, textarea")) {
    if (!visible(el)) continue;
    if (el.type === "checkbox" || el.type === "radio" || el.type === "hidden") continue;
    const fs = parseFloat(getComputedStyle(el).fontSize);
    if (fs < 16) out.smallInputs.push({ id: el.id, name: el.name, type: el.type, fontSize: fs });
  }

  const seenTargets = new Set();
  for (const el of document.querySelectorAll("button, a[href], input, select, textarea, [role='button']")) {
    if (!visible(el)) continue;
    if (el.type === "checkbox" || el.type === "radio" || el.type === "hidden") continue;
    const r = el.getBoundingClientRect();
    if (r.height < 40) {
      const key = (el.tagName + "|" + (el.id || "") + "|" + (el.textContent || "").trim().slice(0, 30)).slice(0, 80);
      if (seenTargets.has(key)) continue;
      seenTargets.add(key);
      out.smallTargets.push({ tag: el.tagName, id: el.id, text: (el.textContent || "").trim().slice(0, 40), h: Math.round(r.height) });
    }
  }

  const seenOver = new Set();
  for (const el of document.querySelectorAll("body *")) {
    if (!visible(el)) continue;
    if (inHorizontalScroller(el)) continue;
    const r = el.getBoundingClientRect();
    if (r.right > iw + 1 || r.left < -1) {
      const cls = typeof el.className === "string" ? el.className.slice(0, 80) : "";
      const key = el.tagName + "|" + cls + "|" + Math.round(r.left) + "|" + Math.round(r.right);
      if (seenOver.has(key)) continue;
      seenOver.add(key);
      if (out.overflowing.length < 25) {
        out.overflowing.push({ tag: el.tagName, cls, left: Math.round(r.left), right: Math.round(r.right), w: Math.round(r.width) });
      }
    }
  }

  for (const el of document.querySelectorAll("body *")) {
    if (!visible(el)) continue;
    const cs = getComputedStyle(el);
    if ((cs.overflowX === "auto" || cs.overflowX === "scroll") && el.scrollWidth > el.clientWidth + 1) {
      if (cs.overscrollBehaviorX !== "contain" && cs.overscrollBehaviorX !== "none") {
        const cls = typeof el.className === "string" ? el.className.slice(0, 60) : "";
        if (out.badScrollers.length < 10) out.badScrollers.push({ tag: el.tagName, cls, overscroll: cs.overscrollBehaviorX });
      }
    }
  }
  return out;
}
"""

ISSUES: list[str] = []


def check_route(browser, label: str, path: str) -> None:
    url = f"{BASE}{path}"
    for width in WIDTHS:
        ctx = browser.new_context(
            viewport={"width": width, "height": 844},
            is_mobile=True,
            has_touch=True,
            device_scale_factor=3,
        )
        page = ctx.new_page()
        js_errors: list[str] = []
        page.on("pageerror", lambda err: js_errors.append(str(err)))
        try:
            for attempt in range(2):
                try:
                    page.goto(url, wait_until="domcontentloaded", timeout=60000)
                    break
                except Exception:
                    if attempt == 1:
                        raise
                    page.wait_for_timeout(1500)
            page.wait_for_timeout(1800)
            try:
                page.wait_for_selector("input, main, #root *", timeout=15000)
            except Exception:
                pass
            page.wait_for_timeout(600)
            data = page.evaluate(CHECK_JS)
        except Exception as exc:  # noqa: BLE001
            msg = f"{label}@{width}px: Navigation/Render fehlgeschlagen: {exc}"
            ISSUES.append(msg)
            print(f"✘ {msg}")
            ctx.close()
            continue

        probs: list[str] = []
        if data["scrollWidth"] > data["iw"] + 0.5 or data["bodyScrollWidth"] > data["iw"] + 0.5:
            probs.append(f"overflow (scrollWidth={data['scrollWidth']}/{data['bodyScrollWidth']}, iw={data['iw']})")
        if data["scrollX"] != 0:
            probs.append(f"scrollX={data['scrollX']}")
        if data["htmlOverflowX"] not in ("clip", "hidden"):
            probs.append(f"html overflow-x={data['htmlOverflowX']}")
        if data["htmlOverscrollX"] != "none":
            probs.append(f"html overscroll-behavior-x={data['htmlOverscrollX']}")
        if data["smallInputs"]:
            probs.append(f"Inputs <16px: {data['smallInputs'][:5]}")
        if data["overflowing"]:
            probs.append(f"Überläufer: {data['overflowing'][:5]}")
        if data["badScrollers"]:
            probs.append(f"Scroller ohne contain: {data['badScrollers'][:5]}")
        if data["smallTargets"]:
            probs.append(f"Touch-Ziele <40px: {data['smallTargets'][:6]}")

        state = "OK" if not probs else "PROBLEM"
        print(f"{'✔' if not probs else '✘'} {label}@{width}px: {state} (title={data['text']!r}, "
              f"scrollWidth={data['scrollWidth']}, html.overflowX={data['htmlOverflowX']}, "
              f"overscrollX={data['htmlOverscrollX']}, inputs<16={len(data['smallInputs'])}, "
              f"overflowing={len(data['overflowing'])}, smallTargets={len(data['smallTargets'])})")
        for p in probs:
            print(f"    - {p}")
            ISSUES.append(f"{label}@{width}px: {p}")
        if js_errors:
            print(f"    - JS-Fehler: {js_errors[:3]}")
            ISSUES.append(f"{label}@{width}px: JS-Fehler {js_errors[:3]}")

        if SHOTS and width in (320, 390):
            os.makedirs(SHOTS, exist_ok=True)
            shot = os.path.join(SHOTS, f"{label}-{width}.png")
            try:
                page.screenshot(path=shot, full_page=False)
            except Exception as exc:  # noqa: BLE001
                print(f"    (Screenshot fehlgeschlagen: {exc})")
        ctx.close()


def main() -> int:
    print(f"UI-Check gegen {BASE} – Breiten {WIDTHS}")
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        for label, path in ROUTES:
            check_route(browser, label, path)
        browser.close()
    print()
    if ISSUES:
        print(f"ERGEBNIS: {len(ISSUES)} Probleme")
        print(json.dumps(ISSUES[:40], ensure_ascii=False, indent=2))
        return 1
    print("ERGEBNIS: 0 Probleme bei allen Breiten und Seiten")
    return 0


if __name__ == "__main__":
    sys.exit(main())
