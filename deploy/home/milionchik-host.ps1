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
  [int]$ClockCheckEveryMin = 60,
  [string]$NtpServer = 'time.windows.com',
  [int]$ClockWarnWindowsMs = 2000,
  [int]$ClockWarnWslMs = 1000,
  [switch]$Once,
  [switch]$ClockCheckOnly
)

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$script:KeeperVersion = '3'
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

function Get-NtpTimestamp([byte[]]$Data, [int]$Offset) {
  $seconds = [uint64]0
  $fraction = [uint64]0
  for ($i = 0; $i -lt 4; $i++) {
    $seconds = ($seconds -shl 8) -bor $Data[$Offset + $i]
    $fraction = ($fraction -shl 8) -bor $Data[$Offset + 4 + $i]
  }
  (($seconds - 2208988800) * 1000.0) + ($fraction * 1000.0 / 4294967296.0)
}

function Get-NtpOffset([string]$Server, [int]$Samples = 3) {
  $best = $null
  $errors = @()
  for ($n = 1; $n -le $Samples; $n++) {
    $udp = New-Object Net.Sockets.UdpClient
    $udp.Client.ReceiveTimeout = 3000
    try {
      $udp.Connect($Server, 123)
      $request = New-Object byte[] 48
      $request[0] = 0x1B
      $t1 = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
      $sw = [Diagnostics.Stopwatch]::StartNew()
      [void]$udp.Send($request, 48)
      $remote = New-Object Net.IPEndPoint([Net.IPAddress]::Any, 0)
      $data = $udp.Receive([ref]$remote)
      $t4 = $t1 + $sw.Elapsed.TotalMilliseconds
      $mode = $data[0] -band 7
      $stratum = $data[1]
      if ($data.Length -lt 48 -or $mode -ne 4 -or $stratum -eq 0) {
        $errors += "sample $n bad reply bytes=$($data.Length) mode=$mode stratum=$stratum from=$remote"
        Write-HostLog 'debug' "ntp sample $n/$Samples bad reply server=$Server from=$remote bytes=$($data.Length) mode=$mode stratum=$stratum"
        continue
      }
      $t2 = Get-NtpTimestamp $data 32
      $t3 = Get-NtpTimestamp $data 40
      $offset = (($t2 - $t1) + ($t3 - $t4)) / 2
      $rtt = ($t4 - $t1) - ($t3 - $t2)
      Write-HostLog 'debug' "ntp sample $n/$Samples server=$Server from=$remote stratum=$stratum serverMinusWindows=$([Math]::Round($offset))ms rtt=$([Math]::Round($rtt))ms"
      if (-not $best -or $rtt -lt $best.RttMs) {
        $best = [pscustomobject]@{ Ok = $true; WindowsMinusNtpMs = [Math]::Round(-$offset); RttMs = [Math]::Round($rtt); From = "$remote"; Error = '' }
      }
    } catch {
      $cause = $_.Exception
      if ($cause.InnerException) { $cause = $cause.InnerException }
      $socketCode = if ($cause -is [Net.Sockets.SocketException]) { "($($cause.SocketErrorCode))" } else { '' }
      $errors += "sample $n $($cause.GetType().FullName)${socketCode}: $($cause.Message)"
      Write-HostLog 'debug' "ntp sample $n/$Samples failed server=$Server error=$(Format-Error $_)"
      if ($cause -is [Net.Sockets.SocketException] -and @('HostNotFound', 'NoData', 'TryAgain') -contains "$($cause.SocketErrorCode)") {
        Write-HostLog 'debug' "ntp server name not resolved server=$Server code=$($cause.SocketErrorCode) -> no more samples"
        break
      }
    } finally {
      $udp.Close()
    }
  }
  if ($best) { return $best }
  [pscustomobject]@{ Ok = $false; WindowsMinusNtpMs = $null; RttMs = $null; From = ''; Error = ($errors -join '; ') }
}

function Get-WslClockOffset([int]$Samples = 3) {
  $best = $null
  $last = ''
  for ($n = 1; $n -le $Samples; $n++) {
    $before = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $r = Invoke-Wsl @('date', '+%s%3N') 30
    $after = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $text = $r.Out.Trim()
    if ($r.Code -ne 0 -or $text -notmatch '^\d{13}$') {
      $last = "sample $n code=$($r.Code) timedOut=$($r.TimedOut) out=$(Format-Tail $r.Out) stderr=$(Format-Tail $r.Err)"
      Write-HostLog 'debug' "wsl clock sample $n/$Samples failed $last"
      continue
    }
    $offset = [int64]$text - (($before + $after) / 2)
    $half = ($after - $before) / 2
    Write-HostLog 'debug' "wsl clock sample $n/$Samples wslMinusWindows=$([Math]::Round($offset))ms uncertainty=$([Math]::Round($half))ms"
    if (-not $best -or $half -lt $best.UncertaintyMs) {
      $best = [pscustomobject]@{ Ok = $true; WslMinusWindowsMs = [Math]::Round($offset); UncertaintyMs = [Math]::Round($half); Error = '' }
    }
  }
  if ($best) { return $best }
  [pscustomobject]@{ Ok = $false; WslMinusWindowsMs = $null; UncertaintyMs = $null; Error = $last }
}

