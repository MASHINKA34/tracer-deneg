[CmdletBinding()]
param(
  [string]$TaskName = 'Milionchik host',
  [string]$InstallDir = (Join-Path $env:ProgramData 'milionchik'),
  [int]$DelaySec = 60,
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
  $task = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Milionchik: starts WSL distro milionchik, docker compose (deploy/docker-compose.home.yml), checks health, keeps the distro running. Log: C:\ProgramData\milionchik\host.log' -Force
  Write-InstallLog 'info' "task registered task=`"$($task.TaskName)`" state=$($task.State) trigger=AtStartup+${DelaySec}s logon=S4U runLevel=Limited user=$($identity.Name) restart=1m x999 timeLimit=none"
  Write-InstallLog 'info' "start it now without reboot: Start-ScheduledTask -TaskName `"$TaskName`"; log: Get-Content $InstallDir\host.log -Tail 20"
  exit 0
} catch {
  Write-InstallLog 'error' "install failed error=$(Format-Error $_)"
  exit 1
}
