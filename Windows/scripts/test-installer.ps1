param(
    [string]$Installer = (Get-ChildItem "$PSScriptRoot/../preview/*-setup.exe").FullName,
    [string]$BaselineInstaller,
    [string]$BaselineRevision
)

$ErrorActionPreference = 'Stop'
if (-not $Installer -or -not (Test-Path -LiteralPath $Installer -PathType Leaf)) {
    throw 'Build one Windows preview installer before running this check.'
}
$candidateVersion = (Get-Content -LiteralPath "$PSScriptRoot/../package.json" -Raw | ConvertFrom-Json).version
$candidateHash = (Get-FileHash -LiteralPath $Installer).Hash
if ($BaselineInstaller) {
    $baselineFile = Get-Item -LiteralPath $BaselineInstaller
    if ($baselineFile.PSIsContainer -or $baselineFile.Name -notmatch '^omux-windows-x64-(.+)-setup\.exe$') {
        throw 'Supply a versioned Windows preview installer as the upgrade baseline.'
    }
    $baselineVersion = $Matches[1]
    $baselineHash = (Get-FileHash -LiteralPath $baselineFile.FullName).Hash
    $checksumPattern = '^([a-fA-F0-9]{64})  ' + [regex]::Escape($baselineFile.Name) + '$'
    $checksum = @(Select-String -LiteralPath (Join-Path $baselineFile.DirectoryName 'SHA256SUMS.txt') -Pattern $checksumPattern)
    if ($checksum.Count -ne 1 -or $checksum[0].Matches[0].Groups[1].Value -ne $baselineHash) {
        throw 'The upgrade baseline checksum does not match SHA256SUMS.txt.'
    }
    if ($BaselineRevision -notmatch '^[0-9a-fA-F]{40}$' -or $baselineVersion -eq $candidateVersion -or $baselineHash -eq $candidateHash) {
        throw 'The upgrade requires distinct installer versions and a full baseline source revision.'
    }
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
$report = Join-Path (Split-Path $Installer) 'windows-verification.json'

function Invoke-InstalledPreview([string]$Executable, [string]$LogName, [string]$DataPath) {
    $env:OMUX_USER_DATA_DIR = $DataPath
    $program = Start-Process -FilePath $Executable -ArgumentList '--verify-preview' -PassThru `
        -RedirectStandardOutput "$directory/$LogName.out.log" -RedirectStandardError "$directory/$LogName.err.log"
    if (-not $program.WaitForExit(120000)) {
        taskkill.exe /F /T /PID $program.Id
        throw "The installed app did not finish $LogName in 120 seconds."
    }
    $program.ExitCode
}

function Test-InstalledPreview([string]$Executable, [string]$Record, [string]$DataPath, [string]$LogName = $Record) {
    $exitCode = Invoke-InstalledPreview $Executable $LogName $DataPath
    if ($exitCode -ne 0 -or -not (Test-Path (Join-Path $DataPath $Record))) {
        throw "The installed app failed $Record (exit $exitCode)."
    }
    if (@(Get-CimInstance Win32_Process -Filter "Name = 'Omux.exe'" | Where-Object { $_.ExecutablePath -eq $Executable }).Count) {
        throw "Omux processes remain after $Record."
    }
    Get-Content (Join-Path $DataPath $Record) -Raw | ConvertFrom-Json
}

function New-PreviewWorkspace([string]$ProjectPath, [string]$DataPath, [switch]$IncludeMissingWSL) {
    New-Item -ItemType Directory -Path $ProjectPath, $DataPath | Out-Null
    Set-Content -LiteralPath (Join-Path $ProjectPath 'omux-preview-probe.txt') -Value 'project directory check'
    $tab = [guid]::NewGuid().ToString()
    $pane = [guid]::NewGuid().ToString()
    $tabs = @(@{ id = $tab; active = $pane; tree = @{ id = $pane; profile = 'powershell' } })
    if ($IncludeMissingWSL) {
        $wslTab = [guid]::NewGuid().ToString()
        $wslPane = [guid]::NewGuid().ToString()
        $tabs += @{ id = $wslTab; active = $wslPane; tree = @{ id = $wslPane; profile = "wsl:Omux missing $wslPane" } }
    }
    @{
        version = 1
        folder = $ProjectPath
        active = $tab
        tabs = $tabs
    } | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM -LiteralPath (Join-Path $DataPath 'workspace-v1.json')
}

function Install-Preview([string]$SetupPath, [string]$InstallPath) {
    # NSIS requires /D to be last and the path unquoted, including spaces.
    $setup = Start-Process -FilePath $SetupPath -ArgumentList "/S /D=$InstallPath" -PassThru
    if (-not $setup.WaitForExit(120000)) {
        taskkill.exe /F /T /PID $setup.Id | Out-Null
        throw 'The installer did not exit in 120 seconds.'
    }
    if (($setup.ExitCode -shr 16) -eq 13) {
        $code = $setup.ExitCode -band 0xffff
        $reason = [ComponentModel.Win32Exception]::new($code).Message
        throw "Could not move the previous installation (Windows error $code). $reason"
    }
    if ($setup.ExitCode -ne 0) { throw "Installer exited with $($setup.ExitCode)." }
}

function Get-RegisteredPreview([string]$InstallPath, [string]$Version) {
    if (-not (Test-Path $shortcut) -or -not (Test-Path $registry)) {
        throw 'The per-user Start menu or uninstall entry is missing.'
    }
    $registration = Get-ItemProperty $registry
    if ($registration.InstallLocation -ne $InstallPath) { throw 'Windows registered a different installation directory.' }
    if ($registration.DisplayVersion -ne $Version) { throw 'The registered display version does not match the expected version.' }
    $uninstaller = Join-Path $InstallPath 'Uninstall Omux.exe'
    if ($registration.UninstallString -ne ('"' + $uninstaller + '"') -or -not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
        throw 'The uninstall entry points at the wrong executable.'
    }
    $shell = New-Object -ComObject WScript.Shell
    $executable = $shell.CreateShortcut($shortcut).TargetPath
    if ($executable -ne (Join-Path $InstallPath 'Omux.exe') -or -not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        throw 'The Start menu shortcut points at the wrong executable.'
    }
    $package = Get-Content -LiteralPath (Join-Path $InstallPath 'resources/app/package.json') -Raw | ConvertFrom-Json
    if ($package.version -ne $Version) { throw 'The installed app version does not match the expected version.' }
    return $executable
}

function Uninstall-Preview([string]$InstallPath) {
    # Allow the host to release ConPTY after the last preview client exits.
    $hostPath = [IO.Path]::GetFullPath((Join-Path $InstallPath 'resources/omux-node.exe'))
    $deadline = [DateTime]::UtcNow.AddSeconds(8)
    while (Get-Process -Name 'omux-node' -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $hostPath }) {
        if ([DateTime]::UtcNow -ge $deadline) { throw 'Terminal helper still active after explicit shutdown.' }
        Start-Sleep -Milliseconds 200
    }
    $uninstaller = Join-Path $InstallPath 'Uninstall Omux.exe'
    $uninstall = Start-Process -FilePath $uninstaller -ArgumentList '/S' -PassThru -Wait
    # NSIS can relaunch from a temporary copy. Wait for actual cleanup too.
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
        $remaining = @($shortcut, $registry, (Join-Path $InstallPath 'Omux.exe') | Where-Object { Test-Path -LiteralPath $_ })
        if ($uninstall.ExitCode -ne 0 -or !$remaining.Count) { break }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($uninstall.ExitCode -ne 0 -or $remaining.Count) {
        throw "Uninstall failed (exit $($uninstall.ExitCode)). Remaining entries: $($remaining -join ', ')"
    }
}

function Get-ComparableLayout($Workspace) {
    [ordered]@{
        version = $Workspace.version
        folder = $Workspace.folder
        active = $Workspace.active
        tabs = @(foreach ($tab in $Workspace.tabs) {
            [ordered]@{
                id = $tab.id
                active = $tab.active
                tree = $tab.tree
                name = $tab.name
                folder = $tab.folder
                pinned = $tab.pinned
            }
        })
    }
}

function Test-PreviewUpgrade([string]$Name, [switch]$LeaveStaleVersion) {
    $root = Join-Path $directory $Name
    $upgradeInstall = Join-Path $root 'Install'
    $upgradeProject = Join-Path $root 'Project'
    $upgradeData = Join-Path $root 'App Data'
    $upgradeLayout = Join-Path $upgradeData 'workspace-v1.json'
    $phase = 'prior install'
    try {
        New-PreviewWorkspace $upgradeProject $upgradeData
        Install-Preview $baselineFile.FullName $upgradeInstall
        $previous = Get-RegisteredPreview $upgradeInstall $baselineVersion
        $phase = 'prior launch'
        $env:OMUX_VERIFY_RESTORE = '0'
        $env:OMUX_VERIFY_RECOVERY = '0'
        $old = Test-InstalledPreview $previous 'preview-check.json' $upgradeData "$Name-prior"
        if ($old.arch -ne 'x64' -or $old.restored) { throw 'The earlier preview did not create the x64 workspace fixture.' }
        $before = (Get-FileHash -LiteralPath $upgradeLayout).Hash
        $saved = Get-Content -LiteralPath $upgradeLayout -Raw | ConvertFrom-Json
        if ($saved.folder -ne $upgradeProject -or $saved.tabs[0].tree.second.profile -ne 'cmd') {
            throw 'The earlier preview did not save the expected project and split.'
        }

        $phase = 'upgrade install'
        Install-Preview $Installer $upgradeInstall
        if ((Get-FileHash -LiteralPath $upgradeLayout).Hash -ne $before) {
            throw 'Setup changed the saved workspace before the upgraded app launched.'
        }
        $phase = 'upgraded registration'
        if ($LeaveStaleVersion) {
            Set-ItemProperty -LiteralPath $registry -Name DisplayVersion -Value $baselineVersion
        }
        $upgraded = Get-RegisteredPreview $upgradeInstall $candidateVersion
        $phase = 'upgraded launch'
        $env:OMUX_VERIFY_RESTORE = '1'
        $restored = Test-InstalledPreview $upgraded 'restore-check.json' $upgradeData "$Name-restored"
        if (-not $restored.restored -or $restored.recovered) { throw 'The upgraded app did not restore the saved layout.' }

        # The renderer can add tab ordering metadata on first launch. Compare the restored layout itself.
        $after = Get-Content -LiteralPath $upgradeLayout -Raw | ConvertFrom-Json
        if (((Get-ComparableLayout $after) | ConvertTo-Json -Depth 32 -Compress) -ne
            ((Get-ComparableLayout $saved) | ConvertTo-Json -Depth 32 -Compress)) {
            throw 'The upgraded app changed the saved project or terminal layout.'
        }

        $phase = 'upgraded uninstall'
        $restoredHash = (Get-FileHash -LiteralPath $upgradeLayout).Hash
        Uninstall-Preview $upgradeInstall
        if ((Get-FileHash -LiteralPath $upgradeLayout).Hash -ne $restoredHash) {
            throw 'Uninstall changed the restored workspace.'
        }
    } catch {
        throw "$Name, ${phase}: $($_.Exception.Message)"
    } finally {
        if (Test-Path -LiteralPath (Join-Path $upgradeInstall 'Uninstall Omux.exe')) {
            Uninstall-Preview $upgradeInstall
        }
        if ($LeaveStaleVersion -and $phase -eq 'upgraded registration' -and
            (Get-FileHash -LiteralPath $upgradeLayout).Hash -ne $before) {
            throw "$Name, cleanup: Uninstall changed the saved workspace."
        }
    }
}

try {
    New-PreviewWorkspace $project $data -IncludeMissingWSL
    Install-Preview $Installer $install
    $executable = Get-RegisteredPreview $install $candidateVersion
    $env:OMUX_VERIFY_RESTORE = '0'
    $env:OMUX_VERIFY_RECOVERY = '0'
    $first = Test-InstalledPreview $executable 'preview-check.json' $data
    if ($first.localPreview -ne $true) { throw 'The local web preview smoke test did not pass.' }
    $env:OMUX_VERIFY_RESTORE = '1'
    $restored = Test-InstalledPreview $executable 'restore-check.json' $data
    if ($first.arch -ne 'x64' -or -not $restored.restored) { throw 'Expected x64 and a restored workspace.' }
    if (-not (Test-Path -LiteralPath $backup -PathType Leaf)) { throw 'The app did not preserve a workspace backup.' }
    if ((Get-FileHash -LiteralPath $layout).Hash -ne (Get-FileHash -LiteralPath $backup).Hash) {
        throw 'The workspace backup does not match the saved recovery fixture.'
    }
    Set-Content -Encoding utf8NoBOM -LiteralPath $layout -Value '{'
    $env:OMUX_VERIFY_RECOVERY = '1'
    $recovered = Test-InstalledPreview $executable 'recover-check.json' $data
    if (-not $recovered.restored -or -not $recovered.recovered) { throw 'Expected recovery from the previous workspace layout.' }

    # Leave one local shell in the workspace so the failure also exercises native shutdown.
    $failureData = Join-Path $directory 'Startup Failure Data'
    New-Item -ItemType Directory -Path $failureData | Out-Null
    $tab = [guid]::NewGuid().ToString()
    $pane = [guid]::NewGuid().ToString()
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
    $env:OMUX_VERIFY_RECOVERY = '0'
    $failureExit = Invoke-InstalledPreview $executable 'startup-failure' $failureData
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

    Uninstall-Preview $install
    if (-not (Test-Path -LiteralPath $layout) -or -not (Test-Path -LiteralPath $backup)) { throw 'Uninstall removed workspace data.' }
    $upgrade = $null
    if ($BaselineInstaller) {
        Test-PreviewUpgrade 'upgrade'
        try {
            Test-PreviewUpgrade 'reject stale version' -LeaveStaleVersion
            throw 'The upgrade check accepted a stale version.'
        } catch {
            if ($_.Exception.Message -ne 'reject stale version, upgraded registration: The registered display version does not match the expected version.') {
                throw
            }
        }
        $failedRoot = Join-Path $directory 'reject stale version'
        if ((Test-Path $registry) -or (Test-Path $shortcut) -or (Test-Path -LiteralPath (Join-Path $failedRoot 'Install/Omux.exe')) -or
            -not (Test-Path -LiteralPath (Join-Path $failedRoot 'App Data/workspace-v1.json') -PathType Leaf)) {
            throw 'The rejected upgrade did not remove the disposable install and preserve its workspace.'
        }
        $upgrade = @{
            previousVersion = $baselineVersion; candidateVersion = $candidateVersion
            baselineRevision = $BaselineRevision; baselineSha256 = $baselineHash
            restoredWorkspace = $true; uninstalled = $true; rejectedVersionStage = 'upgraded registration'
        }
    }
    $os = Get-CimInstance Win32_OperatingSystem
    @{
        os = $os.Caption; build = $os.BuildNumber; architecture = $first.arch
        electron = $first.electron; installed = $true; restored = $true; uninstalled = $true
        recoveredWorkspace = $recovered.recovered
        localWebPreview = $first.localPreview
        startupFailureVerified = $true
        preservedWorkspace = $true; signing = (Get-AuthenticodeSignature -FilePath $Installer).Status.ToString()
        installer = (Split-Path -Leaf $Installer); sha256 = $candidateHash
        upgrade = $upgrade
        commit = $env:GITHUB_SHA; runId = $env:GITHUB_RUN_ID
    } | ConvertTo-Json | Set-Content -Encoding utf8NoBOM -LiteralPath $report
} catch {
    Get-ChildItem -LiteralPath $directory -Filter '*.log' | ForEach-Object {
        Write-Host $_.Name
        Get-Content -LiteralPath $_.FullName
    }
    throw
} finally {
    try {
        if (Test-Path -LiteralPath (Join-Path $install 'Uninstall Omux.exe')) { Uninstall-Preview $install }
    } finally {
        if (Test-Path -LiteralPath $directory) { Remove-Item -LiteralPath $directory -Recurse -Force }
    }
}
