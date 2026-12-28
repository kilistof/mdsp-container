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
PY
SH

echo "MDSP image passed: $image"
