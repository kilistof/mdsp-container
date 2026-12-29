"""Exercise the unmodified release launcher on an isolated Windows Actions runner."""
import base64
import http.cookiejar
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import time
from urllib.request import HTTPCookieProcessor, ProxyHandler, Request, build_opener

launcher = Path("Student files/MDSP-Launcher")
image = (launcher / "launcher/image.txt").read_text().strip()
name = "MDSP-check.ipynb"
saved = Path(os.environ["USERPROFILE"]) / "MDSP/work" / name
machine = "podman-machine-default"
code = """import pandas as pd
import matplotlib.pyplot as plt

data = pd.Series([1, 2, 3])
print("MDSP total", data.sum())
ax = data.plot()
assert list(ax.lines[0].get_ydata()) == list(data)
plt.show()"""


def podman(*args):
    return subprocess.check_output(
        ["podman", "--connection", machine, *args], text=True, timeout=120
    ).strip()


def permissions():
    # The host and Jupyter must see the same live files. Check files from
    # both sides with the exact Ruff command used by the student exercises.
    folder = saved.parent / "permission check"
    folder.mkdir(exist_ok=True)
    (folder / "host.py").write_bytes(b"print(42)\n")
    base = "/workspace/permission check"
    podman("exec", "mdsp", "python3", "-c",
           "from pathlib import Path; Path('permission check/lab.py').write_text('print(43)\\n')")
    assert (folder / "lab.py").read_bytes() == b"print(43)\n"
    files = [base + "/host.py", base + "/lab.py"]
    modes = podman("exec", "mdsp", "stat", "-c", "%a", *files).splitlines()
    print("Windows host and lab file modes", modes)
    assert len(modes) == 2 and all(int(s, 8) & 0o111 == 0 for s in modes)
    print(podman("exec", "mdsp", "python3", "-m", "ruff", "check", "--isolated", *files))


def notebook(total, previous):
    address = podman("port", "mdsp", "8888/tcp")
    assert re.fullmatch(r"127\.0\.0\.1:\d+", address), "Expected a local port"
    url = "http://" + address
    token = json.loads(podman("exec", "mdsp", "jupyter", "server", "list", "--json"))["token"]
    assert token
    print("::add-mask::" + token)
    client = build_opener(ProxyHandler({}), HTTPCookieProcessor(http.cookiejar.CookieJar()))
    with client.open(url + "/lab?token=" + token, timeout=20) as response:
        assert response.geturl().split("?")[0] == url + "/lab"
        assert b"jupyter-config-data" in response.read()
    contents = url + "/api/contents/"
    with client.open(contents, timeout=20) as response:
        assert json.load(response)["type"] == "directory"
    print("Authenticated JupyterLab and verified the session cookie")

    def read():
        with client.open(contents + name, timeout=20) as response:
            return json.load(response)["content"]

    if previous is None:
        doc = {"nbformat": 4, "nbformat_minor": 5, "metadata": {
            "kernelspec": {"name": "python3", "display_name": "Python 3", "language": "python"}
        }, "cells": [{"id": "mdsp", "cell_type": "code", "source": code, "metadata": {},
                     "outputs": [], "execution_count": None}]}
    else:
        assert saved.read_bytes() == previous, "File changed across restart"
        doc = read()
        assert doc["cells"][0]["source"] == code
        doc["cells"][0]["source"] = code.replace("[1, 2, 3]", "[1, 2, 3, 4]")
        print("Reopened the same saved notebook in a new container")

    body = json.dumps({"type": "notebook", "format": "json", "content": doc}).encode()
    req = Request(contents + name, body, {"Authorization": "token " + token,
                  "Content-Type": "application/json"}, method="PUT")
    with client.open(req, timeout=20) as response:
        assert response.status in (200, 201)
    podman("exec", "mdsp", "jupyter", "nbconvert", "--to", "notebook", "--execute",
           "--inplace", name)
    cell = read()["cells"][0]
    assert cell["source"] == doc["cells"][0]["source"] and cell["execution_count"] == 1
    output = cell["outputs"]
    text = "".join(o["text"] for o in output if o.get("name") == "stdout")
    assert text.strip() == f"MDSP total {total}", "Unexpected notebook output"
    png, = [o["data"]["image/png"] for o in output if "image/png" in o.get("data", {})]
    assert base64.b64decode(png).startswith(b"\x89PNG\r\n\x1a\n")
    local = json.loads(saved.read_bytes())["cells"][0]
    assert "".join(local["source"]) == cell["source"] and local["outputs"]
    print(f"{text.strip()} and plot verified on the mounted workspace")
    return int(address.split(":")[1]), saved.read_bytes()


