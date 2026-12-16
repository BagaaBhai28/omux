param([string]$Installer = (Get-ChildItem "$PSScriptRoot/../preview/*-setup.exe").FullName)

$ErrorActionPreference = 'Stop'
$registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Omux'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Omux.lnk'
if ((Test-Path $registry) -or (Test-Path $shortcut)) {
    throw 'Run the upgrade check from a disposable Windows account without Omux installed.'
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('Omux upgrade ' + [char]233 + ' ' + [guid]::NewGuid())
$install = Join-Path $root 'Existing installation'
$uninstaller = Join-Path $install 'Uninstall Omux.exe'
$exe = Join-Path $install 'Omux.exe'
$project = Join-Path $root 'Project'
$appData = Join-Path $root 'Workspace data'
$layout = Join-Path $appData 'workspace-v1.json'
$payload = Join-Path $root 'Payload'
$manifest = Join-Path $root 'fixture-manifest.nsh'
$candidateVersion = (Get-Content -LiteralPath "$PSScriptRoot/../package.json" -Raw | ConvertFrom-Json).version
$compiler = if ($env:MAKENSIS) { $env:MAKENSIS } else { 'makensis.exe' }
$app = $null

function New-FixtureInstaller([string]$Filename, [switch]$FailActivation) {
    $setup = Join-Path $root $Filename
    $version = if ($FailActivation) { '0.0.0-preview.1' } else { '0.0.0-preview.0' }
    Set-Content -LiteralPath (Join-Path $payload 'resources/app/package.json') -Value "{`"version`":`"$version`"}"
    $defines = @("/DPAYLOAD_FILES=$payload\*", "/DMANIFEST=$manifest", "/DOUTPUT=$setup", "/DVERSION=$version")
    if ($FailActivation) { $defines += '/DOMUX_TEST_FAIL_ACTIVATION' }
    & $compiler @defines "$PSScriptRoot/../installer/omux.nsi" | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "NSIS failed to compile $Filename." }
    return $setup
}

function Invoke-Setup([string]$Setup, [string]$Stage, [int]$ExpectedExit = 0, [switch]$Fresh) {
    $arguments = if ($Fresh) { "/S /D=$install" } else { '/S' }
    $process = Start-Process -FilePath $Setup -ArgumentList $arguments -PassThru
    if (-not $process.WaitForExit(120000)) {
        taskkill.exe /F /T /PID $process.Id | Out-Null
        throw "$Stage timed out."
    }
    if ($process.ExitCode -ne $ExpectedExit) {
        throw "$Stage exited with $($process.ExitCode), expected $ExpectedExit."
    }
}

function Assert-Registration([string]$Stage) {
    $entry = Get-ItemProperty -LiteralPath $registry
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    if ($entry.InstallLocation -ne $install -or $entry.DisplayVersion -ne $candidateVersion -or
        $link.TargetPath -ne $exe -or $entry.UninstallString -ne ('"' + $uninstaller + '"')) {
        throw "$Stage did not preserve the correct installation path, version, and registration."
    }
}

