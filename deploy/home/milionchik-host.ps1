[CmdletBinding()]
param(
  [string]$Distro = 'milionchik',
  [int]$Port = 8095,
  [string]$AppDir = '/opt/milionchik',
  [string]$LogDir = (Join-Path $env:ProgramData 'milionchik'),
  [string]$LogLevel = $(if ($env:LOG_LEVEL) { $env:LOG_LEVEL } else { 'info' }),
  [int]$DockerTimeoutSec = 180,
  [int]$HealthTimeoutSec = 300,
  [int]$CheckEverySec = 60,
  [int]$HeartbeatEveryMin = 60,
  [int]$LogMaxBytes = 5242880,
  [int]$LogKeep = 5,
  [switch]$Once
)

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$script:KeeperVersion = '2'
$script:RunId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMddHHmmss'), $PID
$script:Levels = @{ debug = 10; info = 20; warn = 30; error = 40 }
$script:Threshold = $script:Levels[$LogLevel.ToLowerInvariant()]
if (-not $script:Threshold) { $script:Threshold = 20 }
$script:LogFile = Join-Path $LogDir 'host.log'
$script:Started = [Diagnostics.Stopwatch]::StartNew()
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Invoke-LogRotation {
  if (-not (Test-Path -LiteralPath $script:LogFile)) { return }
  if ((Get-Item -LiteralPath $script:LogFile).Length -lt $LogMaxBytes) { return }
  for ($i = $LogKeep - 1; $i -ge 1; $i--) {
    $from = Join-Path $LogDir ("host.{0}.log" -f $i)
    $to = Join-Path $LogDir ("host.{0}.log" -f ($i + 1))
    if (Test-Path -LiteralPath $from) { Move-Item -LiteralPath $from -Destination $to -Force }
  }
  Move-Item -LiteralPath $script:LogFile -Destination (Join-Path $LogDir 'host.1.log') -Force
}

function Write-HostLog([string]$Level, [string]$Message) {
  $rank = $script:Levels[$Level]
  if ($rank -lt $script:Threshold) { return }
  $line = '{0} {1,-5} [host] {2} run={3}' -f (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fffzzz'), $Level.ToUpperInvariant(), $Message, $script:RunId
  try {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Force -Path $LogDir | Out-Null }
    Invoke-LogRotation
    [IO.File]::AppendAllText($script:LogFile, $line + [Environment]::NewLine, $script:Utf8)
  } catch {
    [Console]::Error.WriteLine("$line (log file write failed: $($_.Exception.GetType().FullName): $($_.Exception.Message))")
    return
  }
  if ([Environment]::UserInteractive) { [Console]::Out.WriteLine($line) }
}

function Format-Tail([string]$Text) {
  if (-not $Text) { return '' }
  $flat = ($Text -replace '\s+', ' ').Trim()
  if ($flat.Length -gt 2000) { return '... (last 2000 of {0} chars) {1}' -f $flat.Length, $flat.Substring($flat.Length - 2000) }
  return $flat
}

function Format-Error($ErrorRecord) {
  $e = $ErrorRecord.Exception
  '{0}: {1} at {2}' -f $e.GetType().FullName, $e.Message, ($ErrorRecord.InvocationInfo.PositionMessage -replace '\s+', ' ')
}

