"""Save the rail-rag Grafana dashboard for one time window as PNG files, for the README.

Needs a running cluster with monitoring and, in another shell:
  kubectl --context kind-rail-k8s -n monitoring port-forward svc/kps-grafana 3000:80
Usage:
  uv run --with playwright==1.63.0 python scripts/screenshot.py <start-unix> <end-unix> [out-dir]
(first time only: uv run --with playwright==1.63.0 playwright install chromium)
admin/admin is the local-only password set in observability/kube-prometheus-stack-values.yaml.
"""

import base64
import pathlib
import sys

from playwright.sync_api import sync_playwright

GRAFANA = "http://localhost:3000"


def main() -> None:
    start, end = int(sys.argv[1]), int(sys.argv[2])
    out = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else "docs/images")
    out.mkdir(parents=True, exist_ok=True)
    url = (f"{GRAFANA}/d/rail-rag/rail-rag?orgId=1&from={start * 1000}&to={end * 1000}"
           "&kiosk&theme=light")
    auth = "Basic " + base64.b64encode(b"admin:admin").decode()
    with sync_playwright() as p:
        browser = p.chromium.launch()
        # Tall enough for every row, so Grafana renders all panels without scrolling.
        page = browser.new_page(viewport={"width": 1600, "height": 1850},
                                extra_http_headers={"Authorization": auth})
        page.goto(url, wait_until="networkidle", timeout=90_000)
        page.wait_for_timeout(8_000)  # let the panels draw
        page.screenshot(path=out / "dashboard.png")
        browser.close()
    print(out / "dashboard.png")


if __name__ == "__main__":
    main()
