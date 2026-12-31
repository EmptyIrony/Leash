# Installs, updates and removes Leash for Windows the way a user would, and checks what each step leaves behind.
# For a CI runner without Leash (.github/workflows/windows-installer.yml): it writes into the user's profile.
#
#   check-installer.ps1 -Msi <file> -Version 0.0.7 -NewerMsi <file> -NewerVersion 0.1.0 -Modules java.net.http,jdk.unsupported -LogDir <folder>
#
# -Msi is the installer to hand out, -NewerMsi one with a higher version, -Modules what jdeps says the app needs.
param(
    [Parameter(Mandatory)][string]$Msi,
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$NewerMsi,
    [Parameter(Mandatory)][string]$NewerVersion,
    [Parameter(Mandatory)][string]$Modules,
    [Parameter(Mandatory)][string]$LogDir
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 1

$App = Join-Path $env:LOCALAPPDATA 'LeashApp'          # installationPath in android/desktop/build.gradle.kts
$Exe = Join-Path $App 'Leash.exe'
$Data = Join-Path $env:APPDATA 'Leash'                 # FileSettingsStore.settingsFile()
$Shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Leash\Leash.lnk'
# Where Windows keeps the entries of Installed apps. Windows Installer documents HKLM for its own, without an exception for
# per-user installs, so the hive says nothing about whom a product is installed for: Get-Product does. The last one is
# Windows Installer's own record, per user (by SID).
$EntryPlaces = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Installer\UserData\*\Products\*\InstallProperties'
$LastMsiLog = $null
# what must outlive every update and the uninstall: the app's own data, the bridge (install-bridge.ps1), the bridge's data
$Keep = (Join-Path $Data 'ci-marker.txt'), (Join-Path $env:LOCALAPPDATA 'Leash\bin\ci-marker.txt'), (Join-Path $env:USERPROFILE '.leash\ci-marker.txt')

New-Item -ItemType Directory -Force $LogDir | Out-Null

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class TopLevelWindows {
    private delegate bool Visit(IntPtr window, IntPtr unused);
    [DllImport("user32.dll")] private static extern bool EnumWindows(Visit visit, IntPtr unused);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr window, StringBuilder text, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder text, int size);

    /** The visible windows of these processes, each as "class|title". */
    public static string[] Of(int[] pids) {
        var found = new List<string>();
        EnumWindows((window, unused) => {
            uint pid;
            GetWindowThreadProcessId(window, out pid);
            if (IsWindowVisible(window) && Array.IndexOf(pids, (int)pid) >= 0) {
                var title = new StringBuilder(256);
                var name = new StringBuilder(256);
                GetWindowText(window, title, title.Capacity);
                GetClassName(window, name, name.Capacity);
                found.Add(name + "|" + title);
            }
            return true;
        }, IntPtr.Zero);
        return found.ToArray();
    }
}

/** What Windows Installer has installed for the current user and for the machine. */
public static class MsiProducts {
    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    private static extern uint MsiEnumProductsExW(string product, string sid, uint contexts, uint index,
        StringBuilder found, out uint context, StringBuilder foundSid, IntPtr foundSidSize);
    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    private static extern uint MsiGetProductInfoExW(string product, string sid, uint context, string property, StringBuilder value, ref uint size);

    private static string Info(string product, uint context, string property) {
        uint size = 1024;
        var value = new StringBuilder((int)size);
        uint result = MsiGetProductInfoExW(product, null, context, property, value, ref size);
        return result == 0 ? value.ToString() : "";
    }

    /** Products of this name, each as "product code|context|version|folder". Contexts: 1 user (managed), 2 user, 4 machine. */
    public static string[] Named(string name) {
        var all = new List<string>();
        for (uint i = 0; ; i++) {
            var code = new StringBuilder(39);
            uint context;
            uint result = MsiEnumProductsExW(null, null, 7, i, code, out context, null, IntPtr.Zero);
            if (result == 259) return all.ToArray();   // ERROR_NO_MORE_ITEMS
            if (result != 0) throw new InvalidOperationException("MsiEnumProductsEx failed with " + result);
            string product = code.ToString();
            if (Info(product, context, "InstalledProductName") == name) {
                all.Add(product + "|" + context + "|" + Info(product, context, "VersionString") + "|" + Info(product, context, "InstallLocation"));
            }
        }
    }
}
'@

function Step([string]$Text) { Write-Host "== $Text" }

function Assert([bool]$Ok, [string]$What) {
    if (-not $Ok) { throw "FAILED: $What" }
    Write-Host "   ok: $What"
}

