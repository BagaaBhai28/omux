param(
    [string]$Installer = (Get-ChildItem "$PSScriptRoot/../preview/*-setup.exe").FullName
)

$ErrorActionPreference = 'Stop'
if (-not $Installer -or -not (Test-Path -LiteralPath $Installer -PathType Leaf)) {
    throw 'Build one Windows preview installer before running this check.'
}
$registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Omux'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Omux.lnk'
if ((Test-Path $registry) -or (Test-Path $shortcut)) {
    throw 'Run the installer check from a disposable Windows account without Omux installed.'
}

$directory = Join-Path ([IO.Path]::GetTempPath()) ('Omux Preview ' + [char]233 + ' ' + [guid]::NewGuid())
$install = Join-Path $directory 'Install'
$project = Join-Path $directory 'Project'
$data = Join-Path $directory 'App Data'
$layout = Join-Path $data 'workspace-v1.json'
$backup = "$layout.bak"
$uninstaller = Join-Path $install 'Uninstall Omux.exe'
$report = Join-Path (Split-Path $Installer) 'windows-verification.json'

function Invoke-InstalledPreview([string]$Executable, [string]$LogName) {
    $program = Start-Process -FilePath $Executable -ArgumentList '--verify-preview' -PassThru `
        -RedirectStandardOutput "$directory/$LogName.out.log" -RedirectStandardError "$directory/$LogName.err.log"
    if (-not $program.WaitForExit(120000)) {
        taskkill.exe /F /T /PID $program.Id
        throw "The installed app did not finish $LogName in 120 seconds."
    }
    $program.ExitCode
}

function Test-InstalledPreview([string]$Executable, [string]$Record) {
    $exitCode = Invoke-InstalledPreview $Executable $Record
    if ($exitCode -ne 0 -or -not (Test-Path (Join-Path $data $Record))) {
        throw "The installed app failed $Record (exit $exitCode)."
    }
    Get-Content (Join-Path $data $Record) -Raw | ConvertFrom-Json
}

New-Item -ItemType Directory -Path $project, $data | Out-Null
Set-Content -LiteralPath (Join-Path $project 'omux-preview-probe.txt') -Value 'project directory check'
$tab = [guid]::NewGuid().ToString()
$pane = [guid]::NewGuid().ToString()
$wslTab = [guid]::NewGuid().ToString()
$wslPane = [guid]::NewGuid().ToString()
@{
    version = 1
    folder = $project
    active = $tab
    tabs = @(
        @{ id = $tab; active = $pane; tree = @{ id = $pane; profile = 'powershell' } }
        @{ id = $wslTab; active = $wslPane; tree = @{ id = $wslPane; profile = "wsl:Omux missing $wslPane" } }
    )
} | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM -LiteralPath $layout

try {
    # NSIS requires /D to be last and the path unquoted, including spaces.
    $setup = Start-Process -FilePath $Installer -ArgumentList "/S /D=$install" -PassThru -Wait
    if ($setup.ExitCode -ne 0) { throw "Installer exited with $($setup.ExitCode)." }
    if (-not (Test-Path $shortcut) -or -not (Test-Path $registry)) {
        throw 'The per-user Start menu or uninstall entry is missing.'
    }
    $registration = Get-ItemProperty $registry
    if ($registration.InstallLocation -ne $install) { throw 'Windows registered a different installation directory.' }
    $shell = New-Object -ComObject WScript.Shell
    $executable = $shell.CreateShortcut($shortcut).TargetPath
    if ($executable -ne (Join-Path $install 'Omux.exe')) { throw 'The Start menu shortcut points at the wrong executable.' }

    $env:OMUX_USER_DATA_DIR = $data
    $env:OMUX_VERIFY_RESTORE = '0'
    $env:OMUX_VERIFY_RECOVERY = '0'
    $first = Test-InstalledPreview $executable 'preview-check.json'
    if ($first.localPreview -ne $true) { throw 'The local web preview smoke test did not pass.' }
    $env:OMUX_VERIFY_RESTORE = '1'
    $restored = Test-InstalledPreview $executable 'restore-check.json'
    if ($first.arch -ne 'x64' -or -not $restored.restored) { throw 'Expected x64 and a restored workspace.' }
    if (-not (Test-Path -LiteralPath $backup -PathType Leaf)) { throw 'The app did not preserve a workspace backup.' }
    if ((Get-FileHash -LiteralPath $layout).Hash -ne (Get-FileHash -LiteralPath $backup).Hash) {
        throw 'The workspace backup does not match the saved recovery fixture.'
    }
    Set-Content -Encoding utf8NoBOM -LiteralPath $layout -Value '{'
    $env:OMUX_VERIFY_RECOVERY = '1'
    $recovered = Test-InstalledPreview $executable 'recover-check.json'
    if (-not $recovered.restored -or -not $recovered.recovered) { throw 'Expected recovery from the previous workspace layout.' }

    # Leave one local shell in the workspace so the failure also exercises native shutdown.
    $failureData = Join-Path $directory 'Startup Failure Data'
    New-Item -ItemType Directory -Path $failureData | Out-Null
    $missingPane = [guid]::NewGuid().ToString()
    $missingProfile = "wsl:Omux missing $missingPane"
    @{
        version = 1
        folder = $project
        active = $tab
        tabs = @(@{
            id = $tab
            active = $pane
            tree = @{
                axis = 'columns'
                ratio = 0.5
                first = @{ id = $pane; profile = 'powershell' }
                second = @{ id = $missingPane; profile = $missingProfile }
            }
        })
    } | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM -LiteralPath (Join-Path $failureData 'workspace-v1.json')
    $env:OMUX_USER_DATA_DIR = $failureData
    $env:OMUX_VERIFY_RECOVERY = '0'
    $failureExit = Invoke-InstalledPreview $executable 'startup-failure'
    $failureError = Get-Content -LiteralPath "$directory/startup-failure.err.log" -Raw
    $failureOutput = Get-Content -LiteralPath "$directory/startup-failure.out.log" -Raw
    if ($failureExit -ne 1 -or (Test-Path -LiteralPath (Join-Path $failureData 'restore-check.json'))) {
        throw "Expected the unavailable shell to fail the smoke test (exit $failureExit)."
    }
    if ($failureError -notlike "*Shell startup failed for $missingProfile.*This WSL distribution is unavailable*") {
        throw 'The startup failure log did not identify the failed shell and its error.'
    }
    if ($failureOutput -notlike '*All terminals closed.*') {
        throw 'The app did not complete terminal shutdown after the startup failure.'
    }
    Write-Host '[Omux installer check] Startup failure reported and terminals closed.'
    $env:OMUX_USER_DATA_DIR = $data

    if (@(Get-CimInstance Win32_Process -Filter "Name = 'Omux.exe'" | Where-Object { $_.ExecutablePath -eq $executable }).Count) {
        throw 'Omux processes remain after the installed app exits.'
    }

    # Allow the detached host to release its ConPTY library after the last client exits.
    $hostPath = Join-Path $install 'resources/omux-node.exe'
    $deadline = [DateTime]::UtcNow.AddSeconds(8)
    while (Get-Process -Name 'omux-node' -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $hostPath }) {
        if ([DateTime]::UtcNow -ge $deadline) { throw 'Terminal helper still active after explicit shutdown.' }
        Start-Sleep -Milliseconds 200
    }
    $uninstall = Start-Process -FilePath $uninstaller -ArgumentList '/S' -PassThru -Wait
    if ($uninstall.ExitCode -ne 0 -or (Test-Path $shortcut) -or (Test-Path $registry) -or (Test-Path $executable)) {
        throw 'Uninstall did not remove the installed app and its per-user entries.'
    }
    if (-not (Test-Path -LiteralPath $layout) -or -not (Test-Path -LiteralPath $backup)) { throw 'Uninstall removed workspace data.' }
    $os = Get-CimInstance Win32_OperatingSystem
    @{
        os = $os.Caption; build = $os.BuildNumber; architecture = $first.arch
        electron = $first.electron; installed = $true; restored = $true; uninstalled = $true
        recoveredWorkspace = $recovered.recovered
        localWebPreview = $first.localPreview
        startupFailureVerified = $true
        preservedWorkspace = $true; signing = (Get-AuthenticodeSignature -FilePath $Installer).Status.ToString()
        installer = (Split-Path -Leaf $Installer); sha256 = (Get-FileHash -LiteralPath $Installer).Hash
        commit = $env:GITHUB_SHA; runId = $env:GITHUB_RUN_ID
    } | ConvertTo-Json | Set-Content -Encoding utf8NoBOM -LiteralPath $report
} catch {
    Get-ChildItem -LiteralPath $directory -Filter '*.log' | ForEach-Object {
        Write-Host $_.Name
        Get-Content -LiteralPath $_.FullName
    }
    throw
} finally {
    if (Test-Path $uninstaller) { Start-Process -FilePath $uninstaller -ArgumentList '/S' -Wait }
    try { Remove-Item -LiteralPath $directory -Recurse -Force }
    catch { Write-Warning "Installer cleanup failed in $directory. $_" }
}
