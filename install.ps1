# Installs the xlauncher program with what it needs, then XLauncher on the iPhone. In PowerShell:
#   irm https://raw.githubusercontent.com/Xmilon/XLauncher/main/install.ps1 | iex
# On Linux, install.sh does the same.
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue' # Windows PowerShell downloads many times slower while it draws its bar
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    # The one thing it needs: Apple's USB driver and service, which iTunes and Apple Devices bring too.
    function Test-Apple { try { (New-Object Net.Sockets.TcpClient).Connect('127.0.0.1', 27015); $true } catch { $false } }
    if (-not (Test-Apple)) {
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'Install iTunes from https://www.apple.com/itunes/, then run this again.' }
        Write-Host "Installing Apple's USB driver"
        winget install --exact --id Apple.AppleMobileDeviceSupport --accept-package-agreements --accept-source-agreements
        for ($i = 0; $i -lt 15 -and -not (Test-Apple); $i++) { Start-Sleep 2 }
        if (-not (Test-Apple)) { throw "Apple's USB service did not start. Restart Windows, then run this again." }
    }

    $folder = Join-Path $env:LOCALAPPDATA 'Programs\xlauncher'
    $exe = Join-Path $folder 'xlauncher.exe'
    New-Item -ItemType Directory -Force $folder | Out-Null
    Write-Host 'Downloading xlauncher'
    Invoke-WebRequest -UseBasicParsing 'https://github.com/Xmilon/XLauncher/releases/latest/download/xlauncher-windows-x86_64.exe' -OutFile "$exe.new"
    Move-Item -Force "$exe.new" $exe
    $path = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($path -split ';') -notcontains $folder) { [Environment]::SetEnvironmentVariable('Path', "$path;$folder".TrimStart(';'), 'User') }
    $env:Path += ";$folder"
    & $exe install
}
