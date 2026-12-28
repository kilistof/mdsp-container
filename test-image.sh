#!/bin/sh
set -eu

image=${1:?Usage: ./test-image.sh IMAGE}
cid=$(podman run -d --pull=never --network=none "$image")
trap 'podman rm -f "$cid" >/dev/null' EXIT

podman exec -i "$cid" sh -eux <<'SH'
test "$(id -u)" -ne 0
test "$PWD" = /workspace
uv sync --project "$HOME" --locked --check --offline
jupyter nbconvert --version
pytest --version
ruff --version

cat > check.qmd <<'QMD'
---
jupyter: python3
---

```{python}
import pandas as pd
import matplotlib.pyplot as plt

data = pd.Series([1, 2, 3])
print("MDSP total", data.sum())
data.plot()
plt.show()
```
QMD
quarto render check.qmd --to html,typst --quiet
grep -q 'MDSP total 6' check.html
test "$(head -c 5 check.pdf)" = '%PDF-'

python - <<'PY'
from urllib.request import Request, urlopen
from jupyter_server.serverapp import list_running_servers

token = next(list_running_servers())["token"]
assert token
req = Request("http://127.0.0.1:8888/lab", headers={"Authorization": "token " + token})
with urlopen(req, timeout=10) as response:
    assert response.status == 200 and response.url == req.full_url
print("JupyterLab responded")

# Exercise the same terminal service the JupyterLab launcher uses. A plain
# podman exec retains the image PATH and cannot catch login-shell failures.
import json
from urllib.parse import quote
from websocket import create_connection

base = "http://127.0.0.1:8888"
headers = {"Authorization": "token " + token}
with urlopen(Request(base + "/api/terminals", data=b"{}", headers=headers), timeout=10) as resp:
    name = quote(json.load(resp)["name"], safe="")
try:
    ws = create_connection("ws://127.0.0.1:8888/terminals/websocket/" + name,
                           header=headers, timeout=45)
    try:
        assert json.loads(ws.recv())[0] == "setup"
        commands = (
            'test "$PWD" = /workspace && '
            'python3 --version && python -m pytest --version && '
            'ruff --version && quarto --version'
        )
        # Split the sentinel so the PTY echo cannot be mistaken for a result.
        ws.send(json.dumps(["stdin", commands + "; printf '\\nMDSP_%s=%s\\n' STATUS $?\n"]))
        output = ""
        while "MDSP_STATUS=" not in output:
            event, data = json.loads(ws.recv())
            assert event != "disconnect", "Terminal disconnected"
            if event == "stdout":
                output += data
        print(output)
        assert "MDSP_STATUS=0" in output, "Course commands failed in JupyterLab terminal"
    finally:
        ws.close()
finally:
    close = Request(base + "/api/terminals/" + name, headers=headers, method="DELETE")
    with urlopen(close, timeout=10):
        pass
PY
SH

echo "MDSP image passed: $image"
