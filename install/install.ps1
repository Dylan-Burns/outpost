# Outpost installer for Windows: turns a Windows PC you own into an offline
# knowledge server. Safe to run again: it upgrades in place and keeps your
# content.
#
# In a PowerShell window opened with "Run as administrator":
#
#   irm https://projectoutpost.org/install.ps1 | iex
#
# With options, the same script is run as a block:
#
#   & ([scriptblock]::Create((irm https://projectoutpost.org/install.ps1))) -WithAI
#
# Options:
#   -WithAI              show how to add the AI assistant (Ollama) when it is
#                        not installed yet
#   -DataDir DIR         where content is stored (default C:\ProgramData\Outpost)
#   -Port N              dashboard port (default 8080)
#   -LibraryPort N       library port (default 8081)
#   -Version V           install a specific release instead of the latest
#   -NoFirewall          do not add a Windows Firewall rule
#   -NoOpen              do not open the setup page in the browser
#   -Uninstall           remove Outpost (keeps content unless -Purge)
#   -Purge               with -Uninstall, delete the content and settings too
#   -Yes                 do not ask questions
#
# Written for Windows PowerShell 5.1, which every Windows 10 and 11 has, and
# kept to plain ASCII so it reads the same however it was downloaded.
param(
  [switch]$WithAI,
  [string]$DataDir = '',
  [int]$Port = 0,
  [int]$LibraryPort = 0,
  [string]$Version = '',
  [switch]$NoFirewall,
  [switch]$NoOpen,
  [switch]$Uninstall,
  [switch]$Purge,
  [switch]$Yes
)

# Everything runs inside one block, called on the last line with the options
# above. Its functions and settings end with it, so nothing is left behind in
# the PowerShell window the line was pasted into, and that window is never
# closed: the block returns, it does not exit. Its last word is whether it
# failed.
$OutpostResult = @(& {
param([hashtable]$Opt)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Site = 'https://projectoutpost.org'
if ($env:OUTPOST_SITE) { $Site = $env:OUTPOST_SITE.TrimEnd('/') }
$ReleaseKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBrMpCCBsGNt2QYPvv84kSXqzkIMJIvTJAgadKprEcLV outpost-release'
# kiwix-tools and pmtiles as their publishers build them for 64-bit Windows,
# pinned by checksum. Kiwix has not published 3.8.2 for Windows.
$KiwixVersion = '3.8.1'
$KiwixZip = "kiwix-tools_win-x86_64-$KiwixVersion.zip"
$KiwixSha = 'fcd01ed2b93e9a68632c7863c83b9f66bf64406a66357be1df7b8b75596f3e45'
$PmtilesVersion = '1.31.2'
$PmtilesZip = "go-pmtiles_${PmtilesVersion}_Windows_x86_64.zip"
$PmtilesSha = 'a658baa4d7e55020aef6ca17bd9ff9faa1582671266b36f58c52db0ac8e785a1'
$FirstWindowsRelease = '1.5.0'

$Service = 'Outpost'                               # must match serviceName in platform_windows.go
$RegKey = 'HKLM:\SOFTWARE\Outpost'                 # must match settingsKey in platform_windows.go
$FirewallRule = 'Outpost-Node'
$Prefix = Join-Path $env:ProgramFiles 'Outpost'    # only administrators can change what is under Program Files
$Bin = Join-Path $Prefix 'bin'
$Exe = Join-Path $Bin 'outpost.exe'
$DefaultData = Join-Path $env:ProgramData 'Outpost'
# The accounts are named by their numbers, which are the same on every
# Windows; their names change with the language.
$SidSystem = 'S-1-5-18'
$SidAdmins = 'S-1-5-32-544'
$SidService = 'S-1-5-19'                           # LocalService: an account with no rights of its own
$ServiceAccount = 'NT AUTHORITY\LocalService'

$WithAI = [bool]$Opt['WithAI']; $DataDir = [string]$Opt['DataDir']; $Port = [int]$Opt['Port']
$LibPort = [int]$Opt['LibraryPort']; $Version = [string]$Opt['Version']; $Firewall = -not [bool]$Opt['NoFirewall']
$Open = -not [bool]$Opt['NoOpen']; $Uninstall = [bool]$Opt['Uninstall']; $Purge = [bool]$Opt['Purge']; $Yes = [bool]$Opt['Yes']
$Interactive = $false
try { $Interactive = [Environment]::UserInteractive -and -not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected } catch { $Interactive = $false }
$Work = ''

function Say([string]$Text) { Write-Host '==> ' -ForegroundColor Green -NoNewline; Write-Host $Text }
function Note([string]$Text) { Write-Host "    $Text" -ForegroundColor DarkGray }
# Die stops the installer with a message meant for the person reading it.
function Die([string]$Text) { throw "OUTPOST-STOP: $Text" }

# Run starts a program and returns how it ended. What the program prints is
# dropped: under "stop on error", Windows PowerShell would take a line on its
# error stream for a failure of the script.
function Run([string]$File, [string[]]$Arguments) {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    & $File @Arguments *> $null
    return $LASTEXITCODE
  } catch {
    return -1 # Windows could not start it at all
  } finally {
    $ErrorActionPreference = $old
  }
}

function Cur([string]$Name) { # a setting from an earlier install, or ''
  try { return [string](Get-ItemProperty -LiteralPath $RegKey -Name $Name -ErrorAction Stop).$Name } catch { return '' }
}

function Sha256-Is([string]$File, [string]$Expected) { # true only for an exact, full-length match
  if ($Expected -notmatch '^[0-9a-f]{64}$') { return $false }
  return ((Get-FileHash -Algorithm SHA256 -LiteralPath $File).Hash.ToLowerInvariant() -eq $Expected)
}

function Service-State { # 'Running', 'Stopped', ... or '' when there is no such service
  $s = Get-Service -Name $Service -ErrorAction SilentlyContinue
  if ($s) { return [string]$s.Status }
  return ''
}

function Our-Processes { # programs still running out of the install folder
  $under = $Bin + '\'
  $found = @()
  foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
    $path = ''
    try { $path = [string]$p.Path } catch { $path = '' }
    if ($path -and $path.StartsWith($under, [StringComparison]::OrdinalIgnoreCase)) { $found += $p }
  }
  return ,$found
}

