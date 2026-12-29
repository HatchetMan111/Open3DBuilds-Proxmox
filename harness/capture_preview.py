#!/usr/bin/env python3
"""Erzeugt die README-Vorschaubilder (Desktop 1440×900, Mobil 390×844) von
einer laufenden open3dbuilds-Instanz (Workbench mit geladenem Beispiel).

Usage:
  BASE_URL=http://10.120.1.x:8805 OUT_DIR=docs python3 harness/capture_preview.py
"""
from __future__ import annotations

import os
import sys

from PIL import Image
from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:8805").rstrip("/")
OUT_DIR = os.environ.get("OUT_DIR", "docs")
ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist", "--enable-unsafe-swiftshader"]


def optimize(path: str) -> None:
    im = Image.open(path).convert("RGB")
    im.save(path, "PNG", optimize=True)
    if os.path.getsize(path) > 500 * 1024:
        im.quantize(colors=256, method=Image.Quantize.MEDIANCUT).save(path, "PNG", optimize=True)
    print(f"{path}: {os.path.getsize(path) // 1024} KB")


def capture_desktop(browser, out: str) -> None:
    ctx = browser.new_context(viewport={"width": 1440, "height": 900}, locale="en-US")
    page = ctx.new_page()
    page.goto(BASE + "/", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(1200)
    page.get_by_text("Adjustable Phone Stand", exact=False).first.click(timeout=15000)
    page.wait_for_selector("canvas", timeout=25000)
    page.wait_for_timeout(9000)
    page.evaluate("() => { window.scrollTo(0, 1); window.scrollTo(0, 0); }")
    page.wait_for_timeout(500)
    page.screenshot(path=out, full_page=False)
    ctx.close()


def capture_mobile(browser, out: str) -> None:
    ctx = browser.new_context(viewport={"width": 390, "height": 844}, locale="en-US",
                              is_mobile=True, has_touch=True, device_scale_factor=1)
    page = ctx.new_page()
    page.goto(BASE + "/", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(1800)
    page.evaluate("() => { window.scrollTo(0, 1); window.scrollTo(0, 0); }")
    page.wait_for_timeout(500)
    page.screenshot(path=out, full_page=False)
    ctx.close()


def main() -> int:
    os.makedirs(OUT_DIR, exist_ok=True)
    desktop = os.path.join(OUT_DIR, "preview.png")
    mobile = os.path.join(OUT_DIR, "preview-mobile.png")
    with sync_playwright() as pw:
        browser = pw.chromium.launch(args=ARGS)
        capture_desktop(browser, desktop)
        capture_mobile(browser, mobile)
        browser.close()
    optimize(desktop)
    optimize(mobile)
    print("Vorschaubilder erstellt:", desktop, mobile)
    return 0


if __name__ == "__main__":
    sys.exit(main())
