"""Read-only Chrome smoke test in disposable profiles, with external traffic blocked."""
from hashlib import sha256
from urllib.parse import urlsplit
import sys
from playwright.sync_api import sync_playwright, expect


def check(browser, url, expected, width, mode):
    ctx = browser.new_context(viewport=dict(width=width, height=800), has_touch=width < 500,
                              locale="zh-CN", service_workers="block")
    if mode == "denied":
        ctx.add_init_script("""Object.defineProperty(window, 'localStorage', {
            get(){throw new DOMException('blocked', 'SecurityError')}})""")
    p = ctx.new_page()
    errors = []
    p.on("pageerror", lambda e: errors.append(e.name))
    p.on("response", lambda r: errors.append(r.status) if r.status >= 400 else None)

    def route(r):
        u = urlsplit(r.request.url)
        if u.netloc != urlsplit(url).netloc or r.request.method != "GET" or "/api/" in u.path:
            return r.abort()
        return r.continue_()

    p.route("**/*", route)
    p.set_default_timeout(13000)
    res = p.goto(url, wait_until="domcontentloaded", timeout=40000)
    assert res.status == 200 and sha256(res.body()).hexdigest() == expected, "version mismatch"
    timer = p.locator(".site-header .now small")
    expect(timer).to_be_visible()
    expect(timer).not_to_have_text(timer.inner_text())
    title = p.locator("#featured-title")
    expect(title).to_be_visible()
    first = title.inner_text()
    button = p.get_by_role("button", name="随机推荐另一座时钟")
    button.click()
    if mode == "normal":
        expect(title).not_to_have_text(first)
    links = p.eval_on_selector_all("a[href]", """links => [...new Set(links.map(a=>a.pathname)
        .filter(path=>/^\\/[a-z0-9-]+\\/$/.test(path)))]""")
    assert len(links) == 13, links

    def layout():
        assert p.evaluate("""()=>document.documentElement.scrollWidth <= innerWidth+1 &&
            [...document.querySelectorAll('h1, .site-header a, .site-header button')].every(e=>
            !e.clientWidth || e.scrollWidth<=e.clientWidth+2)"""), p.url
    layout()
    for link in links:
        detail = p.goto(url.rstrip("/") + link, wait_until="domcontentloaded", timeout=30000)
        assert detail.status == 200
        expect(p.locator("h1").first).to_be_visible()
        expect(timer).to_be_visible()
        layout()
    assert not errors, errors
    ctx.close()
    print(width, mode, "passed", flush=True)


if __name__ == "__main__":
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="chrome")
        for width, mode in [(320, "denied"), (1366, "normal")]:
            check(browser, sys.argv[1], sys.argv[2], width, mode)
        browser.close()