function Stop-Node { # stop the service and wait until Windows has let go of its files
  $s = Get-Service -Name $Service -ErrorAction SilentlyContinue
  if ($s -and $s.Status -ne 'Stopped') {
    try { Stop-Service -Name $Service -Force -ErrorAction Stop } catch { }
    try { $s.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(40)) } catch { }
  }
  # The library engine follows the node out a moment later. A program that is
  # still running cannot be replaced or removed on Windows.
  $deadline = (Get-Date).AddSeconds(15)
  while ($true) {
    $left = Our-Processes
    if ($left.Count -eq 0) { break }
    if ((Get-Date) -gt $deadline) {
      foreach ($p in $left) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } }
      Start-Sleep -Seconds 1
      break
    }
    Start-Sleep -Milliseconds 300
  }
}

# Remove-Tree deletes a folder and what is in it. A link inside it is removed
# as a link: what it points at is left alone. A virus scanner may hold a file
# for a moment, so it tries a few times.
function Remove-Tree([string]$Path) {
  for ($i = 0; $i -lt 6; $i++) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try { [System.IO.Directory]::Delete($Path, $true); return } catch { Start-Sleep -Milliseconds 700 }
  }
  if (Test-Path -LiteralPath $Path) { Die "could not delete $Path. Close anything that has it open and run this again." }
}

function Move-Folder([string]$From, [string]$To) {
  for ($i = 0; $i -lt 8; $i++) {
    try { [System.IO.Directory]::Move($From, $To); return } catch { if ($i -eq 7) { throw } }
    Start-Sleep -Milliseconds 700
  }
}

# Set-Private makes a folder the administrators' and the system's alone. The
# service account is let in when asked: to read, or to read and write. What
# the folder had before is replaced, so nothing granted earlier, or handed
# down from the folder above, survives.
function Set-Private([string]$Path, [string]$ServiceRights) {
  $acl = New-Object System.Security.AccessControl.DirectorySecurity
  $acl.SetAccessRuleProtection($true, $false)
  $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
  $none = [System.Security.AccessControl.PropagationFlags]::None
  $allow = [System.Security.AccessControl.AccessControlType]::Allow
  $grants = @(@($SidSystem, 'FullControl'), @($SidAdmins, 'FullControl'))
  if ($ServiceRights) { $grants += ,@($SidService, $ServiceRights) }
  foreach ($g in $grants) {
    $who = New-Object System.Security.Principal.SecurityIdentifier($g[0])
    $rights = [System.Security.AccessControl.FileSystemRights]$g[1]
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($who, $rights, $inherit, $none, $allow)))
  }
  $acl.SetOwner((New-Object System.Security.Principal.SecurityIdentifier($SidAdmins)))
  Set-Acl -LiteralPath $Path -AclObject $acl
}

function Lan-Address { # the address other devices on the network use for this PC
  try {
    $u = New-Object System.Net.Sockets.UdpClient
    try {
      $u.Connect('1.1.1.1', 80) # nothing is sent: this only asks Windows which adapter it would use
      return $u.Client.LocalEndPoint.Address.ToString()
    } finally { $u.Close() }
  } catch { return '' }
}

function Node-Answers([int]$OnPort) {
  try {
    $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$OnPort/api/status" -TimeoutSec 3
    return ($r.StatusCode -eq 200)
  } catch { return $false }
}

function Port-Busy([int]$OnPort) { # true when another program listens on the port
  if ((Service-State) -eq 'Running') { return $false }
  try { $l = @(Get-NetTCPConnection -State Listen -LocalPort $OnPort -ErrorAction Stop) } catch { return $false }
  return ($l.Count -gt 0)
}

