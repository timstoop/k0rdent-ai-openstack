"""Screenshots of the Run:ai UI for the test results.

Usage: shots.py <base url> <ip> <spki sha256 b64[,...]> <out dir> <name=path|name=https://url> [...]
Login user from SHOTS_USER, password from SHOTS_PASSWORD (env only, never on disk).
TLS: the server certificate is pinned by its SPKI hash (computed by the caller after a verified
curl/openssl check against the site CA), so no blanket certificate bypass.
"""
import os
import sys
import tempfile
import time
from urllib.parse import urlparse

from playwright.sync_api import sync_playwright


def main():
    base, ip, spki, out = sys.argv[1:5]
    pages = [a.split("=", 1) for a in sys.argv[5:]]
    host = urlparse(base).hostname
    os.makedirs(out, exist_ok=True)
    user, pw = os.environ["SHOTS_USER"], os.environ["SHOTS_PASSWORD"]
    # The Run:ai host and its tool hosts (*.<host>, host-based tool URLs) all resolve to the ingress IP; the site
    # zone resolves only inside the site network. spki may hold several comma-separated pins.
    args = [f"--host-resolver-rules=MAP {host} {ip}, MAP *.{host} {ip}",
            f"--ignore-certificate-errors-spki-list={spki}"]
    with sync_playwright() as p, tempfile.TemporaryDirectory() as prof:
        ctx = p.chromium.launch_persistent_context(prof, headless=True, args=args,
                                                   viewport={"width": 1600, "height": 1000})
        page = ctx.new_page()
        page.goto(base, wait_until="networkidle", timeout=60000)
        if page.locator("input[type=password]").count():
            page.locator("input[type=email], input[name=username], input[type=text]").first.fill(user)
            page.locator("input[type=password]").first.fill(pw)
            btn = page.locator("button[type=submit], input[type=submit], #kc-login")
            if btn.count():
                btn.first.click()
            else:
                page.locator("input[type=password]").first.press("Enter")
            page.wait_for_load_state("networkidle", timeout=60000)
            time.sleep(3)
            if page.locator("input[type=password]").count():
                page.screenshot(path=os.path.join(out, "login-failed.png"))
                sys.exit("shots: login FAILED (password field still shown)")
        print(f"shots: logged in, at {urlparse(page.url).path}", flush=True)
        for name, path in pages:
            try:
                if path.startswith("nav:"):  # nav:Organization>Projects clicks menu entries by their text
                    page.goto(base, wait_until="networkidle", timeout=60000)
                    for label in path[4:].split(">"):
                        page.get_by_text(label, exact=True).first.click(timeout=15000)
                        page.wait_for_load_state("networkidle", timeout=60000)
                        time.sleep(1)
                    print(f"shots: {name} {path} landed on {urlparse(page.url).path}", flush=True)
                elif path.startswith("https://"):  # a full URL, for example a host-based tool URL
                    page.goto(path, wait_until="networkidle", timeout=60000)
                else:
                    page.goto(base.rstrip("/") + path, wait_until="networkidle", timeout=60000)
                time.sleep(4)
                f = os.path.join(out, f"{name}.png")
                page.screenshot(path=f, full_page=True)
                print(f"shots: {name} {path} -> {f}", flush=True)
            except Exception as e:  # keep going, one bad page must not lose the rest
                print(f"shots: {name} {path} FAILED {type(e).__name__}: {str(e)[:200]}", flush=True)
        ctx.close()


if __name__ == "__main__":
    main()
