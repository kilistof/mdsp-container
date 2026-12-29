#!/bin/bash
set -euo pipefail

fail() { echo "$1" >&2; exit 1; }

os=$(uname -s)
case $os in
    Darwin) browser=open; PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/opt/podman/bin" ;;
    Linux)  browser=xdg-open ;;
    *) fail 'This launcher requires macOS or Linux.' ;;
esac
command -v podman >/dev/null || fail 'Install Podman, then restart the launcher.'
command -v "$browser" >/dev/null || fail "Cannot open the browser. $browser is missing."

file="$(dirname "$0")/launcher/image.txt"
[[ -r $file ]] || fail 'Missing launcher/image.txt. Extract the full launcher ZIP.'
image=$(<"$file")
image=${image%$'\r'}
[[ $image =~ ^ghcr\.io/[a-z0-9_-]+/mdsp@sha256:[0-9a-f]{64}$ ]] || fail 'Invalid image.txt.'

work="$HOME/MDSP/work"
mkdir -p "$work"
volume="$work:/workspace"
pm=(podman --remote=false)

if [[ $os == Darwin ]]; then
    machines=$(podman machine list --format '{{.Running}} {{.Default}} {{.Name}}' | LC_ALL=C sort -r)
    read -r running _ name <<< "$machines"
    name=${name%\*}  # Podman marks its default machine with an asterisk.
    # Podman 5 on Intel Macs does not know --update-connection.
    # Detect each command's capabilities rather than guessing by architecture.
    machine_action() {
        local action=$1 help
        shift
        help=$(podman machine "$action" --help)
        if [[ $help == *--update-connection* ]]; then
            podman machine "$action" --update-connection=false "$@"
        else
            podman machine "$action" "$@"
        fi
    }
    if [[ -z $name ]]; then
        name=podman-machine-default
        machine_action init --now
    elif [[ $running != true ]]; then
        machine_action start "$name"
    fi
    pm=(podman --connection "$name")
elif [[ -e /sys/fs/selinux/enforce ]]; then
    volume="$volume:Z"
fi

label="io.mdsp.image=$image"
id=$("${pm[@]}" ps -q --filter 'name=^mdsp$' --filter "label=$label")
stop_mdsp() { "${pm[@]}" stop --ignore "$id" >/dev/null; }
if [[ -z $id ]]; then
    echo 'Starting MDSP. The first download may take several minutes.'
    id=$("${pm[@]}" run -d --rm --name mdsp --label "$label" --pull=missing \
        --userns keep-id:uid=1000,gid=1000 -v "$volume" -p 127.0.0.1::8888 "$image")
    trap stop_mdsp EXIT
fi

address=$("${pm[@]}" port "$id" 8888/tcp)
[[ $address =~ ^127\.0\.0\.1:[0-9]+$ ]] || fail 'Expected a local MDSP port.'

# Use the Python installation inside the container.
token=$("${pm[@]}" exec -i "$id" python - <<'PY'
import os, time
from jupyter_server.serverapp import list_running_servers
from urllib.request import urlopen

if not os.access('/workspace', os.W_OK):
    raise SystemExit('The MDSP work folder is not writable.')
deadline = time.monotonic() + 60
while time.monotonic() < deadline:
    server = next(list_running_servers(), None)
    if server:
        try:
            with urlopen('http://127.0.0.1:8888/api', timeout=2):
                print(server['token'])
            break
        except OSError:
            pass
    time.sleep(1)
else:
    raise SystemExit('JupyterLab did not start within 60 seconds.')
PY
)
[[ $token =~ ^[a-f0-9]+$ ]] || fail 'JupyterLab did not provide a valid login token.'
"$browser" "http://$address/lab?token=$token"
echo "Your workspace is $work"
read -r -p 'Save your files, then press Enter to stop MDSP. '
trap - EXIT
stop_mdsp