def run(total, previous=None):
    log = Path(f"run-{total}.log")
    with log.open("wb") as stream:
        proc = subprocess.Popen(["cmd.exe", "/d", "/c", "Start-Windows.cmd"], cwd=launcher,
                                stdin=subprocess.PIPE, stdout=stream, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 480
        while True:
            output = log.read_text(errors="replace")
            if "Your workspace is " in output:
                break
            if proc.poll() is not None or "Press any key" in output or time.monotonic() > deadline:
                raise RuntimeError("Launcher failed before reaching the workspace")
            time.sleep(1)
        cid, iid, ref = podman("inspect", "--format",
                               '{{.Id}} {{.Image}} {{index .Config.Labels "io.mdsp.image"}}',
                               "mdsp").split()
        assert ref == image
        permissions()
        if total > 10:
            port = int(podman("port", "mdsp", "8888/tcp").split(":")[-1])
            assert saved.read_bytes() == previous
            result = previous
        else:
            port, result = notebook(total, previous)
    finally:
        if proc.poll() is None:
            proc.communicate(b"\r\n", timeout=90)
        print(re.sub(r"(?i)token=[^\s]+", "token=[redacted]", log.read_text(errors="replace"))[-1600:])
    assert proc.returncode == 0, "Launcher failed to stop"
    assert not podman("ps", "-aq", "--filter", "name=^mdsp$"), "Container remains"
    # The WSL forwarding process can outlive the removed container briefly.
    # Check the original port until it refuses connections. A live Jupyter
    # response after shutdown is a failure even if the port later closes.
    started = time.monotonic()
    attempts = 0
    while True:
        with socket.socket() as sock:
            # Windows can take more than two seconds to return WSAECONNREFUSED.
            sock.settimeout(5)
            status = sock.connect_ex(("127.0.0.1", port))
            if status in (10061, 111):  # WSAECONNREFUSED / ECONNREFUSED
                break
            assert status == 0, f"Unexpected socket error {status}"
            attempts += 1
            try:
                sock.sendall(b"GET /api HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n")
                reply = sock.recv(128)
            except ConnectionError:
                reply = b""
            assert not reply, "Received HTTP data on the former lab port after shutdown"
        assert time.monotonic() - started < 15, "Port still open after 15 seconds"
        time.sleep(0.25)
    print(f"Port refused connections after {time.monotonic()-started:.2f}s "
          f"with {attempts} transient connections")
    assert saved.read_bytes() == result, "Notebook changed during shutdown"
    remaining = subprocess.check_output(["wsl.exe", "-d", machine, "-u", "root", "-e",
                                         "find", "/run", "-maxdepth", "1", "-name", "mdsp-*"])
    assert not remaining.strip(), "Left a session mount behind"
    print("Launcher exited cleanly, container removed, port closed and file preserved")
    return cid, iid, result


if __name__ == "__main__":
    assert not saved.exists(), "Expected a fresh test workspace"
    assert not subprocess.check_output(["podman", "machine", "list", "-q"]).strip()
    print("Testing first launch with no Podman machine")
    first, cached, data = run(6)
    assert podman("image", "inspect", "--format", "{{.Id}}", image) == cached
    second, reused, _ = run(10, data)
    assert first != second and cached == reused, "Expected a new container with the cached image"
    ids = {first, second}
    for counter in range(11, 21):
        current, engine_image, _ = run(counter, saved.read_bytes())
        assert current not in ids and engine_image == cached
        ids.add(current)
    print("12 clean launches and shutdowns on one machine")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print("Windows Server 2025 passed 12 launches with WSL 2, JupyterLab, totals 6 and 10, "
              "plots, persistence, image reuse and shutdown. Desktop interaction was not verified.", file=summary)