function Invoke-Native([string]$Exe, [string[]]$Arguments, [int]$TimeoutSec) {
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $Exe
  $psi.Arguments = ($Arguments | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = $script:Utf8
  $psi.StandardErrorEncoding = $script:Utf8
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $process = [Diagnostics.Process]::Start($psi)
  $outTask = $process.StandardOutput.ReadToEndAsync()
  $errTask = $process.StandardError.ReadToEndAsync()
  $timedOut = -not $process.WaitForExit($TimeoutSec * 1000)
  if ($timedOut) {
    try { $process.Kill() } catch { Write-HostLog 'warn' "kill after timeout failed exe=$Exe error=$(Format-Error $_)" }
    $process.WaitForExit(5000) | Out-Null
  }
  $code = if ($timedOut) { -1 } else { $process.ExitCode }
  [pscustomobject]@{
    Code     = $code
    TimedOut = $timedOut
    Out      = ($outTask.Result -replace "`0", '')
    Err      = ($errTask.Result -replace "`0", '')
    Ms       = $sw.ElapsedMilliseconds
  }
}

function Invoke-Wsl([string[]]$Command, [int]$TimeoutSec) {
  Invoke-Native 'wsl.exe' (@('-d', $Distro, '-u', 'root', '--exec') + $Command) $TimeoutSec
}

function Get-PowerIndexAc([string]$Subgroup, [string]$Setting) {
  $lines = & powercfg.exe /query SCHEME_CURRENT $Subgroup $Setting 2>$null | Where-Object { $_ -match ':\s*0x[0-9a-fA-F]+\s*$' }
  if (-not $lines -or @($lines).Count -lt 2) { return $null }
  $all = @($lines)
  $ac = $all[$all.Count - 2]
  [Convert]::ToInt32(($ac -replace '^.*0x', ''), 16)
}

function Test-PowerSettings {
  try {
    $standby = Get-PowerIndexAc 'SUB_SLEEP' 'STANDBYIDLE'
    $hibernate = Get-PowerIndexAc 'SUB_SLEEP' 'HIBERNATEIDLE'
    $hiberboot = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -ErrorAction SilentlyContinue).HiberbootEnabled
    $message = "power settings sleepAcSec=$standby hibernateAcSec=$hibernate fastStartup=$hiberboot"
    if ($standby -ne 0 -or $hibernate -ne 0 -or $hiberboot -eq 1) {
      Write-HostLog 'warn' "$message -> PC may sleep or skip the startup trigger (sleep and hibernate on AC must be 0, fast startup off)"
    } else {
      Write-HostLog 'info' "$message (no sleep on AC, fast startup off)"
    }
  } catch {
    Write-HostLog 'warn' "power settings check failed error=$(Format-Error $_)"
  }
}

function Start-Hold {
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = 'wsl.exe'
  $psi.Arguments = "-d $Distro -u root --exec /bin/sleep infinity"
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $process = [Diagnostics.Process]::Start($psi)
  Write-HostLog 'info' "wsl start distro=$Distro holdPid=$($process.Id) (keeps the distro running)"
  $process
}

function Wait-Docker {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $attempt = 0
  while ($sw.Elapsed.TotalSeconds -lt $DockerTimeoutSec) {
    $attempt++
    $r = Invoke-Wsl @('systemctl', 'is-active', 'docker') 30
    $state = Format-Tail $r.Out
    if ($r.Code -eq 0 -and $state -eq 'active') {
      Write-HostLog 'info' "docker ready state=active attempts=$attempt in $($sw.ElapsedMilliseconds)ms"
      return $true
    }
    Write-HostLog 'debug' "docker not ready yet attempt=$attempt state=$state code=$($r.Code) stderr=$(Format-Tail $r.Err)"
    Start-Sleep -Seconds 3
  }
  Write-HostLog 'error' "docker not ready after ${DockerTimeoutSec}s attempts=$attempt last state=$state code=$($r.Code) stderr=$(Format-Tail $r.Err)"
  return $false
}

function Invoke-ComposeUp {
  $compose = "$AppDir/deploy/docker-compose.home.yml"
  Write-HostLog 'info' "compose up started file=$compose"
  $r = Invoke-Wsl @('docker', 'compose', '-f', $compose, 'up', '-d', '--wait', '--no-build') 300
  if ($r.Code -eq 0) {
    Write-HostLog 'info' "compose up done in $($r.Ms)ms"
    return $true
  }
  Write-HostLog 'error' "compose up failed command=`"docker compose -f $compose up -d --wait --no-build`" code=$($r.Code) timedOut=$($r.TimedOut) in $($r.Ms)ms output=$(Format-Tail ($r.Out + ' ' + $r.Err))"
  return $false
}

function Get-Health {
  $url = "http://127.0.0.1:$Port/api/v1/health"
  $r = Invoke-Native 'curl.exe' @('--noproxy', '*', '-sS', '-m', '5', '-w', '\n%{http_code}', $url) 15
  $lines = @($r.Out.Trim() -split "`n")
  $status = $lines[$lines.Count - 1].Trim()
  $body = ($lines | Select-Object -First ([Math]::Max(0, $lines.Count - 1))) -join ' '
  [pscustomobject]@{ Ok = ($r.Code -eq 0 -and $status -eq '200' -and $body -match '"status":"ok"'); Status = $status; Body = (Format-Tail $body); Err = (Format-Tail $r.Err); Ms = $r.Ms; Url = $url }
}