# Leash as Windows Installer knows it, with the context it is installed in.
function Get-Product {
    foreach ($line in [MsiProducts]::Named('Leash')) {
        $code, $context, $version, $folder = $line -split '\|'
        [pscustomobject]@{ ProductCode = $code; Context = @{ '1' = 'user (managed)'; '2' = 'user'; '4' = 'machine' }[$context]; Version = $version; Folder = $folder }
    }
}

# Leash as the registry lists it for Installed apps.
function Get-Entry {
    foreach ($place in $EntryPlaces) {
        foreach ($key in @(Get-Item $place -ErrorAction SilentlyContinue)) {
            if ($key.GetValue('DisplayName') -ne 'Leash') { continue }
            [pscustomobject]@{ Place = $place; Key = $key.Name; Version = $key.GetValue('DisplayVersion'); Hidden = $key.GetValue('SystemComponent') -eq 1 }
        }
    }
}

# Everything needed to understand a failure from the job log alone. Each part on its own, so that one failing hides nothing.
function Show-State {
    $parts = [ordered]@{
        'Leash in Windows Installer' = { Get-Product | Format-List | Out-String -Width 300 }
        'Leash in the registry' = { Get-Entry | Format-List | Out-String -Width 300 }
        'folders' = {
            foreach ($folder in $App, $Data, (Join-Path $env:LOCALAPPDATA 'Leash'), (Join-Path $env:USERPROFILE '.leash'), (Split-Path $Shortcut)) {
                if (-not (Test-Path $folder)) { "$($folder): missing"; continue }
                "$($folder):"
                Get-ChildItem $folder -Force | Select-Object -First 40 | ForEach-Object { "    $($_.Name)  $(if (-not $_.PSIsContainer) { $_.Length })" }
            }
        }
        'Leash processes and windows' = {
            Get-Process -Name Leash -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Id)  $($_.Path)" }
            Get-AppWindow
        }
        "msiexec, from $LastMsiLog" = {
            if ($LastMsiLog -and (Test-Path $LastMsiLog)) {
                Select-String -Path $LastMsiLog -CaseSensitive -Pattern 'ALLUSERS', 'MSIINSTALLPERUSER', 'MSI_LUA', 'Adding (Privileged|INSTALLDIR|JP_\w+) property', 'Key: (INSTALLDIR|ProgramMenuFolder)\s.*Object: C:',
                    'ProductRegister\(', 'ShortcutCreate\(', 'RegOpenKey\(', 'Return value [23]\.', '^(Error|Warning) \d', '-- Error \d', '^WixRemoveFoldersEx', 'returned actual error', 'RESTART MANAGER', 'files? in use', 'being held in use',
                    'requires? a (restart|reboot)', '^Product: |: Product: ', 'success or error status', 'MainEngineThread is returning' |
                    ForEach-Object { $_.Line.Substring(0, [Math]::Min(300, $_.Line.Length)) } | Select-Object -Unique | Select-Object -Last 80
            }
        }
    }
    Write-Host '== state at the failure'
    foreach ($name in $parts.Keys) {
        Write-Host "-- $name"
        try { & $parts[$name] | ForEach-Object { "$_" -split '\r?\n' } | Where-Object { $_.Trim() } | ForEach-Object { Write-Host "   $_" } }
        catch { Write-Host "   not available: $($_.Exception.Message)" }
    }
}

trap {
    Write-Host "::error title=Windows installer check::$($_.Exception.Message)"
    Show-State
    break
}

# 0: done; 3010: done, but Windows wants a restart (files were in use).
function Invoke-Msi([string]$Action, [string]$Target, [string]$LogName) {
    $log = Join-Path $LogDir "$LogName.log"
    $script:LastMsiLog = $log
    $msiexec = Start-Process msiexec.exe -ArgumentList $Action, "`"$Target`"", '/qn', '/norestart', '/l*v', "`"$log`"" -PassThru
    $null = $msiexec.Handle   # without it ExitCode stays empty
    if (-not $msiexec.WaitForExit(600000)) { throw "FAILED: msiexec $Action did not end within 10 minutes, see $LogName.log" }
    Write-Host "   msiexec $Action -> $($msiexec.ExitCode)"
    return $msiexec.ExitCode
}

