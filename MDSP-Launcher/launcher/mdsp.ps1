$ErrorActionPreference = 'Stop'
$podman = Get-Command podman.exe -CommandType Application -ErrorAction SilentlyContinue
if (!$podman) { throw 'Install Podman for Windows, then restart the launcher.' }

$connection = @()
function Invoke-Podman {
    & $podman @connection @args
    if ($LASTEXITCODE -ne 0) { throw "Podman $($args[0]) failed (exit $LASTEXITCODE)." }
}

$image = [string](Get-Content -LiteralPath "$PSScriptRoot\image.txt" -Raw -ErrorAction SilentlyContinue)
$image = $image.Trim()
if ($image -cnotmatch '^ghcr\.io/[a-z0-9_-]+/mdsp@sha256:[0-9a-f]{64}$') {
    throw 'Missing or invalid image.txt. Download the launcher for your course edition.'
}
$work = Join-Path $env:USERPROFILE 'MDSP\work'
[void][IO.Directory]::CreateDirectory($work)

$machines = Invoke-Podman machine list --format json | Out-String | ConvertFrom-Json
$vm = $machines | Sort-Object Running, Default -Descending | Select-Object -First 1
if (!$vm) {
    $name = 'podman-machine-default'
    Invoke-Podman machine init --now --update-connection=false
} else {
    $name = $vm.Name
    if (!$vm.Running) { Invoke-Podman machine start --update-connection=false $name }
}
$connection = @('--connection', $name)

# WSL's default Windows drive mount presents regular files as executable.
# Give this session its own view of just MDSP\work. No drive-wide remount,
# metadata writes, chmod, changes to Windows ACLs or persistent WSL settings.
function Invoke-Guest {
    & wsl.exe --distribution $name --user root --exec @args
    if ($LASTEXITCODE -ne 0) { throw "Cannot prepare the MDSP workspace in WSL 2 (exit $LASTEXITCODE)." }
}

$mount = $null
$mounted = $false
$label = "io.mdsp.image=$image"
$id = Invoke-Podman ps -q --filter 'name=^mdsp$' --filter "label=$label"
# A failed reconnect must leave the original session running.
$stop = !$id
try {
    if (!$id) {
        Write-Host 'Starting MDSP. The first download may take several minutes.'
        # The connected engine reports the owner used by keep-id. SSH
        # session output is not a reliable source of numeric IDs on Windows.
        $engine = (Invoke-Podman info --format json | Out-String | ConvertFrom-Json).host
        if ($engine.security.rootless -eq $true) {
            $uid = [string]($engine.idMappings.uidmap | Where-Object { $_.container_id -eq 0 }).host_id
            $gid = [string]($engine.idMappings.gidmap | Where-Object { $_.container_id -eq 0 }).host_id
        } elseif ($engine.security.rootless -eq $false) {
            $uid = $gid = '0'
        } else {
            throw 'Podman did not report its user namespace.'
        }
        if ($uid -notmatch '^[0-9]+$' -or $gid -notmatch '^[0-9]+$') {
            throw 'Podman did not report the workspace owner.'
        }
        $target = '/run/mdsp-' + [guid]::NewGuid().ToString('N')
        Invoke-Guest /usr/bin/mkdir -m 0700 $target
        $mount = $target
        Invoke-Guest /usr/bin/mount -t drvfs $work $mount -o "uid=$uid,gid=$gid,fmask=0133,dmask=0022"
        $mounted = $true
        $id = Invoke-Podman run -d --rm --name mdsp --label $label --pull=missing `
            --userns 'keep-id:uid=1000,gid=1000' -v "$($mount):/workspace" `
            -p 127.0.0.1::8888 $image
    }

    Invoke-Podman exec $id test -w /workspace
    $address = Invoke-Podman port $id 8888/tcp
    if ("$address" -notmatch '^127\.0\.0\.1:\d+$') { throw 'Expected a local MDSP port.' }
    $url = "http://$address"
    $deadline = (Get-Date).AddSeconds(60)
    while ($true) {
        try {
            $api = Invoke-RestMethod "$url/api" -UseBasicParsing -TimeoutSec 2 -MaximumRedirection 0
            if ($api.version) { break }
        } catch {}
        if ((Get-Date) -gt $deadline) { throw 'JupyterLab did not start within 60 seconds.' }
        Start-Sleep -Seconds 1
    }

    $server = Invoke-Podman exec $id jupyter server list --json | ConvertFrom-Json
    if (!$server.token) { throw 'JupyterLab did not provide a login token.' }
    Start-Process "$url/lab?token=$([Uri]::EscapeDataString($server.token))"
    Write-Host "Your workspace is $work"
    $null = Read-Host 'Save your files, then press Enter to stop MDSP'
    $stop = $true
} finally {
    try {
        if ($stop -and $id) { Invoke-Podman stop --ignore $id | Out-Null }
    } finally {
        if ($mounted) { Invoke-Guest /usr/bin/umount $mount }
        if ($mount) { Invoke-Guest /usr/bin/rmdir $mount }
    }
}
