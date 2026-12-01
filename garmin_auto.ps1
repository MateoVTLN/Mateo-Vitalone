# Daily Garmin -> activities.json import, run by Windows Task Scheduler.
#
#   garmin_auto.ps1           scheduled run (21:00): import, commit, push
#   garmin_auto.ps1 -AtLogon  at Windows logon: if the last 21:00 run was
#                             missed (PC off), ASK before importing
#
# Uses the saved token in .garmin_tokens/ — no password or 2FA needed until
# it expires. On any failure a Windows notification pops up; details are in
# .garmin_auto/auto.log (gitignored).
# Install / remove the scheduled tasks: see GARMIN_IMPORT.md.

param([switch]$AtLogon)

# "Continue", not "Stop": in PS 5.1, stderr from git/python under 2>&1 would
# otherwise abort the script. Failures are detected via $LASTEXITCODE instead.
$ErrorActionPreference = "Continue"
$Repo     = $PSScriptRoot
$StateDir = Join-Path $Repo ".garmin_auto"
$Log      = Join-Path $StateDir "auto.log"
$LastRun  = Join-Path $StateDir "last_success.txt"
$RunHour  = 21

New-Item -ItemType Directory -Force $StateDir | Out-Null
Add-Type -AssemblyName System.Windows.Forms

function Write-Log($msg) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" | Out-File -Append -Encoding utf8 $Log
}

function Show-Notice($title, $text, $icon = "Info") {
    # Balloon notification in the Windows notification area (works on PS 5.1).
    $n = New-Object System.Windows.Forms.NotifyIcon
    $n.Icon = [System.Drawing.SystemIcons]::Information
    $n.Visible = $true
    $n.ShowBalloonTip(15000, $title, $text, $icon)
    Start-Sleep -Seconds 16
    $n.Dispose()
}

function Get-LastSuccess {
    if (Test-Path $LastRun) { return [datetime]::Parse((Get-Content $LastRun -Raw).Trim()) }
    return [datetime]::MinValue
}

function Invoke-Import {
    Set-Location $Repo
    Write-Log "--- import start ---"
    try {
        git pull --ff-only --quiet 2>&1 | ForEach-Object { Write-Log "git: $_" }
        if ($LASTEXITCODE -ne 0) { throw "git pull failed (local branch diverged from GitHub?)" }

        $env:GARMIN_NONINTERACTIVE = "1"
        $env:PYTHONIOENCODING = "utf-8"
        $out = & python fetch_garmin.py --recent 20 2>&1
        $code = $LASTEXITCODE
        $out | ForEach-Object { Write-Log "py: $_" }
        if ($code -ne 0) { throw ($out | Select-Object -Last 1) }

        git diff --quiet -- activities.json
        if ($LASTEXITCODE -ne 0) {
            git commit --quiet -m "Add Garmin activities (auto)" -- activities.json 2>&1 | ForEach-Object { Write-Log "git: $_" }
            if ($LASTEXITCODE -ne 0) { throw "git commit failed" }
            git push --quiet origin main 2>&1 | ForEach-Object { Write-Log "git: $_" }
            if ($LASTEXITCODE -ne 0) { throw "git push failed" }
            Write-Log "pushed new activities"
        } else {
            Write-Log "no new activities"
        }
        (Get-Date).ToString("o") | Out-File -Encoding ascii $LastRun
        Write-Log "--- import OK ---"
    } catch {
        Write-Log "FAILED: $_"
        Show-Notice "Import Garmin : échec" "$_`nDétails : .garmin_auto\auto.log" "Error"
        exit 1
    }
}

if ($AtLogon) {
    # The most recent 21:00 that has already passed.
    $now = Get-Date
    $due = $now.Date.AddHours($RunHour)
    if ($now -lt $due) { $due = $due.AddDays(-1) }

    if ((Get-LastSuccess) -ge $due) { exit 0 }   # nothing missed

    Start-Sleep -Seconds 30                      # let the desktop settle after logon
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "L'import Garmin de $($due.ToString('dd/MM')) à 21h n'a pas eu lieu (PC éteint).`n`nLancer l'import maintenant ?",
        "Import Garmin manqué", "YesNo", "Question")
    if ($answer -ne "Yes") { Write-Log "missed run, user declined at logon"; exit 0 }
}

Invoke-Import
