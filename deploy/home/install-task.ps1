[CmdletBinding()]
param(
  [string]$TaskName = 'Milionchik host',
  [string]$InstallDir = (Join-Path $env:ProgramData 'milionchik'),
  [int]$DelaySec = 60,
  [int]$TimePollSec = 3600,
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$script:RunId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMddHHmmss'), $PID
$script:LogFile = Join-Path $InstallDir 'install.log'
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-InstallLog([string]$Level, [string]$Message) {
  $line = '{0} {1,-5} [install] {2} run={3}' -f (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fffzzz'), $Level.ToUpperInvariant(), $Message, $script:RunId
  [Console]::Out.WriteLine($line)
  try {
    if (Test-Path -LiteralPath $InstallDir) { [IO.File]::AppendAllText($script:LogFile, $line + [Environment]::NewLine, $script:Utf8) }
  } catch {
    [Console]::Error.WriteLine("log file write failed file=$($script:LogFile): $($_.Exception.Message)")
  }
}

function Format-Error($ErrorRecord) {
  $e = $ErrorRecord.Exception
  '{0}: {1} at {2}' -f $e.GetType().FullName, $e.Message, ($ErrorRecord.InvocationInfo.PositionMessage -replace '\s+', ' ')
}

function Invoke-W32tm([string[]]$Arguments) {
  $previous = [Console]::OutputEncoding
  $sw = [Diagnostics.Stopwatch]::StartNew()
  try {
    [Console]::OutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    $output = & w32tm.exe @Arguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
  } finally {
    [Console]::OutputEncoding = $previous
  }
  $flat = (($output -join ' ') -replace '\s+', ' ').Trim()
  if ($flat.Length -gt 2000) { $flat = '... (last 2000 of {0} chars) {1}' -f $flat.Length, $flat.Substring($flat.Length - 2000) }
  [pscustomobject]@{ Code = $code; Out = $flat; Ms = $sw.ElapsedMilliseconds }
}

function Set-TimePollInterval {
  $clientKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\TimeProviders\NtpClient'
  $configKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Config'
  $current = (Get-ItemProperty -Path $clientKey -Name 'SpecialPollInterval' -ErrorAction SilentlyContinue).SpecialPollInterval
  $config = Get-ItemProperty -Path $configKey
  $minSec = [Math]::Pow(2, [int]$config.MinPollInterval)
  $maxSec = [Math]::Pow(2, [int]$config.MaxPollInterval)
  $servers = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' -Name 'NtpServer').NtpServer
  Write-InstallLog 'info' "time sync poll interval before specialPollInterval=${current}s wanted=${TimePollSec}s allowed=${minSec}-${maxSec}s (Config MinPollInterval/MaxPollInterval) ntpServer=$servers"
  foreach ($peer in ($servers -split '\s+' | Where-Object { $_ })) {
    $flags = 0
    if ($peer -match ',0x([0-9a-fA-F]+)$') { $flags = [Convert]::ToInt32($Matches[1], 16) }
    if (($flags -band 1) -eq 0) {
      Write-InstallLog 'warn' "ntp peer $peer has no 0x1 (SpecialInterval) flag: Windows picks its own interval for it and SpecialPollInterval does not apply (NtpServer is left as is)"
    }
  }
  if ($TimePollSec -lt $minSec -or $TimePollSec -gt $maxSec) {
    Write-InstallLog 'warn' "poll interval ${TimePollSec}s is outside ${minSec}-${maxSec}s: Windows would clamp it, keeping ${current}s"
    return $false
  }
  if ($current -eq $TimePollSec) {
    Write-InstallLog 'info' "time sync poll interval already ${TimePollSec}s"
    return $false
  }
  Set-ItemProperty -Path $clientKey -Name 'SpecialPollInterval' -Value $TimePollSec -Type DWord -ErrorAction Stop
  Write-InstallLog 'info' "time sync poll interval set to ${TimePollSec}s (was ${current}s): between syncs the Windows clock of this PC lost about 130ms per hour (01-02.12.2026), so syncing every 9 hours left the server clock up to 1.8s behind"
  return $true
}

function Enable-TimeService {
  $service = Get-Service -Name 'W32Time'
  $before = "$($service.Status)/$($service.StartType)"
  Write-InstallLog 'info' "windows time service before status=$($service.Status) startType=$($service.StartType)"
  if ($service.StartType -ne 'Automatic') {
    Set-Service -Name 'W32Time' -StartupType Automatic
    Write-InstallLog 'info' "windows time service startup type set to Automatic (was $($service.StartType)): it keeps the Windows clock and with it the WSL clock of the server close to time.windows.com"
  } else {
    Write-InstallLog 'info' 'windows time service startup type already Automatic'
  }
  $pollChanged = Set-TimePollInterval
  $service.Refresh()
  if ($service.Status -ne 'Running') {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Start-Service -Name 'W32Time'
    $service.WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    Write-InstallLog 'info' "windows time service started in $($sw.ElapsedMilliseconds)ms"
  } elseif ($pollChanged) {
    $update = Invoke-W32tm @('/config', '/update')
    Write-InstallLog 'info' "w32tm /config /update code=$($update.Code) in $($update.Ms)ms output=$($update.Out)"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Restart-Service -Name 'W32Time'
    $service.WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    Write-InstallLog 'info' "windows time service restarted to apply the poll interval in $($sw.ElapsedMilliseconds)ms"
  } else {
    Write-InstallLog 'info' 'windows time service already running'
  }
  $resync = Invoke-W32tm @('/resync')
  if ($resync.Code -eq 0) {
    Write-InstallLog 'info' "w32tm /resync exit code 0 in $($resync.Ms)ms output=$($resync.Out) (code 0 also when the sync is not done yet; the clock check at the end shows the real result)"
  } else {
    Write-InstallLog 'warn' "w32tm /resync failed code=$($resync.Code) in $($resync.Ms)ms output=$($resync.Out) (the service retries by itself; check later: w32tm /query /status)"
  }
  $status = Invoke-W32tm @('/query', '/status')
  Write-InstallLog 'info' "w32tm /query /status code=$($status.Code) output=$($status.Out)"
  $peers = Invoke-W32tm @('/query', '/peers')
  Write-InstallLog 'info' "w32tm /query /peers code=$($peers.Code) output=$($peers.Out) (time left to the next sync must be at most ${TimePollSec}s)"
  $service.Refresh()
  Write-InstallLog 'info' "windows time service ready before=$before after=$($service.Status)/$($service.StartType)"
}

function Test-ClockAfterInstall([string]$Keeper, [int]$Attempts = 3, [int]$PauseSec = 10) {
  $code = $null
  for ($n = 1; $n -le $Attempts; $n++) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $Keeper -ClockCheckOnly | Out-Host
    $code = $LASTEXITCODE
    if ($code -eq 0) {
      Write-InstallLog 'info' "clock check after install ok attempt=$n/$Attempts in $($sw.ElapsedMilliseconds)ms (its clock check line is above and in host.log)"
      return $true
    }
    if ($n -lt $Attempts) {
      Write-InstallLog 'info' "clock check after install not ok yet attempt=$n/$Attempts code=$code in $($sw.ElapsedMilliseconds)ms -> retry in ${PauseSec}s (the time service may have just stepped the Windows clock, WSL follows within seconds)"
      Start-Sleep -Seconds $PauseSec
    }
  }
  Write-InstallLog 'warn' "clock check after install still not ok after $Attempts attempts code=$code (the reason is after -> in the WARN clock check line above; what to do: deploy/README.md, home host troubleshooting table D.10)"
  return $false
}

try {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $isAdmin = (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if ($isAdmin -and -not $Uninstall) { New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null }
  Write-InstallLog 'info' "install started task=`"$TaskName`" installDir=$InstallDir delaySec=$DelaySec uninstall=$Uninstall user=$($identity.Name) admin=$isAdmin"
  if (-not $isAdmin) {
    Write-InstallLog 'error' 'not elevated: run PowerShell as administrator (a task that runs before logon needs it)'
    exit 1
  }

  if ($Uninstall) {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
      Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
      Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
      Write-InstallLog 'info' "task removed task=`"$TaskName`" (distro and containers keep running until wsl --terminate milionchik)"
    } else {
      Write-InstallLog 'warn' "task not found, nothing to remove task=`"$TaskName`""
    }
    $time = Get-Service -Name 'W32Time'
    $poll = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\TimeProviders\NtpClient' -Name 'SpecialPollInterval' -ErrorAction SilentlyContinue).SpecialPollInterval
    Write-InstallLog 'info' "windows time service not changed status=$($time.Status) startType=$($time.StartType) specialPollInterval=${poll}s (back to manual start if needed: Set-Service W32Time -StartupType Manual; poll interval before install was 32768s)"
    exit 0
  }

  $source = Join-Path $PSScriptRoot 'milionchik-host.ps1'
  if (-not (Test-Path -LiteralPath $source)) {
    Write-InstallLog 'error' "keeper script not found file=$source"
    exit 1
  }
  New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
  $grant = & icacls.exe $InstallDir /grant "$($identity.Name):(OI)(CI)M" 2>&1
  if ($LASTEXITCODE -ne 0) {
    Write-InstallLog 'error' "icacls grant failed dir=$InstallDir code=$LASTEXITCODE output=$($grant -join ' ')"
    exit 1
  }
  Write-InstallLog 'info' "install dir ready dir=$InstallDir modify granted to $($identity.Name)"
  $target = Join-Path $InstallDir 'milionchik-host.ps1'
  Copy-Item -LiteralPath $source -Destination $target -Force
  $hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.Substring(0, 12)
  Write-InstallLog 'info' "keeper script copied from=$source to=$target sha256=$hash"

  $argument = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$target`""
  $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argument -WorkingDirectory $InstallDir
  $trigger = New-ScheduledTaskTrigger -AtStartup
  $trigger.Delay = 'PT{0}S' -f $DelaySec
  $principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType S4U -RunLevel Limited
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -DontStopOnIdleEnd -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
  $task = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Milionchik: starts WSL distro milionchik, docker compose (deploy/docker-compose.home.yml), checks health, keeps the distro running, checks the clock hourly. Log: C:\ProgramData\milionchik\host.log' -Force
  Write-InstallLog 'info' "task registered task=`"$($task.TaskName)`" state=$($task.State) trigger=AtStartup+${DelaySec}s logon=S4U runLevel=Limited user=$($identity.Name) restart=1m x999 timeLimit=none"
  $timeOk = $true
  try {
    Enable-TimeService
  } catch {
    $timeOk = $false
    Write-InstallLog 'error' "windows time service setup failed error=$(Format-Error $_) (the task is installed and the server works; only the clock stays less precise: Windows syncs about once a day)"
  }
  Test-ClockAfterInstall $target | Out-Null
  Write-InstallLog 'info' "start it now without reboot: Start-ScheduledTask -TaskName `"$TaskName`"; log: Get-Content $InstallDir\host.log -Tail 20"
  if ($timeOk) { exit 0 } else { exit 1 }
} catch {
  Write-InstallLog 'error' "install failed error=$(Format-Error $_)"
  exit 1
}