function Test-Clock {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  try {
    $ntp = Get-NtpOffset $NtpServer
    $wsl = Get-WslClockOffset
    $sync = Invoke-Wsl @('systemctl', 'is-active', 'systemd-timesyncd') 30
    $timesyncd = Format-Tail $sync.Out
    if (-not $timesyncd) { $timesyncd = "unknown(code=$($sync.Code) stderr=$(Format-Tail $sync.Err))" }
    $service = Get-Service -Name 'W32Time'
    $w32time = "$($service.Status)/$($service.StartType)"
    $problems = @()
    if ($ntp.Ok) {
      $windowsPart = "windowsMinusNtp=$($ntp.WindowsMinusNtpMs)ms (server=$NtpServer from=$($ntp.From) rtt=$($ntp.RttMs)ms)"
      if ([Math]::Abs($ntp.WindowsMinusNtpMs) -gt $ClockWarnWindowsMs) {
        $problems += "Windows clock is off NTP by more than ${ClockWarnWindowsMs}ms (W32Time must run: w32tm /query /status, Settings > Time > Sync now)"
      }
    } else {
      $windowsPart = "windowsMinusNtp=unknown (server=$NtpServer error=$($ntp.Error))"
      $problems += "NTP server did not answer, Windows clock not checked"
    }
    if ($wsl.Ok) {
      $wslPart = "wslMinusWindows=$($wsl.WslMinusWindowsMs)ms (+-$($wsl.UncertaintyMs)ms)"
      if ([Math]::Abs($wsl.WslMinusWindowsMs) -gt $ClockWarnWslMs) {
        $problems += "WSL clock is off Windows by more than ${ClockWarnWslMs}ms (WSL chronyd should keep them together; is systemd-timesyncd back?)"
      }
    } else {
      $wslPart = "wslMinusWindows=unknown (error=$($wsl.Error))"
      $problems += 'WSL clock not read'
    }
    if ($timesyncd -eq 'active' -or $timesyncd -eq 'activating') {
      $problems += "systemd-timesyncd is running in the distro again: it fights the WSL clock sync (turn off: wsl -d $Distro -u root --exec timedatectl set-ntp false)"
    }
    if ($service.Status -ne 'Running') {
      $problems += 'W32Time is not running: Windows syncs its clock about once a day only (rerun install-task.ps1 as administrator)'
    }
    $line = "clock check $windowsPart $wslPart timesyncd=$timesyncd w32time=$w32time in $($sw.ElapsedMilliseconds)ms"
    if ($problems.Count -gt 0) {
      Write-HostLog 'warn' "$line -> $($problems -join '; ')"
      return $false
    }
    Write-HostLog 'info' $line
    return $true
  } catch {
    Write-HostLog 'warn' "clock check failed in $($sw.ElapsedMilliseconds)ms error=$(Format-Error $_)"
    return $false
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
  $lastClock = [Diagnostics.Stopwatch]::StartNew()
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
    if ($lastClock.Elapsed.TotalMinutes -ge $ClockCheckEveryMin) {
      Test-Clock | Out-Null
      $lastClock.Restart()
    }
  }
  $Hold.ExitCode
}

try {
  Write-HostLog 'info' "host keeper started version=$script:KeeperVersion distro=$Distro port=$Port appDir=$AppDir logFile=$script:LogFile logLevel=$LogLevel user=$env:USERNAME session=$([Diagnostics.Process]::GetCurrentProcess().SessionId) interactive=$([Environment]::UserInteractive) once=$Once clockCheckOnly=$ClockCheckOnly clockEvery=${ClockCheckEveryMin}min ntp=$NtpServer warnWindows=${ClockWarnWindowsMs}ms warnWsl=${ClockWarnWslMs}ms ps=$($PSVersionTable.PSVersion)"
  if ($ClockCheckOnly) {
    $ok = Test-Clock
    Write-HostLog 'info' "clock check only finished ok=$ok in $($script:Started.ElapsedMilliseconds)ms"
    if ($ok) { exit 0 } else { exit 1 }
  }
  Test-PowerSettings
  if ($Once) {
    $hold = Start-Hold
    $ok = Start-Stack
    Test-Clock | Out-Null
    Write-HostLog 'info' "once run finished ok=$ok in $($script:Started.ElapsedMilliseconds)ms (hold process left running pid=$($hold.Id))"
    if ($ok) { exit 0 } else { exit 1 }
  }
  $attempt = 0
  while ($true) {
    $attempt++
    $hold = Start-Hold
    $ok = Start-Stack
    if (-not $ok) { Write-HostLog 'warn' "stack start attempt $attempt not healthy yet, watching and retrying" }
    Test-Clock | Out-Null
    $code = Watch-Stack $hold
    $delay = [Math]::Min(60, 10 * $attempt)
    Write-HostLog 'warn' "wsl hold process exited code=$code (distro stopped or wsl --shutdown) -> restart attempt $($attempt + 1) in ${delay}s"
    Start-Sleep -Seconds $delay
  }
} catch {
  Write-HostLog 'error' "host keeper crashed error=$(Format-Error $_) stack=$(Format-Tail $_.ScriptStackTrace)"
  exit 1
}
