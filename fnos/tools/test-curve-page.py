"""Exercise the single-speaker page and per-output calibration in Chromium (pip install playwright)."""
import json
import os
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from urllib.parse import urlparse

from playwright.sync_api import expect, sync_playwright


def main():
    devices = [
        {"id": name, "name": name, "enabled": name == "Living room",
         "gain_db": 0, "delay_ms": 0, "sample_rate": 0,
         "curve": {"kind": "balanced", "points": []}}
        for name in ("Living room", "HDMI", "Study", "USB")
    ]
    repo = Path(__file__).resolve().parents[2]
    handler = partial(SimpleHTTPRequestHandler, directory=repo / "fnos/frontend")
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as playwright:
        Thread(target=server.serve_forever, daemon=True).start()
        browser = playwright.chromium.launch(executable_path=os.getenv("CHROMIUM"))
        page = browser.new_page(viewport={"width": 390, "height": 760})

        output_edits = []
        curve_edits = []
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))

        def api(route):
            request = route.request
            path = urlparse(request.url).path
            if path == "/api/calibration" and request.method == "PUT":
                edit = json.loads(request.post_data)
                curve_edits.append(edit)
                for item in edit.get("devices", []):
                    next(d for d in devices if d["id"] == item["id"])["curve"] = item["curve"]
                route.fulfill(json={"ok": True, "devices": devices})
            elif path == "/api/outputs" and request.method == "PUT":
                edit = request.post_data_json
                output_edits.append(edit)
                devices[:] = edit["audio"]["devices"]
                route.fulfill(json={"audio": edit["audio"]})
            elif path == "/api/config":
                route.fulfill(json={"audio": {
                    "devices": devices, "global_attenuation_percent": 100, "muted": False}})
            elif path == "/api/status":
                route.fulfill(json={"receiver_name": "NAS", "current_source": None,
                                    "protocols": {}, "media": {}, "player_commands": []})
            elif path == "/api/devices":
                route.fulfill(json={"devices": []})
            else:
                route.fulfill(json={})

        page.route("**/api/**", api)
        page.route("**/player/fnos-mark.png",
                   lambda route: route.fulfill(path=repo / "flutter/web/fnos-mark.png"))
        page.route("**/player/assets/assets/fonts/MiSansUI.ttf",
                   lambda route: route.fulfill(path=repo / "flutter/assets/fonts/MiSansUI.ttf"))
        root = f"http://127.0.0.1:{server.server_port}/"
        page.route("**/player/index.html*", lambda route: route.fulfill(body="<html></html>", content_type="text/html"))
        for old, new in [("#/overview", "player/index.html"), ("#/settings", "player/index.html"),
                         ("#/receive", "player/index.html"), ("#/unknown", "player/index.html"),
                         ("#/audio", "speakers.html"), ("#/curve", "speakers.html")]:
            page.goto(root + "index.html" + old)
            fragment = {"#/audio":"#speaker", "#/curve":"#curve"}.get(old, "")
            expect(page).to_have_url(root + new + fragment)
            expect(page.locator(".main-nav, #page-overview, #page-audio")).to_have_count(0)
        for old in ["js/main.js", "js/page-audio.js", "js/page-receive.js", "js/page-settings.js", "style.css"]:
            assert page.request.get(root + old).status == 404

        page.goto(root + "speakers.html")
        select = page.locator("#output-select")
        expect(select).to_have_value("Living room")
        expect(page.locator("#output-enable")).to_be_checked()
        select.select_option("Study")
        expect(page.locator("#output-enable")).to_be_checked()
        page.locator("#output-delay").fill("123")
        page.locator("#output-delay").press("Tab")
        with page.expect_navigation(wait_until="load"):
            page.locator("#outputs-save").click()
        expect(page.locator("#outputs-save")).to_be_disabled()
        assert [d["id"] for d in devices if d["enabled"]] == ["Study"], devices
        assert next(d for d in devices if d["id"] == "Study")["delay_ms"] == 123
        assert not errors, errors

        expect(page.locator("#room-label")).to_have_text("Study")
        expect(page.locator("#curve-label")).to_have_text("Study")
        expect(page.locator("#editor")).to_be_visible()
        probe = page.locator("#probe")
        lens = page.locator(".probe-lens")
        expect(lens).to_be_visible()
        page.wait_for_function("document.querySelector('.probe-lens').style.getPropertyValue('--surface-lens').includes('url')")
        probe.press("Home")
        expect(probe).to_have_value("0")
        before = lens.bounding_box()
        probe.press("End")
        expect(probe).to_have_value("100")
        expect(page.locator("#readout")).to_contain_text("100%")
        assert lens.bounding_box()["x"] > before["x"] + 80
        assert "url(" in lens.evaluate("e=>getComputedStyle(e).backdropFilter")
        page.evaluate("fpSetEffects(false)")
        page.reload()
        expect(lens).to_be_hidden()
        expect(probe).to_have_css("opacity", "1")
        page.evaluate("fpSetEffects(true)")
        page.reload()
        page.get_by_role("button", name="柔和", exact=True).click()
        page.locator("#save").click()
        expect(page.locator("#save-state")).to_contain_text("已保存")
        assert curve_edits and curve_edits[-1]["devices"][0]["id"] == "Study"
        assert [d["id"] for d in devices if d["curve"]["kind"] == "soft"] == ["Study"], devices
        page.reload()
        expect(page.get_by_role("button", name="柔和", exact=True)).to_have_attribute("aria-pressed", "true")

        # Switching the bound speaker reloads the page with that speaker's curve.
        page.locator("#output-select").select_option("HDMI")
        with page.expect_navigation(wait_until="load"):
            page.locator("#outputs-save").click()
        expect(page.locator("#curve-label")).to_have_text("HDMI")
        expect(page.get_by_role("button", name="均衡", exact=True)).to_have_attribute("aria-pressed", "true")

        # With no speaker bound the curve editor stays hidden.
        for device in devices:
            device["enabled"] = False
        page.goto(root + "speakers.html")
        expect(page.locator("#editor")).to_be_hidden()
        expect(page.locator("#curve-note")).to_contain_text("请先")
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        browser.close()


if __name__ == "__main__":
    main()