function Assert-Installed([string]$Expected) {
    $products = @(Get-Product)
    Assert ($products.Count -eq 1) "exactly one Leash is installed (found: $(@($products | ForEach-Object { $_.Version }) -join ', '))"
    Assert ($products[0].Version -eq $Expected) "it is version $Expected (found: $($products[0].Version))"
    Assert ($products[0].Context -in 'user', 'user (managed)') "it is installed for this user only (context: $($products[0].Context))"
    $entries = @(Get-Entry)
    foreach ($entry in $entries) { Write-Host "   listed: $($entry.Version) in $($entry.Key)" }
    Assert ($entries.Count -gt 0) 'Windows lists it under Installed apps'
    Assert (@($entries | Group-Object Place | Where-Object { $_.Count -gt 1 }).Count -eq 0) 'it is listed once'
    Assert (@($entries | Where-Object { $_.Version -ne $Expected -or $_.Hidden }).Count -eq 0) "it is listed as $Expected and not hidden"
    Assert (Test-Path $Exe) "$Exe exists"
    Assert (Test-Path $Shortcut) 'the Start menu entry exists'
}

function Assert-Kept {
    foreach ($file in $Keep) { Assert (Test-Path $file) "$file is still there" }
    Assert ((Get-Content (Join-Path $Data 'device-id') -Raw) -eq $script:DeviceId) "the app's own data is unchanged"
}

function Get-AppProcess { Get-Process -Name Leash -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $Exe } }

function Get-AppWindow { [TopLevelWindows]::Of(@(Get-AppProcess | ForEach-Object { $_.Id })) }

function Stop-App {
    Get-AppProcess | Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 30 -and @(Get-AppProcess).Count; $i++) { Start-Sleep 1 }
    if (@(Get-AppProcess).Count) { throw 'FAILED: Leash did not stop' }
}

# Starts the installed app, waits for its window and watches it for a while. Leaves it running.
function Start-App([string]$Name, [string[]]$Arguments = @(), [string]$JavaOptions = '') {
    $log = Join-Path $LogDir "$Name-stderr.log"
    $start = @{ FilePath = $Exe; PassThru = $true; RedirectStandardError = $log; RedirectStandardOutput = (Join-Path $LogDir "$Name-stdout.log") }
    if ($Arguments.Count) { $start.ArgumentList = $Arguments }
    $env:JAVA_TOOL_OPTIONS = $JavaOptions
    try { $process = Start-Process @start } finally { $env:JAVA_TOOL_OPTIONS = $null }
    $null = $process.Handle
    try {
        $windows = @()
        # Leash.exe starts itself once more for the JVM, so look at every process of the installed exe
        for ($i = 0; $i -lt 120 -and -not ($windows -match '^SunAwtFrame\|.+'); $i++) {
            if ($process.HasExited) { throw "FAILED: Leash ended with exit code $($process.ExitCode) before showing a window" }
            Start-Sleep 1
            $windows = @(Get-AppWindow)
        }
        Assert ([bool]($windows -match '^SunAwtFrame\|.+')) "the main window is up ($($windows -join '; '))"
        Start-Sleep 45
        Assert (-not $process.HasExited) 'Leash is still running 45 s later'
        $windows = @(Get-AppWindow)
        Assert ([bool]($windows -match '^SunAwtFrame\|.+')) 'its window is still up'
        # an uncaught error opens a dialog (Compose: SunAwtDialog, the launcher: #32770) and leaves the process running
        Assert (-not ($windows -match '^(SunAwtDialog|#32770)\|.+')) "no error dialog ($($windows -join '; '))"
        $bad = @(Select-String -Path $log -Pattern 'Exception in thread|NoClassDefFoundError|ClassNotFoundException|NoSuchMethodError|UnsatisfiedLinkError|ServiceConfigurationError|ExceptionInInitializerError')
        Assert ($bad.Count -eq 0) "no crash in its log ($($bad.Line -join ' / '))"
    } finally {
        # Leash prints its process id at the start, so an empty log means its output did not reach the file
        $lines = @(if (Test-Path $log) { Get-Content $log })
        $lines | ForEach-Object { Write-Host "   | $_" }
        if (-not $lines.Count) { Write-Host '::warning title=Windows installer check::nothing of Leash output was captured; only its windows were checked' }
    }
}

