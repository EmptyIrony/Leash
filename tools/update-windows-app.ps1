# Updates Leash for Windows from an MSI: quits Leash, installs, starts it again.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/update-windows-app.ps1 -Msi <path to the MSI>
#   ... -Check    only looks at the MSI and the installed app, changes nothing
#   ... -DryRun   runs the whole way through the scheduled task, but does not quit, install or start anything
#
# Everything started from a workspace ends with Leash, so the work is done by a scheduled task of this user (no administrator
# needed, Leash installs per user). This part checks the MSI and starts the task; on an error Leash stays open. The task
# waits -Delay seconds, so that the agent's turn can end first. Log: %LOCALAPPDATA%\LeashUpdate\update.log
param(
    [Parameter(Mandatory)][string]$Msi,
    [int]$Delay = 60,
    [switch]$Check,
    [switch]$DryRun,
    [switch]$Run    # inside the scheduled task
)
$ErrorActionPreference = 'Stop'
$task = 'LeashUpdate'
$app = Join-Path $env:LOCALAPPDATA 'LeashApp'
$exe = Join-Path $app 'Leash.exe'
$dir = Join-Path $env:LOCALAPPDATA 'LeashUpdate'
$log = Join-Path $dir 'update.log'

function Say([string]$text) {
    $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $text
    # someone may be reading the log right now: try again for about 2 s, then go on without the line, never stop the update for it
    for ($i = 0; $i -lt 20; $i++) {
        try { Add-Content -LiteralPath $log -Encoding UTF8 -Value $line; return } catch { Start-Sleep -Milliseconds 100 }
    }
}

function Get-InstalledVersion {
    $cfg = Join-Path $app 'app\Leash.cfg'
    if (-not (Test-Path -LiteralPath $cfg)) { return $null }
    $m = Select-String -LiteralPath $cfg -Pattern 'jpackage\.app-version=([0-9.]+)' | Select-Object -First 1
    if ($m) { [version]$m.Matches[0].Groups[1].Value }
}

function Get-MsiProperty([string]$path, [string]$name) {
    $invoke = [Reflection.BindingFlags]::InvokeMethod
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $db = $null; $view = $null; $record = $null
    try {
        $db = $installer.GetType().InvokeMember('OpenDatabase', $invoke, $null, $installer, @($path, 0))
        $query = "SELECT Value FROM Property WHERE Property = '$name'"
        $view = $db.GetType().InvokeMember('OpenView', $invoke, $null, $db, @($query))
        $null = $view.GetType().InvokeMember('Execute', $invoke, $null, $view, $null)
        $record = $view.GetType().InvokeMember('Fetch', $invoke, $null, $view, $null)
        if ($record) { $record.GetType().InvokeMember('StringData', [Reflection.BindingFlags]::GetProperty, $null, $record, @(1)) }
    } finally {
        # an open database keeps the file locked
        foreach ($o in $record, $view, $db, $installer) { if ($o) { $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($o) } }
    }
}

function Get-App { @(Get-Process -Name Leash -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe }) }

function Start-App {
    # through Explorer: Leash then belongs to the desktop, not to this task
    Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('"' + $exe + '"')
    for ($i = 0; $i -lt 60 -and (Get-App).Count -eq 0; $i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep -Seconds 8
    (Get-App).Count -gt 0
}

if (-not $Run) {
    $source = (Resolve-Path -LiteralPath $Msi).ProviderPath
    if ([IO.Path]::GetExtension($source) -ne '.msi') { throw "not an MSI: $source" }
    if (-not (Test-Path -LiteralPath $exe)) { throw "Leash is not installed in $app" }
    $name = Get-MsiProperty $source 'ProductName'
    if ($name -ne 'Leash') { throw "this MSI installs '$name', not Leash" }
    $new = [version](Get-MsiProperty $source 'ProductVersion')
    $old = Get-InstalledVersion
    if ($old -and $new -le $old) { throw "the MSI is $new and $old is installed: build it with a higher -PleashInstallerVersion" }
    Write-Host "installed: $old, MSI: $new"
    if ($Check) { return }

    $running = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    if ($running -and $running.State -eq 'Running') { throw 'an update is already under way' }
    $null = New-Item -ItemType Directory -Force $dir
    # copies: the build folder may be cleaned meanwhile
    $copy = Join-Path $dir 'Leash.msi'
    $script = Join-Path $dir 'update.ps1'
    Copy-Item -LiteralPath $source -Destination $copy -Force
    Copy-Item -LiteralPath $PSCommandPath -Destination $script -Force
    Set-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + " update from $old to $new asked for")

    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script + '" -Msi "' + $copy + '" -Delay ' + $Delay + ' -Run'
    if ($DryRun) { $arguments += ' -DryRun' }
    $action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument $arguments
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 4 -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
    $null = Register-ScheduledTask -TaskName $task -Action $action -Settings $settings -Principal $principal -Force
    Start-ScheduledTask -TaskName $task

    # only say yes once the task really runs
    for ($i = 0; $i -lt 40; $i++) {
        # the task may be writing to the log right now: not yet
        try { $started = Select-String -LiteralPath $log -SimpleMatch 'task started' -Quiet } catch { $started = $false }
        if ($started) {
            if ($DryRun) { Write-Host "dry run started; see $log" } else { Write-Host "Leash closes in about $Delay seconds, updates to $new and starts again. Log: $log" }
            return
        }
        Start-Sleep -Milliseconds 500
    }
    Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    throw 'the scheduled task did not start; nothing was changed'
}

# ---- the scheduled task
$closed = $false
try {
    Say "task started, waiting $Delay s"
    Start-Sleep -Seconds $Delay
    $new = [version](Get-MsiProperty $Msi 'ProductVersion')
    if ($DryRun) {
        Say ('dry run: would stop ' + (Get-App).Count + " Leash processes, install $new and start Leash")
        Say 'RESULT: dry run done'
        return
    }

    # Closing its window only hides Leash in the tray, so it is ended; it writes its files atomically.
    $closed = $true
    for ($i = 0; $i -lt 40 -and (Get-App).Count -gt 0; $i++) {
        Get-App | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    }
    if ((Get-App).Count -gt 0) { throw 'Leash could not be closed' }
    Say 'Leash closed'

    $msiLog = Join-Path $dir 'msiexec.log'
    $msiArguments = '/i "' + $Msi + '" /qn /norestart /l*v "' + $msiLog + '"'
    $p = Start-Process -FilePath (Join-Path $env:WINDIR 'System32\msiexec.exe') -ArgumentList $msiArguments -PassThru
    $null = $p.Handle    # without it ExitCode stays empty
    if (-not $p.WaitForExit(900000)) { throw "msiexec did not end within 15 minutes, see $msiLog" }
    Say "msiexec ended with $($p.ExitCode)"
    if ($p.ExitCode -notin 0, 3010) { throw "msiexec failed with $($p.ExitCode), see $msiLog" }
    $now = Get-InstalledVersion
    if ($now -ne $new) { throw "installed is $now, expected $new" }

    if (-not (Start-App)) { throw "$new is installed, but Leash did not start" }
    Say "RESULT: ok, Leash $new is installed and running"
} catch {
    Say "RESULT: failed: $($_.Exception.Message)"
    # Windows Installer puts the old version back by itself: open whatever is there
    if ($closed -and (Get-App).Count -eq 0 -and (Test-Path -LiteralPath $exe)) {
        if (Start-App) { Say "Leash $(Get-InstalledVersion) started again" } else { Say 'Leash could not be started, open it by hand' }
    }
} finally {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
}