try {
    New-Item -ItemType Directory -Path $project, $appData, (Join-Path $payload 'resources/app') | Out-Null
    Set-Content -LiteralPath (Join-Path $payload 'Omux.exe') -Value 'Previous app fixture'
    @'
!macro RemoveOmuxPayload ROOT
  Delete "${ROOT}\Omux.exe"
  Delete "${ROOT}\resources\app\package.json"
  RMDir "${ROOT}\resources\app"
  RMDir "${ROOT}\resources"
!macroend
'@ | Set-Content -LiteralPath $manifest
    $previous = New-FixtureInstaller 'previous-setup.exe'
    $faulty = New-FixtureInstaller 'interrupted-setup.exe' -FailActivation

    $tab = [guid]::NewGuid().ToString()
    $left = [guid]::NewGuid().ToString()
    $right = [guid]::NewGuid().ToString()
    @{
        version = 1; folder = $project; active = $tab
        tabs = @(@{ id = $tab; active = $right; tree = @{
            axis = 'columns'; ratio = 0.55
            first = @{ id = $left; profile = 'powershell' }
            second = @{ id = $right; profile = 'cmd' }
        } })
    } | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM -LiteralPath $layout
    $workspaceHash = (Get-FileHash -LiteralPath $layout).Hash

    Invoke-Setup $previous 'Prior fixture installation' -Fresh
    Set-Content -LiteralPath (Join-Path $install 'keep.txt') -Value 'Unrecognized file'
    Invoke-Setup $Installer 'Closed-app upgrade using the registered location'
    Assert-Registration 'Closed-app upgrade'
    if (-not (Get-ChildItem -Path "$root/Omux.setup-*/previous/keep.txt")) {
        throw 'The upgrade discarded an unrecognized file from the prior installation.'
    }
    $exeHash = (Get-FileHash -LiteralPath $exe).Hash

    Invoke-Setup $faulty 'Induced activation failure' -ExpectedExit 3
    Assert-Registration 'Activation rollback'
    if ((Get-FileHash -LiteralPath $exe).Hash -ne $exeHash -or (Get-FileHash -LiteralPath $layout).Hash -ne $workspaceHash) {
        throw 'Activation rollback changed the installed executable or workspace data.'
    }

    # Use a profile with a missing project so the running app can exit without a live-session prompt.
    $runningData = Join-Path $root 'Running app data'
    New-Item -ItemType Directory -Path $runningData | Out-Null
    $runningLayout = Get-Content -LiteralPath $layout -Raw | ConvertFrom-Json
    $runningLayout.folder = Join-Path $root 'Missing project'
    $runningLayout | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM -LiteralPath (Join-Path $runningData 'workspace-v1.json')
    $env:OMUX_USER_DATA_DIR = $runningData
    $stdout = Join-Path $root 'running.log'
    $stderr = Join-Path $root 'running.err'
    $app = Start-Process -FilePath $exe -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Select-String -LiteralPath $stdout -SimpleMatch 'Desktop page loaded; window shown.' -Quiet)) {
        if ($app.HasExited -or (Get-Date) -ge $deadline) { throw 'Omux did not open for the running-app check.' }
        Start-Sleep -Milliseconds 100
    }
    $beforeCancel = (Get-FileHash -LiteralPath $layout).Hash
    Invoke-Setup $faulty 'Silent setup while Omux is running' -ExpectedExit 2
    Assert-Registration 'Running-app cancellation'
    if ($app.HasExited -or (Get-FileHash -LiteralPath $exe).Hash -ne $exeHash -or
        (Get-FileHash -LiteralPath $layout).Hash -ne $beforeCancel) {
        throw 'Cancelling setup stopped the app or changed the executable or workspace data.'
    }
    $app.Refresh()
    if (-not $app.CloseMainWindow() -or -not $app.WaitForExit(30000)) {
        throw 'The app did not close normally after the running-app check.'
    }
    $env:OMUX_USER_DATA_DIR = $appData
    $env:OMUX_VERIFY_RESTORE = '1'
    $env:OMUX_VERIFY_RECOVERY = '0'
    $app = Start-Process -FilePath $exe -ArgumentList '--verify-preview' -PassThru `
        -RedirectStandardOutput (Join-Path $root 'restore.log') -RedirectStandardError (Join-Path $root 'restore.err')
    if (-not $app.WaitForExit(120000) -or $app.ExitCode -ne 0) { throw 'The upgraded preview failed to reopen its workspace.' }
    $report = Get-Content -LiteralPath (Join-Path $appData 'restore-check.json') -Raw | ConvertFrom-Json
    if (-not $report.restored -or $report.recovered) { throw 'The upgraded preview did not restore the saved split.' }
    $hostPath = Join-Path $install 'resources/omux-node.exe'
    $probe = Join-Path $root 'hold-host.cjs'
    $ready = Join-Path $root 'host-ready'
    Set-Content -LiteralPath $probe -Value "require('node:fs').writeFileSync(process.argv[2], 'ready'); setInterval(() => {}, 1000);"
    $helper = Start-Process -FilePath $hostPath -ArgumentList ('"{0}" "{1}"' -f $probe, $ready) -PassThru
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        while (-not (Test-Path -LiteralPath $ready)) {
            if ($helper.HasExited -or [DateTime]::UtcNow -ge $deadline) { throw 'The terminal helper did not start.' }
            Start-Sleep -Milliseconds 100
        }
        # Run the uninstaller directly to read its exit code instead of the NSIS copy launcher’s.
        $attempt = Start-Process -FilePath $uninstaller -ArgumentList "/S _?=$install" -PassThru -Wait
        if ($attempt.ExitCode -ne 1) {
            throw "Uninstall with a running terminal helper exited with $($attempt.ExitCode), expected 1."
        }
        if ($helper.HasExited -or -not (Test-Path -LiteralPath $hostPath) -or
            (Get-FileHash -LiteralPath $exe).Hash -ne $exeHash) {
            throw 'Uninstall changed the installation or stopped the terminal helper.'
        }
        Assert-Registration 'Running-helper uninstall cancellation'
    } finally {
        if (-not $helper.HasExited) { Stop-Process -Id $helper.Id -Force }
        $null = $helper.WaitForExit(5000)
    }
    Write-Host 'PASS: closed-app upgrade, activation rollback, running-app cancellation, workspace restore, and running-helper uninstall cancellation.'
} catch {
    Get-ChildItem -LiteralPath $root -Include '*.log', '*.err' -File -Recurse | ForEach-Object {
        Get-Content -LiteralPath $_.FullName
    }
    throw
} finally {
    if ($app -and -not $app.HasExited) { taskkill.exe /F /T /PID $app.Id | Out-Null }
    if (Test-Path -LiteralPath $uninstaller) {
        Start-Process -FilePath $uninstaller -ArgumentList '/S' -Wait
    }
    if ((Test-Path $registry) -or (Test-Path $shortcut) -or (Test-Path -LiteralPath $exe)) {
        throw 'The disposable installation was not removed.'
    }
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
