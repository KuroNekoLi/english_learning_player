# Idempotently register the ELP-Newsroom-DailyPodcast Windows Scheduled Task.
# Runs daily at 00:35 local Taipei time (after VPS 00:20 prompt extraction).
param(
    [string]$TaskName = "ELP-Newsroom-DailyPodcast",
    [string]$RunAt = "00:35"
)
$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$scriptPath = Join-Path $PSScriptRoot "run_windows_daily_podcast.py"
$pythonPath = (Get-Command python -ErrorAction Stop).Source
$stateDir = Join-Path $env:LOCALAPPDATA "ELP\newsroom-podcast-state"
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
$logPath = Join-Path $stateDir "daily.log"
$wrapperPath = Join-Path $stateDir "run-daily.cmd"

$wrapper = @"
@echo off
echo ==== %date% %time% START ==== >> "$logPath"
"$pythonPath" -B "$scriptPath" --live-once >> "$logPath" 2>&1
echo ==== %date% %time% EXIT %ERRORLEVEL% ==== >> "$logPath"
"@
Set-Content -Path $wrapperPath -Value $wrapper -Encoding ASCII

$action = New-ScheduledTaskAction -Execute "cmd.exe" -Argument "/c `"$wrapperPath`"" -WorkingDirectory $repoRoot
$trigger = New-ScheduledTaskTrigger -Daily -At $RunAt
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 20)
$principal = New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description "ELP Newsroom daily D->D+1 Gemini + Chirp3-HD situational Podcast publisher" -Force | Out-Null
Get-ScheduledTask -TaskName $TaskName | Select-Object TaskName, State
Get-ScheduledTaskInfo -TaskName $TaskName | Select-Object TaskName, NextRunTime, LastRunTime, LastTaskResult