try {
  # ------------------------------------------------------------ this computer
  $me = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
  if (-not $me.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Die 'run the installer as an administrator: right-click the Start button, choose "Terminal (Admin)" or "Windows PowerShell (Admin)", and paste the line there.'
  }
  if (-not [Environment]::Is64BitProcess) {
    Die 'this is the 32-bit PowerShell. Use the ordinary "Windows PowerShell" (not the one marked x86) on 64-bit Windows.'
  }
  $os = [Environment]::OSVersion.Version
  if ($os.Major -lt 10 -or $os.Build -lt 17763) {
    Die "Outpost needs Windows 10 (version 1809 or later) or Windows 11. This PC runs Windows $os."
  }
  $Arch = [string]$env:PROCESSOR_ARCHITECTURE
  if ($Arch -eq 'ARM64' -and $os.Build -lt 22000) {
    Die 'on an ARM PC, Outpost needs Windows 11: it runs as a 64-bit Intel program, which Windows 10 on ARM cannot run.'
  }
  if ($Arch -ne 'AMD64' -and $Arch -ne 'ARM64') { Die "this processor ($Arch) is not supported. Outpost runs on 64-bit Windows." }

  if ($Port -ne 0 -and ($Port -lt 1 -or $Port -gt 65535)) { Die '-Port must be a number from 1 to 65535' }
  if ($LibPort -ne 0 -and ($LibPort -lt 1 -or $LibPort -gt 65535)) { Die '-LibraryPort must be a number from 1 to 65535' }
  if ($Version -and $Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { Die "-Version looks wrong: $Version" }
  if ($DataDir) {
    $DataDir = $DataDir.TrimEnd('\')
    if ($DataDir -notmatch '^[A-Za-z]:\\[A-Za-z0-9\\._ -]+$' -or $DataDir -match '\\\.|\.\\|\\\\| \\|\\ |[. ]$') {
      Die '-DataDir must be a full path on a drive, such as D:\Outpost, made of letters, digits, spaces and . _ -'
    }
  }

  $Sc = Join-Path $env:SystemRoot 'System32\sc.exe'

  # ---------------------------------------------------------------- uninstall
  if ($Uninstall) {
    $existing = Cur 'OUTPOST_DATA_DIR'
    if (-not $existing) { $existing = $DefaultData }
    $hasData = (Test-Path -LiteralPath (Join-Path $existing 'state.json')) -or (Test-Path -LiteralPath (Join-Path $existing 'content'))
    # A library can be days of downloading. Someone at the keyboard is asked
    # before it is deleted; a script says -Yes, and is not asked.
    if ($Purge -and $hasData -and -not $Yes -and $Interactive) {
      Write-Host ''
      Write-Host '  This removes Outpost and deletes everything it stored: the library, the maps,'
      Write-Host "  your password and your settings, in $existing."
      Write-Host '  Installing again afterwards starts from the beginning.'
      Write-Host ''
      $ans = Read-Host '  Delete it all? [y/N]'
      if ($ans -notmatch '^(y|yes)$') {
        Say 'Nothing was removed.'
        Note 'To remove the program but keep your downloads, leave off -Purge.'
        return $false
      }
    }
    Say 'Removing Outpost'
    Stop-Node
    if (Service-State) {
      if ((Run $Sc @('delete', $Service)) -ne 0) { Die 'Windows would not remove the Outpost service. Close the Services window if it is open and run this again.' }
    }
    try { Get-NetFirewallRule -Name $FirewallRule -ErrorAction Stop | Remove-NetFirewallRule -ErrorAction Stop } catch { }
    Remove-Tree $Prefix
    $again = "irm $Site/install.ps1 | iex"
    if ($Purge) {
      if ($hasData) { Remove-Tree $existing; Note "deleted $existing" }
      if (Test-Path -LiteralPath $RegKey) { Remove-Item -LiteralPath $RegKey -Recurse -Force }
      Note 'Ollama, the separate program behind the AI assistant, was left alone if you had it.'
      Say 'Outpost is gone from this computer.'
      Note 'Installing again starts from the beginning, with a new setup code:'
      Note "    $again"
    } else {
      Note "your library and settings are still in $existing."
      Note 'Installing again picks them up, with the same password.'
      Note 'To delete them as well and start fresh:'
      Note "    & ([scriptblock]::Create((irm $Site/install.ps1))) -Uninstall -Purge"
      Note 'Ollama, the separate program behind the AI assistant, was left alone if you had it.'
      Say 'Done.'
    }
    return $false
  }

  Write-Host ''
  Write-Host 'Outpost installer'
  Write-Host ''

  # -------------------------------------------------------------------- tools
  # Both come with Windows. They are taken from Windows' own folders and never
  # looked up along the PATH, which can hold folders anyone may write to.
  $Curl = Join-Path $env:SystemRoot 'System32\curl.exe'
  if (-not (Test-Path -LiteralPath $Curl)) { $Curl = '' }
  $SshKeygen = ''
  foreach ($c in @((Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'), (Join-Path $env:ProgramFiles 'OpenSSH\ssh-keygen.exe'))) {
    if (-not $SshKeygen -and (Test-Path -LiteralPath $c)) { $SshKeygen = $c }
  }
  if (-not $SshKeygen) {
    Die ('Windows'' "OpenSSH Client" is missing; the installer uses it to check that the download is genuine. ' +
      'Add it under Settings > System > Optional features, or run:  Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0   then run this installer again.')
  }
  $sshVersion = $null
  try { $sshVersion = [version](((Get-Item -LiteralPath $SshKeygen).VersionInfo.ProductVersion -replace '[^0-9.].*$', '')) } catch { $sshVersion = $null }
  if ($sshVersion -and $sshVersion -lt [version]'8.1') {
    Die "this Windows' OpenSSH ($sshVersion) is too old to check signatures (need 8.1 or later). Install Windows updates and run this again."
  }

  function Fetch([string]$Url, [string]$Out, [string]$Label) { # true when the file arrived
    if (-not $Url.StartsWith('https://')) { Die "refusing to download from $Url" }
    if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }
    if ($Curl) {
      $a = @('-fL', '--proto', '=https', '--tlsv1.2', '--retry', '4', '--retry-delay', '2', '--connect-timeout', '20', '-o', $Out)
      # At a keyboard a large file shows a bar that fills; in a log, nothing but errors.
      if ($Label -and $Interactive) { $a += '-#' } else { $a += '-sS' }
      $a += $Url
      $old = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      try { & $Curl @a; $code = $LASTEXITCODE } finally { $ErrorActionPreference = $old }
      if ($code -ne 0) { return $false }
    } else {
      try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Out
      } catch { Note $_.Exception.Message; return $false }
    }
    if (-not (Test-Path -LiteralPath $Out)) { return $false }
    if ($Label) { Note ('{0}: {1:0.0} MB' -f $Label, ((Get-Item -LiteralPath $Out).Length / 1MB)) }
    return $true
  }

  # Verify-Sig checks FILE against SIGFILE with the release key. ssh-keygen
  # reads the file on its input, and it must get the very bytes that were
  # signed. A PowerShell pipe rewrites line ends, and .NET's own pipe can put
  # a byte-order mark in front, so the file is handed over by cmd.exe, whose
  # "<" passes the file itself.
  function Verify-Sig([string]$Namespace, [string]$File, [string]$SigFile) {
    $allowed = Join-Path $Work 'allowed_signers'
    $said = Join-Path $Work 'ssh-keygen.txt'
    [System.IO.File]::WriteAllText($allowed, "outpost-release $ReleaseKey`n", (New-Object System.Text.ASCIIEncoding))
    foreach ($path in @($SshKeygen, $allowed, $File, $SigFile, $said)) {
      if ($path -match '[&|<>^%!"]') { Die "cannot check signatures with this character in a path: $path" }
    }
    $line = '"{0}" -Y verify -f "{1}" -I outpost-release -n {2} -s "{3}" < "{4}" > "{5}" 2>&1' -f $SshKeygen, $allowed, $Namespace, $SigFile, $File, $said
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:ComSpec
    # /s: cmd takes off the outermost pair of quotes and reads the rest as written.
    $psi.Arguments = '/d /s /c "' + $line + '"'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) {
      $why = ''
      try { $why = ([System.IO.File]::ReadAllText($said)).Trim() } catch { $why = '' }
      if ($why) { Note "ssh-keygen: $why" }
    }
    return ($p.ExitCode -eq 0)
  }

  # Everything is downloaded and unpacked below Program Files, where only an
  # administrator can swap a file between its check and its use.
  if (-not (Test-Path -LiteralPath $Prefix)) { New-Item -ItemType Directory -Path $Prefix -Force | Out-Null }
  if (((Get-Item -LiteralPath $Prefix -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { Die "$Prefix is a link. Remove it and run this again." }
  $Work = Join-Path $Prefix 'install.tmp'
  Remove-Tree $Work
  New-Item -ItemType Directory -Path $Work -Force | Out-Null

  # ------------------------------------------------------------------ release
  if (-not $Version) {
    if (-not (Fetch "$Site/releases/latest.json" (Join-Path $Work 'latest.json') '')) { Die "cannot reach $Site. Is this PC online?" }
    if (-not (Fetch "$Site/releases/latest.json.sig" (Join-Path $Work 'latest.json.sig') '')) { Die 'cannot download the release list signature' }
    if (-not (Verify-Sig 'outpost-release-index' (Join-Path $Work 'latest.json') (Join-Path $Work 'latest.json.sig'))) {
      Die "the release list signature does not verify. Do not continue; report it at $Site."
    }
    $listed = [System.IO.File]::ReadAllText((Join-Path $Work 'latest.json'))
    if ($listed -match '"version"\s*:\s*"([0-9]+\.[0-9]+\.[0-9]+)"') { $Version = $Matches[1] } else { Die 'the release list looks wrong' }
    if (Test-Path -LiteralPath $Exe) {
      $installed = ''
      try { $installed = [string](& $Exe version) } catch { $installed = '' }
      if ($installed -match '^[0-9]+\.[0-9]+\.[0-9]+$' -and [version]$installed -gt [version]$Version) {
        Die "Outpost $installed is newer than the published $Version. To go back on purpose, pass -Version $Version."
      }
    }
  }
  $Rel = "$Site/releases/v$Version"
  $Zip = "outpost-$Version-windows-amd64.zip"
  Say "Downloading Outpost $Version (Windows, 64-bit)"
  if (-not (Fetch "$Rel/SHA256SUMS" (Join-Path $Work 'SHA256SUMS') '')) { Die "cannot download $Rel/SHA256SUMS" }
  if (-not (Fetch "$Rel/SHA256SUMS.sig" (Join-Path $Work 'SHA256SUMS.sig') '')) { Die 'cannot download the release signature' }
  if (-not (Verify-Sig 'outpost-release' (Join-Path $Work 'SHA256SUMS') (Join-Path $Work 'SHA256SUMS.sig'))) {
    Die "the release signature does not verify. Do not use this download; report it at $Site."
  }
  Note 'release signature verified'
  $want = ''
  foreach ($line in [System.IO.File]::ReadAllLines((Join-Path $Work 'SHA256SUMS'))) {
    $parts = $line -split '\s+', 2
    if ($parts.Count -eq 2 -and $parts[1].Trim().TrimStart('*') -eq $Zip) { $want = $parts[0].ToLowerInvariant() }
  }
  if (-not $want) { Die "Outpost $Version was not published for Windows. Windows support starts with version $FirstWindowsRelease." }
  if (-not (Fetch "$Rel/$Zip" (Join-Path $Work $Zip) "Outpost $Version")) { Die "cannot download $Rel/$Zip" }
  if (-not (Sha256-Is (Join-Path $Work $Zip) $want)) { Die 'the download does not match its signed checksum' }
  Note 'checksum verified'

  Say "Downloading kiwix-tools $KiwixVersion and pmtiles $PmtilesVersion"
  if (-not (Fetch "https://download.kiwix.org/release/kiwix-tools/$KiwixZip" (Join-Path $Work $KiwixZip) "kiwix-tools $KiwixVersion")) { Die 'cannot download kiwix-tools' }
  if (-not (Sha256-Is (Join-Path $Work $KiwixZip) $KiwixSha)) { Die 'kiwix-tools does not match its pinned checksum' }
  if (-not (Fetch "https://github.com/protomaps/go-pmtiles/releases/download/v$PmtilesVersion/$PmtilesZip" (Join-Path $Work $PmtilesZip) "pmtiles $PmtilesVersion")) { Die 'cannot download pmtiles' }
  if (-not (Sha256-Is (Join-Path $Work $PmtilesZip) $PmtilesSha)) { Die 'pmtiles does not match its pinned checksum' }
  Note 'checksums verified'

  $x = Join-Path $Work 'x'
  Expand-Archive -LiteralPath (Join-Path $Work $Zip) -DestinationPath (Join-Path $x 'outpost') -Force
  Expand-Archive -LiteralPath (Join-Path $Work $KiwixZip) -DestinationPath (Join-Path $x 'kiwix') -Force
  Expand-Archive -LiteralPath (Join-Path $Work $PmtilesZip) -DestinationPath (Join-Path $x 'pmtiles') -Force
  $parts = @((Join-Path $x 'outpost\outpost.exe'), (Join-Path $x 'kiwix\kiwix-serve.exe'), (Join-Path $x 'kiwix\kiwix-manage.exe'), (Join-Path $x 'pmtiles\pmtiles.exe'))
  foreach ($f in $parts) {
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { Die "a downloaded archive is missing $(Split-Path -Leaf $f)" }
  }

  # ----------------------------------------------------------------- settings
  if (-not $DataDir) { $DataDir = Cur 'OUTPOST_DATA_DIR' }
  if (-not $DataDir) { $DataDir = $DefaultData }
  if ($Port -eq 0) { $Port = [int]((Cur 'OUTPOST_LISTEN') -replace '^.*:', '' -replace '[^0-9]', '' -replace '^$', '0') }
  if ($Port -eq 0) { $Port = 8080 }
  if ($LibPort -eq 0) { $LibPort = [int]((Cur 'OUTPOST_LIBRARY_LISTEN') -replace '^.*:', '' -replace '[^0-9]', '' -replace '^$', '0') }
  if ($LibPort -eq 0) { $LibPort = 8081 }
  if ($Port -eq $LibPort) { Die 'the dashboard and library ports must differ' }
  foreach ($p in @($Port, $LibPort)) {
    if (Port-Busy $p) { Die "port $p is already in use. Run again with -Port and -LibraryPort to pick free ones." }
  }
  # The content folder is looked at now, before anything is installed.
  $dataOurs = $false
  if (Test-Path -LiteralPath $DataDir) {
    $item = Get-Item -LiteralPath $DataDir -Force
    if (-not $item.PSIsContainer) { Die "$DataDir is a file, not a folder." }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { Die "$DataDir is a link. Give -DataDir the real folder." }
    # The folder is about to be closed to everyone but Outpost, along with
    # all that is in it. That is only right for an empty folder, or for one
    # an earlier install made. A folder holding anything else is refused: it
    # may be someone's documents, or files put there to be taken for a node's.
    if (@(Get-ChildItem -LiteralPath $DataDir -Force | Select-Object -First 1).Count -gt 0) {
      $owner = ''
      try { $owner = (Get-Acl -LiteralPath $DataDir).GetOwner([System.Security.Principal.SecurityIdentifier]).Value } catch { $owner = '' }
      $ours = (Test-Path -LiteralPath (Join-Path $DataDir 'state.json') -PathType Leaf) -and (@($SidAdmins, $SidSystem) -contains $owner)
      if (-not $ours) {
        Die "$DataDir already has files in it that are not an Outpost's. Give -DataDir an empty folder: it becomes private to Outpost."
      }
      $dataOurs = $true
    }
  }
  $binPath = '"' + $Exe + '" serve'
  $registered = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Service'" -ErrorAction SilentlyContinue
  if ($registered -and [string]$registered.PathName -ne $binPath) {
    Die "this PC already has a different service named $Service ($($registered.PathName)). Remove it before installing Outpost."
  }

  # -------------------------------------------------- Microsoft's C++ runtime
  # kiwix-tools is built with Microsoft's compiler and needs its runtime,
  # which many PCs have from other programs and a fresh Windows does not.
  $sys32 = Join-Path $env:SystemRoot 'System32'
  $haveRuntime = $true
  foreach ($dll in @('vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll')) {
    if (-not (Test-Path -LiteralPath (Join-Path $sys32 $dll))) { $haveRuntime = $false }
  }
  if (-not $haveRuntime) {
    Say 'Installing the Microsoft Visual C++ runtime (from microsoft.com)'
    $redistName = 'vc_redist.x64.exe'
    if ($Arch -eq 'ARM64') { $redistName = 'vc_redist.arm64.exe' }
    $redist = Join-Path $Work $redistName
    if (-not (Fetch "https://aka.ms/vs/17/release/$redistName" $redist 'Visual C++ runtime')) { Die 'cannot download the Microsoft Visual C++ runtime' }
    # Microsoft renews this file, so it cannot be pinned by checksum. Windows
    # checks instead that Microsoft signed it.
    $sig = Get-AuthenticodeSignature -LiteralPath $redist
    if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
      Die 'the Microsoft Visual C++ runtime download is not signed by Microsoft. Do not continue.'
    }
    $proc = Start-Process -FilePath $redist -ArgumentList @('/install', '/quiet', '/norestart') -Wait -PassThru
    # 3010: installed, wants a restart some time. 1638: a newer one is there already.
    if (@(0, 3010, 1638) -notcontains $proc.ExitCode) { Die "the Microsoft Visual C++ runtime did not install (code $($proc.ExitCode))." }
  }

  # ------------------------------------------------------------------ install
  Say "Installing to $Prefix"
  $new = Join-Path $Prefix 'bin.new'
  $oldBin = Join-Path $Prefix 'bin.old'
  Remove-Tree $new
  New-Item -ItemType Directory -Path $new -Force | Out-Null
  Copy-Item -LiteralPath (Join-Path $x 'outpost\outpost.exe') -Destination $new
  Copy-Item -LiteralPath (Join-Path $x 'pmtiles\pmtiles.exe') -Destination $new
  # The library engine and the libraries it is linked with.
  foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $x 'kiwix') -File | Where-Object { $_.Name -match '^kiwix-(serve|manage)\.exe$' -or $_.Extension -eq '.dll' })) {
    Copy-Item -LiteralPath $f.FullName -Destination $new
  }
  if ((Run (Join-Path $new 'outpost.exe') @('version')) -ne 0) { Die 'the downloaded program does not run on this PC' }
  if ((Run (Join-Path $new 'kiwix-serve.exe') @('--version')) -ne 0) { Die 'the library engine (kiwix-serve) does not run on this PC' }
  if ((Run (Join-Path $new 'pmtiles.exe') @('version')) -ne 0) { Die 'the map tool (pmtiles) does not run on this PC' }

  # The content folder: the service account reads and writes it, an
  # administrator may look, and nobody else can.
  if (-not (Test-Path -LiteralPath $DataDir)) {
    try { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null } catch { Die "cannot create ${DataDir}: $($_.Exception.Message)" }
  }
  try { Set-Private $DataDir 'Modify' } catch {
    Die "cannot protect ${DataDir}: $($_.Exception.Message) The content folder must be on a drive formatted as NTFS."
  }
  # The folder is closed now, so this second look is the last word. Between
  # the first look and this one another account on the PC could have swapped
  # the folder for a link, or put files in an empty one to be taken for the
  # node's own. Either is refused.
  if (((Get-Item -LiteralPath $DataDir -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    Die "$DataDir became a link while Outpost was installing. Remove it and run the installer again."
  }
  if (-not $dataOurs -and @(Get-ChildItem -LiteralPath $DataDir -Force | Select-Object -First 1).Count -gt 0) {
    Die "files appeared in $DataDir while Outpost was installing, and they are not Outpost's. Remove the folder and run the installer again."
  }

  # A running program cannot be replaced on Windows, so the node is stopped
  # for the moment it takes to swap the folders.
  Stop-Node
  Remove-Tree $oldBin
  if (Test-Path -LiteralPath $Bin) { Move-Folder $Bin $oldBin }
  try { Move-Folder $new $Bin } catch {
    if (Test-Path -LiteralPath $oldBin) { Move-Folder $oldBin $Bin }
    Die "could not put the new program in place: $($_.Exception.Message)"
  }
  Remove-Tree $oldBin

  # Settings live in the registry under HKEY_LOCAL_MACHINE, which only an
  # administrator can change. The service and the outpost command read them.
  if (-not (Test-Path -LiteralPath $RegKey)) { New-Item -Path $RegKey -Force | Out-Null }
  Set-ItemProperty -LiteralPath $RegKey -Name 'OUTPOST_DATA_DIR' -Value $DataDir
  Set-ItemProperty -LiteralPath $RegKey -Name 'OUTPOST_BIN_DIR' -Value $Bin
  Set-ItemProperty -LiteralPath $RegKey -Name 'OUTPOST_LISTEN' -Value ":$Port"
  Set-ItemProperty -LiteralPath $RegKey -Name 'OUTPOST_LIBRARY_LISTEN' -Value ":$LibPort"
  if (-not (Cur 'OUTPOST_OLLAMA_URL')) { Set-ItemProperty -LiteralPath $RegKey -Name 'OUTPOST_OLLAMA_URL' -Value 'http://127.0.0.1:11434' }

  # ------------------------------------------------------------------ service
  # A Windows service that starts with the PC, before anyone signs in, and
  # runs as LocalService: an account that can write to the content folder and
  # to nothing else of yours.
  if (-not $registered) {
    New-Service -Name $Service -BinaryPathName $binPath -DisplayName 'Outpost' -StartupType Automatic `
      -Description 'Outpost offline knowledge server (projectoutpost.org)' | Out-Null
  }
  $null = Run $Sc @('config', $Service, 'start=', 'auto', 'obj=', $ServiceAccount)
  $registered = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Service'"
  if (([string]$registered.StartName -replace '\s', '') -ne ($ServiceAccount -replace '\s', '')) {
    # Some builds of sc.exe want an empty password spelled out, which
    # PowerShell cannot pass on. Windows' management interface can.
    $null = Invoke-CimMethod -InputObject $registered -MethodName Change -Arguments @{ StartName = $ServiceAccount; StartPassword = '' }
    $registered = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Service'"
  }
  if (([string]$registered.StartName -replace '\s', '') -ne ($ServiceAccount -replace '\s', '')) {
    Die "could not make the Outpost service run as $ServiceAccount (it is set to run as $($registered.StartName)). Nothing was started."
  }
  # Should the node ever stop by itself, Windows starts it again.
  $null = Run $Sc @('failure', $Service, 'reset=', '86400', 'actions=', 'restart/5000/restart/5000/restart/30000')
  $null = Run $Sc @('failureflag', $Service, '1')

  # ----------------------------------------------------------------- firewall
  if ($Firewall) {
    try {
      Get-NetFirewallRule -Name $FirewallRule -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
      # Open to the network this PC is on and no further: a laptop carried
      # to another Wi-Fi is reachable there too, but never from the internet.
      New-NetFirewallRule -Name $FirewallRule -DisplayName 'Outpost' -Description 'Lets devices on your network open Outpost.' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort @($Port, $LibPort) -Program $Exe `
        -RemoteAddress LocalSubnet -Profile Any -ErrorAction Stop | Out-Null
      Note "allowed ports $Port and $LibPort through Windows Firewall, for devices on your network"
    } catch {
      Note "could not add a Windows Firewall rule ($($_.Exception.Message))."
      Note "Other devices may not reach Outpost until ports $Port and $LibPort are allowed in your firewall."
    }
  }

  # ------------------------------------------------------------------- AI
  $aiHint = $false
  if ($WithAI) {
    # Ollama on Windows is an app that runs for the person signed in, so it
    # is theirs to install rather than the administrator's. Outpost finds it
    # once it is running.
    $ollama = $false
    foreach ($c in @((Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'), (Join-Path $env:ProgramFiles 'Ollama\ollama.exe'))) {
      if (Test-Path -LiteralPath $c) { $ollama = $true }
    }
    if ($ollama) { Note 'Ollama is already installed; keep it running and the assistant will find it' } else { $aiHint = $true }
  }

  # -------------------------------------------------------------------- start
  Say 'Starting Outpost'
  $log = Join-Path $DataDir 'outpost.log'
  $failHint = "Get-Content -Tail 50 '$log'"
  try { Start-Service -Name $Service -ErrorAction Stop } catch { Die "Windows would not start the Outpost service: $($_.Exception.Message) See: $failHint" }
  $up = $false
  for ($i = 0; $i -lt 30 -and -not $up; $i++) {
    if (Node-Answers $Port) { $up = $true } else { Start-Sleep -Seconds 1 }
  }
  if (-not $up) { Die "Outpost did not start. See: $failHint" }

  $ip = Lan-Address
  if (-not $ip) { $ip = 'this-pc' }
  $code = ''
  for ($i = 0; $i -lt 5 -and -not $code; $i++) {
    try { $code = ([System.IO.File]::ReadAllText((Join-Path $DataDir 'setup-code'))).Trim() } catch { Start-Sleep -Seconds 1 }
  }
  # The code is shown and handed to a browser below, so anything that is not
  # shaped like a setup code is dropped.
  if ($code -notmatch '^[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$') { $code = '' }

  Write-Host ''
  Write-Host "Outpost $Version is running."
  Write-Host ''
  Write-Host "  Open the dashboard:  http://${ip}:$Port"
  Write-Host "  On this PC:          http://localhost:$Port"
  if ($code) {
    Write-Host ''
    Write-Host "  Setup code:          $code"
    Write-Host "  (You need it once, to claim the node. See it again, in an administrator PowerShell, with:" -ForegroundColor DarkGray
    Write-Host "   & '$Exe' setup-code)" -ForegroundColor DarkGray
  }
  Write-Host ''
  Write-Host "  Content is stored in $DataDir"
  Write-Host "  Logs: Get-Content -Wait -Tail 20 '$log'    Update: run this installer again"
  Write-Host ''
  Write-Host '  A PC that goes to sleep takes Outpost with it. To keep it reachable, set' -ForegroundColor DarkGray
  Write-Host '  "When plugged in, put my device to sleep after" to Never (Settings > System > Power).' -ForegroundColor DarkGray
  Write-Host ''
  if ($aiHint) {
    Write-Host '  For the AI assistant, paste this into an ordinary PowerShell window (not this'
    Write-Host '  administrator one). It is the installer from ollama.com:'
    Write-Host '      irm https://ollama.com/install.ps1 | iex'
    Write-Host '  The assistant then appears in the dashboard by itself.' -ForegroundColor DarkGray
    Write-Host ''
  }
  # Carry the person at this PC straight into setup. The page is opened
  # through Explorer, so the browser runs as them and not as administrator.
  # The setup code rides after the "#", which a browser keeps to itself.
  if ($Open -and -not $Yes -and $Interactive -and $code) {
    try {
      Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList "`"http://localhost:$Port/#code=$code`""
      Write-Host '  The setup page is opening in your browser.'
      Write-Host ''
    } catch { }
  }
  return $false
} catch {
  $msg = [string]$_.Exception.Message
  Write-Host ''
  if ($msg.StartsWith('OUTPOST-STOP: ')) {
    Write-Host 'Error: ' -ForegroundColor Red -NoNewline
    Write-Host $msg.Substring(14)
  } else {
    Write-Host 'Error: ' -ForegroundColor Red -NoNewline
    Write-Host "the installer stopped unexpectedly: $msg"
    Write-Host "    (line $($_.InvocationInfo.ScriptLineNumber)) Nothing was left half-installed that running it again will not fix." -ForegroundColor DarkGray
  }
  return $true
} finally {
  if ($Work -and (Test-Path -LiteralPath $Work)) {
    try { [System.IO.Directory]::Delete($Work, $true) } catch { }
  }
}
} @{
  WithAI = [bool]$WithAI; DataDir = [string]$DataDir; Port = [int]$Port; LibraryPort = [int]$LibraryPort; Version = [string]$Version
  NoFirewall = [bool]$NoFirewall; NoOpen = [bool]$NoOpen; Uninstall = [bool]$Uninstall; Purge = [bool]$Purge; Yes = [bool]$Yes
})

# Run from a file (as the tests do), failure is reported the way programs
# report it. Pasted into a window, nothing more happens: the window stays.
if ($PSCommandPath -and $OutpostResult.Count -gt 0 -and $OutpostResult[-1] -eq $true) { exit 1 }
