from __future__ import annotations

import json
from pathlib import Path

from playwright.sync_api import sync_playwright


ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "submission" / "evidence"
OUT.mkdir(parents=True, exist_ok=True)


def wait_for_status(page, text: str) -> None:
    page.wait_for_function(
        "expected => document.querySelector('#status-text')?.textContent.includes(expected)",
        arg=text,
        timeout=30_000,
    )


def metric(page: str, selector: str) -> str:
    return page.locator(selector).inner_text().strip()


with sync_playwright() as p:
    browser = p.chromium.launch(headless=True)
    page = browser.new_page(viewport={"width": 1440, "height": 1000}, device_scale_factor=1)
    console_errors: list[str] = []
    page_errors: list[str] = []
    page.on("console", lambda message: console_errors.append(message.text) if message.type == "error" else None)
    page.on("pageerror", lambda error: page_errors.append(str(error)))

    page.goto("http://127.0.0.1:28654", wait_until="networkidle")
    wait_for_status(page, "正常写入实验完成")
    normal = {
        "samples": metric(page, "#kpi-samples"),
        "chunks": metric(page, "#kpi-chunks"),
        "compression": metric(page, "#kpi-ratio"),
        "p95": metric(page, "#kpi-p95"),
        "wal_frames": metric(page, "#kpi-frames"),
    }
    assert normal["samples"] == "180", normal
    assert normal["chunks"] == "2", normal
    assert normal["compression"] != "—", normal
    assert normal["p95"] != "—", normal
    assert float(normal["p95"].split()[0]) < 1000, normal
    assert normal["wal_frames"] == "180", normal

    page.locator('[data-preset="crash"]').click()
    wait_for_status(page, "恢复完成")
    crash = {
        "samples": metric(page, "#kpi-samples"),
        "stopped_reason": metric(page, "#kpi-stop"),
        "timeline_entries": page.locator("#timeline li").count(),
        "compare_samples": page.locator("#compare-body tr").nth(0).inner_text(),
    }
    assert crash["samples"] == "239", crash
    assert crash["stopped_reason"] == "truncated frame payload", crash
    assert crash["timeline_entries"] == 4, crash
    page.screenshot(path=str(OUT / "recovery-lab-desktop.png"), full_page=True)

    page.locator('[data-preset="corrupt"]').click()
    wait_for_status(page, "恢复完成")
    corrupt = {
        "samples": metric(page, "#kpi-samples"),
        "stopped_reason": metric(page, "#kpi-stop"),
        "wal_summary": metric(page, "#wal-summary"),
    }
    assert corrupt["samples"] == "179", corrupt
    assert corrupt["stopped_reason"] == "frame CRC mismatch", corrupt

    page.set_viewport_size({"width": 390, "height": 844})
    page.wait_for_timeout(250)
    overflow = page.evaluate("document.documentElement.scrollWidth - window.innerWidth")
    assert overflow <= 1, f"mobile horizontal overflow: {overflow}"
    page.screenshot(path=str(OUT / "recovery-lab-mobile.png"), full_page=True)

    assert not console_errors, console_errors
    assert not page_errors, page_errors
    print("browser smoke: 3 passed")
    print(json.dumps({
        "normal": normal,
        "crash": crash,
        "corrupt": corrupt,
        "mobile_overflow_px": overflow,
        "console_errors": console_errors,
        "page_errors": page_errors,
        "screenshots": [
            str(OUT / "recovery-lab-desktop.png"),
            str(OUT / "recovery-lab-mobile.png"),
        ],
    }, ensure_ascii=False, indent=2))
    browser.close()