# Tries the installed Java runtime with RuntimeProbe.java, through a copy of the app whose launcher starts the probe instead.
function Test-Runtime {
    $work = Join-Path ([IO.Path]::GetTempPath()) 'leash-runtime-probe'
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
    New-Item -ItemType Directory "$work\classes", "$work\image\app" | Out-Null
    Copy-Item $Exe "$work\image"
    Copy-Item "$App\runtime" "$work\image" -Recurse
    & "$env:JAVA_HOME\bin\javac.exe" -encoding UTF-8 -d "$work\classes" (Join-Path $PSScriptRoot 'RuntimeProbe.java')
    if ($LASTEXITCODE) { throw 'FAILED: RuntimeProbe.java does not compile' }
    & "$env:JAVA_HOME\bin\jar.exe" --create --file "$work\image\app\probe.jar" -C "$work\classes" .
    if ($LASTEXITCODE) { throw 'FAILED: cannot pack the probe' }
    Set-Content "$work\image\app\Leash.cfg" '[Application]', 'app.classpath=$APPDIR\probe.jar', 'app.mainclass=RuntimeProbe', '', '[JavaOptions]', 'java-options=-Dfile.encoding=UTF-8'
    $report = Join-Path $LogDir 'runtime-probe.txt'
    $probe = Start-Process "$work\image\Leash.exe" -ArgumentList "`"$report`"", $Modules -PassThru
    $null = $probe.Handle
    $ended = $probe.WaitForExit(180000)
    if (Test-Path $report) { Get-Content $report | ForEach-Object { Write-Host "   $_" } }
    if (-not $ended) { Stop-Process $probe -Force; throw 'FAILED: the runtime probe did not end' }
    Assert ($probe.ExitCode -eq 0) "the installed Java runtime has what the app needs (exit code $($probe.ExitCode))"
}

Step 'a clean machine, with a bridge and its data beside'
Assert ((@(Get-Product) + @(Get-Entry)).Count -eq 0) 'Leash is not installed yet'
Assert (-not (Test-Path $Data)) "$Data does not exist yet"
foreach ($file in $Keep | Select-Object -Skip 1) { New-Item -ItemType File -Force $file | Out-Null }

Step 'the installer asks for no administrator'
$installer = New-Object -ComObject WindowsInstaller.Installer
$summary = $installer.GetType().InvokeMember('SummaryInformation', 'GetProperty', $null, $installer, @($Msi, 0))
$flags = $summary.GetType().InvokeMember('Property', 'GetProperty', $null, $summary, @(15))
Assert (($flags -band 8) -ne 0) "the MSI is marked as needing no elevated rights (word count $flags)"
$null = [Runtime.InteropServices.Marshal]::FinalReleaseComObject($summary)
$null = [Runtime.InteropServices.Marshal]::FinalReleaseComObject($installer)

Step "install $Version"
Assert ((Invoke-Msi '/i' $Msi 'install') -eq 0) 'the installer succeeded'
Assert-Installed $Version
Assert (-not (Test-Path (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Leash.lnk'))) 'no desktop shortcut'

Step 'start it with an empty profile'
Start-App 'first-start'
Stop-App
Assert (Test-Path (Join-Path $Data 'device-id')) "the app keeps its data in $Data"
$DeviceId = Get-Content (Join-Path $Data 'device-id') -Raw
New-Item -ItemType File $Keep[0] | Out-Null

Step 'the Java runtime inside'
Test-Runtime

Step "update to $NewerVersion"
Assert ((Invoke-Msi '/i' $NewerMsi 'update') -eq 0) 'the installer succeeded'
Assert-Installed $NewerVersion
Assert-Kept

Step 'start the update on the demo bridge, in Chinese'
Start-App 'demo-start' @('--demo') '-Duser.language=zh -Duser.country=CN'
Stop-App

Step "back to $Version, as when a test build is installed over a release"
Assert ((Invoke-Msi '/i' $Msi 'back') -eq 0) 'the installer succeeded'
Assert-Installed $Version
Assert-Kept

Step 'uninstall'
$product = @(Get-Product)[0].ProductCode
Assert ((Invoke-Msi '/x' $product 'uninstall') -eq 0) 'the uninstall succeeded'
Assert ((@(Get-Product) + @(Get-Entry)).Count -eq 0) 'Leash is no longer installed or listed'
Assert (-not (Test-Path $App)) "$App is gone"
Assert (-not (Test-Path $Shortcut)) 'the Start menu entry is gone'
Assert-Kept

# Only reported: what Windows does with files in use depends on the machine, and the docs ask to quit Leash first.
Step 'for information: an update while Leash is running'
try {
    $null = Invoke-Msi '/i' $Msi 'running-install'
    Start-App 'running-before'
    $code = Invoke-Msi '/i' $NewerMsi 'running-update'
    Write-Host "   Leash processes left after the update: $(@(Get-AppProcess).Count)"
    Stop-App
    if ($code -ne 0) { throw "msiexec ended with $code (3010: a restart is needed)" }
    Assert-Installed $NewerVersion
    Assert-Kept
    $pending = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager').PSObject.Properties['PendingFileRenameOperations']
    if ($pending -and (@($pending.Value) -match 'LeashApp')) { throw 'files of the new version are marked for deletion at the next restart' }
    Start-App 'running-after'
    Write-Host '   ok: updating a running Leash works here'
} catch {
    Write-Host "::warning title=Update while Leash is running::$($_.Exception.Message)"
    Show-State
}
exit 0