function Wait-Health {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $attempt = 0
  while ($sw.Elapsed.TotalSeconds -lt $HealthTimeoutSec) {
    $attempt++
    $h = Get-Health
    if ($h.Ok) {
      Write-HostLog 'info' "health ok in $($sw.ElapsedMilliseconds)ms url=$($h.Url) attempts=$attempt body=$($h.Body) sinceKeeperStart=$($script:Started.ElapsedMilliseconds)ms"
      return $true
    }
    Write-HostLog 'debug' "health not ok yet attempt=$attempt status=$($h.Status) error=$($h.Err)"
    Start-Sleep -Seconds 5
  }
  $inside = Invoke-Wsl @('curl', '-sS', '-m', '5', "http://127.0.0.1:$Port/api/v1/health") 20
  Write-HostLog 'error' "health failed after ${HealthTimeoutSec}s url=$($h.Url) status=$($h.Status) error=$($h.Err) insideWslCode=$($inside.Code) insideWsl=$(Format-Tail ($inside.Out + ' ' + $inside.Err))"
  return $false
}

function Start-Stack {
  if (-not (Wait-Docker)) { return $false }
  if (-not (Invoke-ComposeUp)) { return $false }
  return (Wait-Health)
}

function Watch-Stack($Hold) {
  $failures = 0
  $healthy = $true
  $lastBeat = [Diagnostics.Stopwatch]::StartNew()
  while (-not $Hold.HasExited) {
    Start-Sleep -Seconds $CheckEverySec
    if ($Hold.HasExited) { break }
    $h = Get-Health
    if ($h.Ok) {
      if (-not $healthy) { Write-HostLog 'info' "health recovered after $failures failed checks in $($h.Ms)ms" }
      $healthy = $true
      $failures = 0
      Write-HostLog 'debug' "health ok in $($h.Ms)ms"
    } else {
      $failures++
      $healthy = $false
      Write-HostLog 'warn' "health check failed $failures in a row url=$($h.Url) status=$($h.Status) error=$($h.Err)"
      if ($failures % 5 -eq 0) {
        Write-HostLog 'warn' "health failing for $($failures * $CheckEverySec)s -> compose up again"
        Invoke-ComposeUp | Out-Null
      }
    }
    if ($lastBeat.Elapsed.TotalMinutes -ge $HeartbeatEveryMin) {
      Write-HostLog 'info' "still running uptime=$([Math]::Round($script:Started.Elapsed.TotalHours, 1))h healthy=$healthy holdPid=$($Hold.Id)"
      $lastBeat.Restart()
    }
  }
  $Hold.ExitCode
}

try {
  Write-HostLog 'info' "host keeper started version=$script:KeeperVersion distro=$Distro port=$Port appDir=$AppDir logFile=$script:LogFile logLevel=$LogLevel user=$env:USERNAME session=$([Diagnostics.Process]::GetCurrentProcess().SessionId) interactive=$([Environment]::UserInteractive) once=$Once ps=$($PSVersionTable.PSVersion)"
  Test-PowerSettings
  if ($Once) {
    $hold = Start-Hold
    $ok = Start-Stack
    Write-HostLog 'info' "once run finished ok=$ok in $($script:Started.ElapsedMilliseconds)ms (hold process left running pid=$($hold.Id))"
    if ($ok) { exit 0 } else { exit 1 }
  }
  $attempt = 0
  while ($true) {
    $attempt++
    $hold = Start-Hold
    $ok = Start-Stack
    if (-not $ok) { Write-HostLog 'warn' "stack start attempt $attempt not healthy yet, watching and retrying" }
    $code = Watch-Stack $hold
    $delay = [Math]::Min(60, 10 * $attempt)
    Write-HostLog 'warn' "wsl hold process exited code=$code (distro stopped or wsl --shutdown) -> restart attempt $($attempt + 1) in ${delay}s"
    Start-Sleep -Seconds $delay
  }
} catch {
  Write-HostLog 'error' "host keeper crashed error=$(Format-Error $_) stack=$(Format-Tail $_.ScriptStackTrace)"
  exit 1
}
