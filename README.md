# MDSP container and launcher

JupyterLab, Python and Quarto for **Managing Data Science Projects**.

## Students

Install [Podman](https://podman.io/docs/installation). Use WSL 2 on Windows. For Intel Macs use the [5.8.11 Intel installer](https://github.com/podman-container-tools/podman/releases/download/v5.8.11/podman-installer-macos-amd64.pkg). Under **Releases**, download `MDSP-Launcher.zip` for your course edition and extract the entire folder.

| System | Start JupyterLab from the extracted folder |
| --- | --- |
| Windows | Double-click `Start-Windows.cmd` |
| macOS | Double-click `Start-MDSP.command` |
| Linux | Run `bash Start-MDSP.command` in a terminal |

Save your work and stop the previous launcher before switching to [v1.0.3](https://github.com/kilistof/mdsp-container/releases/tag/v1.0.3). Extract the complete ZIP into a fresh folder. Keep your existing work folder. In JupyterLab open **Terminal** and run `python3 --version` and `quarto --version` to check the course tools.

The Windows launcher mounts just the course folder inside its WSL 2 Podman machine for the session. It reads the user and group from the connected Podman engine to keep repeated starts reliable. Files appear as ordinary data files and directories remain accessible. This leaves the drive settings and Windows permissions intact. The Mac launcher checks for supported machine options before using them. A physical Apple silicon classroom test is still needed.

Your JupyterLab workspace is the `MDSP/work` directory in your home folder. Save your work, then press **Enter** in the launcher window to stop JupyterLab.

## Maintainers

Build and test from the repository root in a POSIX shell.

```sh
podman build -t localhost/mdsp:test image
./test-image.sh localhost/mdsp:test
```

After editing [pyproject.toml](image/pyproject.toml), run `uv lock --project image` with the uv version in the [Containerfile](image/Containerfile). Commit [uv.lock](image/uv.lock) with the change.

The image test opens a JupyterLab terminal and checks the course commands in the login shell. Direct container commands use a different startup path.

To publish a tested commit, push a new unused semantic version tag. Keep existing release tags unchanged.

[GitHub Actions](.github/workflows/image.yml) tests AMD64 and ARM64, publishes the image to GHCR and attaches `MDSP-Launcher.zip` to the release. Only the ZIP’s copy of [image.txt](MDSP-Launcher/launcher/image.txt) gets the release digest.

If the first image is private, [make the GHCR package public](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility) and rerun only the `launcher` job.
