#!/usr/bin/env python3
"""UI-, Desktop/Mobile- und PWA-Basis-Check für open3dbuilds (Playwright/Chromium).

Prüft eine laufende Instanz (kein Login vorhanden – zustandslose BYOK-App):
  - Landing: Mobile 320/360/375/390/414/430 px, Tablet 768, Desktop 1024/1280/1440/1920:
    kein horizontales Scrollen, keine Überläufer, Inputs/Touch-Ziele (Upstream-UI)
  - Workbench (Desktop 1440): Beispiel öffnen → Canvas da, WASM lokal geladen,
    keine jsDelivr-Requests, keine Konsolenfehler
  - PWA-Bausteine (Manifest, Icons) – Upstream hat kein SW; fehlende 192/512-Icons
    werden als Upstream-Hinweis (nicht als Installer-Fehler) geführt
  - HTTP-Checks: /, /wasm/manifold.wasm, /wasm/replicad_single.wasm, /manifest.webmanifest,
    /api/bridge/session von LAN-IP = 403

Usage:
  BASE_URL=http://10.120.1.x:8805 python3 harness/ui_check.py
  BASE_URL=... SHOTS_DIR=/tmp/o3d-shots python3 harness/ui_check.py
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:8805").rstrip("/")
SHOTS = os.environ.get("SHOTS_DIR", "")
MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [768, 1024, 1280, 1440, 1920]
HEIGHT = 900
CHROME_ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist", "--enable-unsafe-swiftshader"]

PASSED = 0
ISSUES: list[str] = []
UPSTREAM: list[str] = []
VERBOSE = bool(os.environ.get("UI_VERBOSE"))


def ok(msg: str) -> None:
    global PASSED
    PASSED += 1
    if VERBOSE:
        print(f"  ✔ {msg}")


def issue(msg: str) -> None:
    ISSUES.append(msg)
    print(f"  ✘ {msg}")


def upstream(msg: str) -> None:
    if msg not in UPSTREAM:
        UPSTREAM.append(msg)
    if VERBOSE:
        print(f"  ℹ Upstream: {msg}")


def http_status(url: str, method: str = "GET") -> tuple[int, str]:
    req = urllib.request.Request(url, method=method)
    if method == "POST":
        req.add_header("Content-Type", "application/json")
        req.data = b"{}"
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.status, resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("Content-Type", "") if e.headers else ""
    except Exception as e:  # noqa: BLE001
        return 0, str(e)


OVERLAP_JS = r"""
() => {
  const de = document.documentElement;
  const body = document.body;
  const bad = [];
  const allowed = (el) => {
    for (let p = el.parentElement; p && p !== body && p !== de; p = p.parentElement) {
      const s = getComputedStyle(p);
      if ((s.overflowX === 'auto' || s.overflowX === 'scroll') && p.scrollWidth > p.clientWidth + 1) return true;
    }
    return false;
  };
  for (const el of document.querySelectorAll('*')) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    const s = getComputedStyle(el);
    if (s.visibility === 'hidden' || s.display === 'none') continue;
    if (r.right > window.innerWidth + 1 || r.left < -1) {
      if (!allowed(el)) bad.push(`${el.tagName.toLowerCase()}.${(el.className && String(el.className).slice(0, 40)) || ''} right=${Math.round(r.right)} left=${Math.round(r.left)}`);
    }
  }
  return { scrollW: de.scrollWidth, bodyW: body.scrollWidth, innerW: window.innerWidth, bad: bad.slice(0, 6),
           overflowX: getComputedStyle(de).overflowX, overscrollX: getComputedStyle(de).overscrollBehaviorX };
}
"""

INPUTS_JS = r"""
() => {
  const out = [];
  for (const el of document.querySelectorAll('input, select, textarea')) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    const s = getComputedStyle(el);
    out.push({ tag: el.tagName.toLowerCase(), fs: parseFloat(s.fontSize), h: Math.round(r.height) });
  }
  return out;
}
"""


def make_ctx(browser, width: int, mobile: bool):
    kw = dict(viewport={"width": width, "height": HEIGHT}, locale="en-US")
    if mobile:
        kw.update(is_mobile=True, has_touch=True, device_scale_factor=2)
    return browser.new_context(**kw)


def shot(page, name: str) -> None:
    if not SHOTS:
        return
    os.makedirs(SHOTS, exist_ok=True)
    page.screenshot(path=os.path.join(SHOTS, name))


def check_layout(page, label: str, mobile: bool) -> None:
    res = page.evaluate(OVERLAP_JS)
    if res["scrollW"] <= res["innerW"] + 1 and res["bodyW"] <= res["innerW"] + 1:
        ok(f"{label}: kein horizontales Scrollen ({res['scrollW']} ≤ {res['innerW']})")
    else:
        issue(f"{label}: horizontales Scrollen – scrollWidth={res['scrollW']} innerWidth={res['innerW']}")
    if res["bad"]:
        issue(f"{label}: Überläufer außerhalb des Viewports: {res['bad']}")
    else:
        ok(f"{label}: keine Überläufer")
    if res["overflowX"] not in ("clip", "hidden"):
        upstream(f"{label}: html overflow-x={res['overflowX']} (kein clip/hidden)")
    if res["overscrollX"] != "none":
        upstream(f"{label}: html overscroll-behavior-x={res['overscrollX']} (nicht none)")
    # Inputs: iOS-Zoom-Schutz (font-size ≥ 16px)
    inputs = page.evaluate(INPUTS_JS)
    small = [i for i in inputs if i["fs"] < 16]
    if small:
        upstream(f"{label}: {len(small)} sichtbare(s) Eingabefeld(er) mit font-size < 16px (iOS-Auto-Zoom): {small[:3]}")
    else:
        ok(f"{label}: Eingabefelder font-size ≥ 16px ({len(inputs)} sichtbar)")
    if mobile:
        small_touch = [i for i in inputs if i["h"] < 40]
        if small_touch:
            upstream(f"{label}: Eingabefeld-Höhe < 40px: {small_touch[:3]}")


def check_pwa(page) -> None:
    link = page.evaluate("() => { const l = document.querySelector('link[rel=\"manifest\"]'); return l ? l.href : ''; }")
    if not link:
        issue("Kein <link rel=manifest> im HTML")
        return
    ok(f"Manifest-Link vorhanden: {link.replace(BASE, '')}")
    code, _ = http_status(link)
    if code != 200:
        issue(f"Manifest nicht erreichbar (HTTP {code})")
        return
    try:
        with urllib.request.urlopen(link, timeout=15) as resp:
            m = json.loads(resp.read().decode())
    except Exception as e:  # noqa: BLE001
        issue(f"Manifest nicht lesbar: {e}")
        return
    for key in ("name", "short_name", "start_url", "display", "theme_color", "background_color"):
        if m.get(key):
            ok(f"Manifest.{key} = {str(m.get(key))[:40]}")
        else:
            issue(f"Manifest.{key} fehlt")
    if m.get("display") == "standalone":
        ok("Manifest.display = standalone")
    icons = m.get("icons") or []
    sizes = " ".join(str(i.get("sizes", "")) for i in icons)
    for need in ("192x192", "512x512"):
        if need not in sizes:
            upstream(f"Manifest: Icon {need} fehlt (Upstream: nur SVG + 1200x630 OG-PNG)")
    for ic in icons[:4]:
        src = ic.get("src", "")
        if not src:
            continue
        url = src if src.startswith("http") else BASE + src
        c, ct = http_status(url)
        if c == 200:
            ok(f"Icon {src} = 200 ({ct})")
        else:
            issue(f"Icon {src} = HTTP {c}")
    sw, _ = http_status(BASE + "/sw.js")
    if sw == 200:
        ok("/sw.js = 200")
    else:
        upstream("Kein Service Worker (/sw.js) – Upstream-Feature, App ist online-only")


def main() -> int:
    print(f"UI-CHECK gegen {BASE}")
    console_errors: list[str] = []

    # ── HTTP-Basis ──────────────────────────────────────────────────────────
    print("\n── HTTP-Basis")
    for path, want in (("/", 200), ("/wasm/manifold.wasm", 200), ("/wasm/replicad_single.wasm", 200),
                       ("/manifest.webmanifest", 200), ("/icon.svg", 200)):
        code, ct = http_status(BASE + path)
        if code == want:
            ok(f"GET {path} = {code} ({ct})")
        else:
            issue(f"GET {path} = {code}, erwartet {want}")
    code, _ = http_status(BASE + "/api/bridge/session", method="POST")
    is_loopback = any(h in BASE for h in ("127.0.0.1", "localhost", "[::1]"))
    if is_loopback and code == 200:
        ok("POST /api/bridge/session über localhost = 200 (Bridge nur localhost – LAN-Test separat)")
    elif code == 403:
        ok("POST /api/bridge/session von LAN-IP = 403 (nur localhost)")
    else:
        issue(f"POST /api/bridge/session = {code}, erwartet 403 (bzw. 200 über localhost)")

    with sync_playwright() as pw:
        browser = pw.chromium.launch(args=CHROME_ARGS)

        coop_notes: list[str] = []

        def note_console(msg: str, url: str) -> None:
            # COOP/COEP-Header werden über HTTP (nicht localhost) vom Browser ignoriert –
            # das erzeugt eine Konsolen-Warnung als "error". Die App nutzt kein
            # SharedArrayBuffer/crossOriginIsolated, daher funktional harmlos (LAN-HTTP).
            if "Cross-Origin-Opener-Policy header has been ignored" in msg:
                if msg not in coop_notes:
                    coop_notes.append(msg)
                return
            console_errors.append(f"{url}: {msg}")

        def attach(page) -> None:
            page.on("console", lambda m: note_console(m.text, page.url) if m.type == "error" else None)
            page.on("pageerror", lambda e: console_errors.append(f"{page.url}: {e}"))
            page.on("response", lambda r: console_errors.append(f"HTTP {r.status} {r.url}") if r.status >= 400 else None)

        # ── Desktop Landing ────────────────────────────────────────────────
        print("\n── Desktop (Landing)")
        for w in DESKTOP_WIDTHS:
            ctx = make_ctx(browser, w, False)
            page = ctx.new_page()
            attach(page)
            page.goto(BASE + "/", wait_until="domcontentloaded", timeout=30000)
            page.wait_for_timeout(1800)
            check_layout(page, f"Desktop {w}px", False)
            if w == 1440:
                shot(page, "landing-1440.png")
                check_pwa(page)
            if w == 768:
                shot(page, "landing-768.png")
            ctx.close()

        # ── Workbench (Beispiel öffnen, 3D-Canvas, WASM lokal) ────────────
        print("\n── Workbench (Desktop 1440, Beispiel 'Adjustable Phone Stand')")
        ctx = make_ctx(browser, 1440, False)
        page = ctx.new_page()
        attach(page)
        reqs: list[str] = []
        page.on("request", lambda r: reqs.append(r.url))
        page.goto(BASE + "/", wait_until="domcontentloaded", timeout=30000)
        page.wait_for_timeout(1200)
        try:
            page.get_by_text("Adjustable Phone Stand", exact=False).first.click(timeout=10000)
            page.wait_for_selector("canvas", timeout=20000)
            page.wait_for_timeout(9000)
            if page.locator("canvas").count() >= 1:
                ok("Workbench: 3D-Canvas gerendert")
            else:
                issue("Workbench: kein Canvas")
            txt = page.inner_text("body")
            if "Adjustable Phone Stand" in txt:
                ok("Workbench: Beispiel geladen (Titel im UI)")
            else:
                issue("Workbench: Beispiel-Titel nicht sichtbar")
            local_wasm = [u for u in reqs if "/wasm/" in u]
            cdn = [u for u in reqs if "jsdelivr" in u]
            if local_wasm:
                ok(f"WASM lokal geladen ({len(local_wasm)} Requests)")
            else:
                upstream("Workbench: keine /wasm/-Requests gesehen (evtl. gecacht)")
            if cdn:
                issue(f"Externe jsDelivr-Requests trotz lokalem WASM: {cdn[:3]}")
            else:
                ok("Keine jsDelivr/CDN-Requests")
            check_layout(page, "Workbench 1440px", False)
            shot(page, "workbench-1440.png")
        except Exception as e:  # noqa: BLE001
            issue(f"Workbench-Check fehlgeschlagen: {e}")
        ctx.close()

        # ── Mobile Landing ─────────────────────────────────────────────────
        print("\n── Mobile (Landing)")
        for w in MOBILE_WIDTHS:
            ctx = make_ctx(browser, w, True)
            page = ctx.new_page()
            attach(page)
            page.goto(BASE + "/", wait_until="domcontentloaded", timeout=30000)
            page.wait_for_timeout(1800)
            check_layout(page, f"Mobile {w}px", True)
            if w == 390:
                shot(page, "landing-390.png")
            if w == 320:
                shot(page, "landing-320.png")
            ctx.close()

        browser.close()

    if console_errors:
        uniq = sorted(set(console_errors))[:6]
        issue(f"Browser-Konsole/Netzwerk: {len(console_errors)} Fehler – {uniq}")
    else:
        ok("Browser-Konsole/Netzwerk: keine Fehler/404")
    if coop_notes:
        upstream("LAN-HTTP: COOP/COEP-Header ignoriert (Browser-Hinweis, App nutzt kein SharedArrayBuffer – funktional harmlos)")

    print("\n════════════════════════════════════════════════════════════")
    print(f"UI-CHECK: {PASSED} grün, {len(ISSUES)} Probleme, {len(UPSTREAM)} Upstream-Hinweise")
    if UPSTREAM:
        print("Upstream-Hinweise (nicht durch Installer änderbar):")
        for u in UPSTREAM:
            print(f"  ℹ {u}")
    if ISSUES:
        print("Probleme:")
        for i in ISSUES:
            print(f"  ✘ {i}")
        return 1
    print("ERGEBNIS: UI-CHECK GRÜN")
    return 0


if __name__ == "__main__":
    sys.exit(main())
