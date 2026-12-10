# Installs Outpost on this Windows machine with the real installer, drives the
# node over its API, then upgrades, restarts, resets and removes it. It checks
# what a person would see. The Windows twin of install-check.sh.
#
# It needs an administrator PowerShell, Go and Node, and leaves nothing behind
# when it passes: it is meant for CI runners and scratch machines, not a PC
# you use.
#
#   powershell -ExecutionPolicy Bypass -File tests\e2e\install-check.ps1
#
# Unlike install-check.sh it does not wait for a release to be staged: it
# builds one from this checkout and signs it with a key made for the test, so
# the code as it is now is what gets installed. The installer it runs is
# install\install.ps1 with that one key swapped in and nothing else changed.
$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$Work = Join-Path ([System.IO.Path]::GetTempPath()) ('outpost-check-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$Version = '99.0.0'
$SitePort = 8443
$Dash = 'http://127.0.0.1:8080'
$Lib = 'http://127.0.0.1:8081'
$Prefix = Join-Path $env:ProgramFiles 'Outpost'
$Exe = Join-Path $Prefix 'bin\outpost.exe'
$Data = Join-Path $env:ProgramData 'Outpost'
$RegKey = 'HKLM:\SOFTWARE\Outpost'
$Service = 'Outpost'
$FirewallRule = 'Outpost-Node'
$LocalService = 'S-1-5-19'
$Keygen = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
$Server = $null
$Certs = @()

function Step([string]$Text) { Write-Host ''; Write-Host "=== $Text" }
function Ok([string]$Text) { Write-Host "ok  $Text" }
function Cleanup {
  if ($script:Server -and -not $script:Server.HasExited) { try { Stop-Process -Id $script:Server.Id -Force } catch { } }
  foreach ($c in $script:Certs) { try { Remove-Item -LiteralPath $c -Force } catch { } }
  try { [System.IO.Directory]::Delete($Work, $true) } catch { }
}
function Fail([string]$Text) {
  Write-Host "FAIL: $Text"
  $log = Join-Path $Data 'outpost.log'
  if (Test-Path -LiteralPath $log) { Write-Host '--- the end of the service log'; Get-Content -LiteralPath $log -Tail 40 | ForEach-Object { Write-Host $_ } }
  Cleanup
  exit 1
}
# Exec runs a program with its arguments exactly as written here.
function Exec([string]$File, [string]$ArgLine) {
  $p = Start-Process -FilePath $File -ArgumentList $ArgLine -Wait -PassThru -NoNewWindow
  return $p.ExitCode
}
function Get-Status {
  try { return (Invoke-WebRequest -UseBasicParsing -Uri "$Dash/api/status" -TimeoutSec 5).Content | ConvertFrom-Json } catch { return $null }
}
function Wait-Up {
  for ($i = 0; $i -lt 40; $i++) {
    if (Get-Status) { return $true }
    Start-Sleep -Seconds 1
  }
  return $false
}
function Answers([string]$Url) {
  try { return ((Invoke-WebRequest -UseBasicParsing -Uri $Url -TimeoutSec 10).StatusCode -eq 200) } catch { return $false }
}
function Wait-For([string]$Url, [int]$Seconds) {
  for ($i = 0; $i -lt $Seconds; $i++) {
    if (Answers $Url) { return $true }
    Start-Sleep -Seconds 1
  }
  return $false
}
function Service-Running {
  $s = Get-Service -Name $Service -ErrorAction SilentlyContinue
  return ($s -and $s.Status -eq 'Running')
}
# Who-Can lists the accounts (by number) that a folder or file lets in, with
# what each may do.
function Who-Can([string]$Path) {
  return @((Get-Acl -LiteralPath $Path).GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
}
# Others-Can-Change is true when anyone but the system and the administrators
# may write to, delete or re-permission the path.
function Others-Can-Change([string]$Path) {
  $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-3-0', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464') # system, administrators, creator-owner, Windows' own installer
  $write = [int][System.Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteExtendedAttributes, WriteAttributes, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
  $write = $write -bor 0x50000000 # "generic write" and "generic all", as some inherited entries spell it
  foreach ($r in (Who-Can $Path)) {
    if ($r.AccessControlType -ne 'Allow' -or $trusted -contains $r.IdentityReference.Value) { continue }
    if (([int]$r.FileSystemRights -band $write) -ne 0) { Write-Host "    $Path lets $($r.IdentityReference.Value) do $($r.FileSystemRights)"; return $true }
  }
  return $false
}

$me = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $me.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) { Write-Host 'run this from an administrator PowerShell'; exit 2 }
if ((Get-Service -Name $Service -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $Prefix) -or (Test-Path -LiteralPath $Data)) {
  Write-Host 'Outpost is already on this machine. This test installs and deletes it; run it on a scratch machine.'; exit 2
}
New-Item -ItemType Directory -Path $Work -Force | Out-Null
Write-Host ("Windows {0}, PowerShell {1}, {2}" -f [Environment]::OSVersion.Version, $PSVersionTable.PSVersion, $env:PROCESSOR_ARCHITECTURE)

Step "Build Outpost $Version from this checkout and sign it with a key made for this test"
if (-not (Test-Path -LiteralPath (Join-Path $Root 'node\internal\server\ui\dist\index.html'))) {
  Push-Location (Join-Path $Root 'node\web')
  & npm ci --silent; if ($LASTEXITCODE -ne 0) { Fail 'npm ci failed for the dashboard' }
  & node build.mjs; if ($LASTEXITCODE -ne 0) { Fail 'the dashboard did not build' }
  Pop-Location
}
$Stage = Join-Path $Work 'site'
$Rel = Join-Path $Stage "releases\v$Version"
New-Item -ItemType Directory -Path $Rel -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $Work 'build') -Force | Out-Null
$built = Join-Path $Work 'build\outpost.exe'
Push-Location (Join-Path $Root 'node')
$env:CGO_ENABLED = '0'
if ((Exec 'go' "build -trimpath -ldflags `"-s -w -X main.version=$Version`" -o `"$built`" ./cmd/outpost") -ne 0) { Fail 'the node did not build' }
Pop-Location
$ZipName = "outpost-$Version-windows-amd64.zip"
Compress-Archive -LiteralPath $built -DestinationPath (Join-Path $Rel $ZipName)
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $Rel $ZipName)).Hash.ToLowerInvariant()
$ascii = New-Object System.Text.ASCIIEncoding
[System.IO.File]::WriteAllText((Join-Path $Rel 'SHA256SUMS'), "$hash  $ZipName`n", $ascii)
$latest = Join-Path $Stage 'releases\latest.json'
[System.IO.File]::WriteAllText($latest, "{`"version`":`"$Version`",`"date`":`"$((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd'))`",`"files`":[`"$ZipName`"]}`n", $ascii)
$Key = Join-Path $Work 'key'
if ((Exec $Keygen "-q -t ed25519 -N `"`" -C outpost-test -f `"$Key`"") -ne 0) { Fail 'could not make a signing key' }
if ((Exec $Keygen "-Y sign -q -f `"$Key`" -n outpost-release `"$(Join-Path $Rel 'SHA256SUMS')`"") -ne 0) { Fail 'could not sign the checksums' }
if ((Exec $Keygen "-Y sign -q -f `"$Key`" -n outpost-release-index `"$latest`"") -ne 0) { Fail 'could not sign the release list' }
foreach ($f in @((Join-Path $Rel 'SHA256SUMS.sig'), "$latest.sig")) { if (-not (Test-Path -LiteralPath $f)) { Fail "signing left no $f" } }
$pub = ([System.IO.File]::ReadAllText("$Key.pub")).Trim()
# Before the installer is asked to check these signatures, check them here.
[System.IO.File]::WriteAllText((Join-Path $Work 'allowed'), "outpost-release $pub`n", $ascii)
foreach ($pair in @(@('outpost-release', (Join-Path $Rel 'SHA256SUMS')), @('outpost-release-index', $latest))) {
  $check = '/d /s /c ""{0}" -Y verify -f "{1}" -I outpost-release -n {2} -s "{3}.sig" < "{3}""' -f $Keygen, (Join-Path $Work 'allowed'), $pair[0], $pair[1]
  if ((Exec $env:ComSpec $check) -ne 0) { Fail "the test's own signature on $($pair[1]) does not verify" }
}
$source = [System.IO.File]::ReadAllText((Join-Path $Root 'install\install.ps1'))
$keyLine = [regex]'(?m)^\$ReleaseKey = ''[^'']*'''
if ($keyLine.Matches($source).Count -ne 1) { Fail 'install.ps1 does not hold exactly one release key line' }
$Installer = Join-Path $Work 'install.ps1'
[System.IO.File]::WriteAllText($Installer, $keyLine.Replace($source, [System.Text.RegularExpressions.MatchEvaluator] { param($m) "`$ReleaseKey = '$pub'" }), $ascii)
# The same installer is served by the staged site, for the steps below that
# fetch it the way a person does.
[System.IO.File]::Copy($Installer, (Join-Path $Stage 'install.ps1'))
Ok 'release built, signed and staged'

Step 'Serve the staged site over HTTPS on this machine'
$cert = New-SelfSignedCertificate -DnsName 'localhost' -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter (Get-Date).AddDays(2)
$Certs += "Cert:\LocalMachine\My\$($cert.Thumbprint)"
$pfx = Join-Path $Work 'site.pfx'
Export-PfxCertificate -Cert $cert -FilePath $pfx -Password (ConvertTo-SecureString 'outpost-test' -AsPlainText -Force) -CryptoAlgorithmOption AES256_SHA256 | Out-Null
Export-Certificate -Cert $cert -FilePath (Join-Path $Work 'site.cer') | Out-Null
# The installer only trusts what Windows trusts, so for the length of the test
# Windows is told to trust this certificate.
Import-Certificate -FilePath (Join-Path $Work 'site.cer') -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
$Certs += "Cert:\LocalMachine\Root\$($cert.Thumbprint)"
$Server = Start-Process -FilePath 'node' -ArgumentList "`"$(Join-Path $Root 'tests\e2e\serve-site.mjs')`" `"$Stage`" $SitePort `"$pfx`" outpost-test" -PassThru -NoNewWindow
Start-Sleep -Seconds 3
if ((Exec (Join-Path $env:SystemRoot 'System32\curl.exe') "-fsS -o NUL https://localhost:$SitePort/releases/latest.json") -ne 0) { Fail 'the local site is not answering' }

# Install-Outpost runs the installer as a script would (-Yes) and returns what
# it printed. Each install fetches kiwix-tools from download.kiwix.org, which
# answers 429 ("too many requests") to callers that come too fast, CI machines
# above all: wait and try again.
function Install-Outpost([string[]]$More, [string]$Shell = 'powershell.exe') {
  $env:OUTPOST_SITE = "https://localhost:$SitePort"
  for ($try = 1; $try -le 4; $try++) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Installer, '-Yes') + $More
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = (& $Shell @a 2>&1 | Out-String)
    $code = $LASTEXITCODE
    $ErrorActionPreference = $old
    if ($code -eq 0) { return $out }
    if ($try -lt 4 -and $out -match 'error: 429') {
      Write-Host "note: download.kiwix.org asked us to slow down; waiting $($try * 90) seconds"
      Start-Sleep -Seconds ($try * 90)
      continue
    }
    Write-Host $out
    Fail "the installer failed (options: $More)"
  }
}

# Paste-Line runs a line the way a person does who pastes it into Windows
# PowerShell, and returns what it printed. Pasted, the installer cannot say
# how it ended, so the caller looks at what it printed and what it left.
# The line may hold single quotes but no double ones.
function Paste-Line([string]$Line) {
  $env:OUTPOST_SITE = "https://localhost:$SitePort"
  for ($try = 1; $try -le 4; $try++) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -Command $Line 2>&1 | Out-String)
    $ErrorActionPreference = $old
    if ($try -lt 4 -and $out -match 'error: 429') {
      Write-Host "note: download.kiwix.org asked us to slow down; waiting $($try * 90) seconds"
      Start-Sleep -Seconds ($try * 90)
      continue
    }
    return $out
  }
}

Step "Install Outpost $Version"
$log = Install-Outpost @()
Write-Host $log
if ($log -notmatch [regex]::Escape("Outpost $Version is running")) { Fail 'the installer did not report a running node' }
if ($log -notmatch 'release signature verified') { Fail 'the installer did not verify the release signature' }
if ($log -notmatch 'Setup code:') { Fail 'the installer did not print a setup code' }
if ($log -notmatch 'kiwix-tools [0-9.]+: [0-9.,]+ MB') { Fail 'the installer did not say what it downloaded' }
$status = Get-Status
if (-not $status -or $status.version -ne $Version) { Fail 'the node reports a different version' }
if ($status.hostOS -ne 'windows') { Fail "the node says it runs on '$($status.hostOS)'" }
if (-not (Service-Running)) { Fail 'the service is not running' }
$svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Service'"
if ($svc.StartMode -ne 'Auto') { Fail "the service does not start with Windows (it is set to $($svc.StartMode))" }
foreach ($name in @('outpost.exe', 'kiwix-serve.exe')) {
  $proc = $null
  for ($i = 0; $i -lt 20 -and -not $proc; $i++) {
    $proc = Get-CimInstance -ClassName Win32_Process -Filter "Name='$name'" | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($Prefix, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
    if (-not $proc) { Start-Sleep -Seconds 1 }
  }
  if (-not $proc) { Fail "$name is not running out of $Prefix" }
  $sid = (Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid).Sid
  if ($sid -ne $LocalService) { Fail "$name runs as $sid, not as the LocalService account" }
}
Ok 'runs as LocalService, not as an administrator or the system'

$dataAcl = Get-Acl -LiteralPath $Data
if (-not $dataAcl.AreAccessRulesProtected) { Fail 'the content folder still takes permissions from the folder above it' }
$allowed = @(Who-Can $Data | ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique)
if ((Compare-Object $allowed @('S-1-5-18', $LocalService, 'S-1-5-32-544' | Sort-Object))) { Fail "the content folder lets in: $($allowed -join ', ')" }
$serviceMay = [int](Who-Can $Data | Where-Object { $_.IdentityReference.Value -eq $LocalService } | Select-Object -First 1).FileSystemRights
if (($serviceMay -band [int][System.Security.AccessControl.FileSystemRights]'ChangePermissions, TakeOwnership') -ne 0) { Fail 'the service account may re-permission the content folder' }
if ($dataAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value -ne 'S-1-5-32-544') { Fail 'the content folder does not belong to the administrators' }
if ((Who-Can (Join-Path $Data 'setup-code') | Where-Object { @('S-1-5-18', $LocalService, 'S-1-5-32-544') -notcontains $_.IdentityReference.Value })) { Fail 'the setup code can be read by other accounts' }
Ok 'content folder is private to the service account and administrators'

foreach ($p in @($Prefix, (Join-Path $Prefix 'bin'), $Exe, (Join-Path $Prefix 'bin\kiwix-serve.exe'), (Join-Path $Prefix 'bin\pmtiles.exe'))) {
  if (-not (Test-Path -LiteralPath $p)) { Fail "$p is missing" }
  if (Others-Can-Change $p) { Fail "$p can be changed without being an administrator" }
}
if (Test-Path -LiteralPath (Join-Path $Prefix 'install.tmp')) { Fail 'the installer left its working folder behind' }
Ok 'program folders and files can only be changed by administrators'

$reg = Get-ItemProperty -LiteralPath $RegKey
if ($reg.OUTPOST_DATA_DIR -ne $Data -or $reg.OUTPOST_LISTEN -ne ':8080' -or $reg.OUTPOST_LIBRARY_LISTEN -ne ':8081') { Fail "the settings in the registry are wrong: $($reg | Out-String)" }
$rule = Get-NetFirewallRule -Name $FirewallRule -ErrorAction SilentlyContinue
if (-not $rule -or $rule.Enabled -ne 'True' -or $rule.Direction -ne 'Inbound' -or $rule.Action -ne 'Allow') { Fail 'the Windows Firewall rule is missing or switched off' }
$ports = @(($rule | Get-NetFirewallPortFilter).LocalPort)
if ($ports -notcontains '8080' -or $ports -notcontains '8081') { Fail "the firewall rule covers ports $($ports -join ', ')" }
if (@(($rule | Get-NetFirewallAddressFilter).RemoteAddress) -notcontains 'LocalSubnet') { Fail 'the firewall rule is not limited to the local network' }
Ok 'allowed through Windows Firewall for the local network only'
if (-not (Select-String -LiteralPath (Join-Path $Data 'outpost.log') -Pattern 'dashboard on' -Quiet)) { Fail 'the service wrote no log' }
Ok 'installed and running, with a log'

Step 'Use it: claim, download, read, search, map'
$code = ([string](& $Exe setup-code)).Trim()
if ($code -notmatch '^[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$') { Fail "outpost setup-code printed '$code'" }
& node (Join-Path $Root 'tests\e2e\smoke.mjs') $Dash $Lib $code
if ($LASTEXITCODE -ne 0) { Fail 'the smoke test failed' }
$Book = "$Lib/content/devdocs_en_python/"
if (-not (Answers $Book)) { Fail 'the library does not serve the archive' }
# A letter of a map font, by its address: on Windows this is where an address
# and a file path are easily confused.
$glyphs = Get-ChildItem -LiteralPath (Join-Path $Data 'content\map-assets\fonts') -Recurse -Filter '0-255.pbf' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($glyphs) {
  $fontUrl = "$Dash/maps/assets/fonts/" + [Uri]::EscapeDataString($glyphs.Directory.Name) + '/0-255.pbf'
  $got = Invoke-WebRequest -UseBasicParsing -Uri $fontUrl -TimeoutSec 10
  if ($got.StatusCode -ne 200 -or $got.RawContentLength -ne $glyphs.Length) { Fail "the map font at $fontUrl came back as $($got.RawContentLength) bytes, not $($glyphs.Length)" }
  Ok 'map fonts are served'
} else {
  Write-Host 'note: no map fonts were installed, so serving them was not checked'
}
foreach ($bad in @('/maps/assets/..%5C..%5Cstate.json', '/maps/assets/fonts/..%5C..%5C..%5Cstate.json', '/maps/files/nul.pmtiles', '/maps/assets/fonts/x.pbf:stream')) {
  try { $r = Invoke-WebRequest -UseBasicParsing -Uri "$Dash$bad" -TimeoutSec 10; $leak = $r.Content } catch { $leak = '' }
  if ($leak -match 'adminHash|sessions') { Fail "$bad handed out the node's state" }
}
Ok 'addresses that reach for other files are refused'
$ip = ''
try { $u = New-Object System.Net.Sockets.UdpClient; $u.Connect('1.1.1.1', 80); $ip = $u.Client.LocalEndPoint.Address.ToString(); $u.Close() } catch { $ip = '' }
if ($ip) {
  if (-not (Answers "http://${ip}:8080/api/status")) { Fail "the node does not answer on this machine's network address ($ip)" }
  Ok "answers on the network address $ip"
}

Step 'Run the installer again (an update keeps content and settings)'
$null = Install-Outpost @()
if (-not (Wait-Up)) { Fail 'the node did not come back after an update' }
if (-not (Get-Status).claimed) { Fail 'the node forgot its administrator after an update' }
if (-not (Wait-For $Book 30)) { Fail 'the library lost its content after an update' }
Ok 'update kept the administrator and the content'

Step 'Restart the service (stands in for a reboot)'
Restart-Service -Name $Service -Force
if (-not (Wait-Up)) { Fail 'the node did not come back after a restart' }
if (-not (Wait-For $Book 30)) { Fail 'the library did not come back after a restart' }
Ok 'back up with its library after a restart'

Step 'Remove an archive while the library is serving it'
$zimDir = Join-Path $Data 'content\zim'
if (@(Get-ChildItem -LiteralPath $zimDir -Filter 'devdocs_en_python*.zim').Count -ne 1) { Fail 'the archive file is not where it should be' }
& node (Join-Path $Root 'tests\e2e\remove.mjs') $Dash
if ($LASTEXITCODE -ne 0) { Fail 'removing the archive failed' }
$left = 1
for ($i = 0; $i -lt 150 -and $left -gt 0; $i++) {
  $left = @(Get-ChildItem -LiteralPath $zimDir -Filter 'devdocs_en_python*.zim').Count
  if ($left -gt 0) { Start-Sleep -Seconds 1 }
}
if ($left -gt 0) { Fail 'the removed archive is still on the disk after two and a half minutes' }
if (-not (Get-Status)) { Fail 'the node stopped answering after an archive was removed' }
$mapFile = Get-ChildItem -LiteralPath (Join-Path $Data 'content\maps') -Filter '*.pmtiles' | Select-Object -First 1
if (-not $mapFile) { Fail 'the map went with the archive' }
Ok 'archive gone from the library and from the disk; the map stayed'

Step 'Reset the administrator'
$old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$reset = (& $Exe reset-admin 2>&1 | Out-String)
$resetCode = $LASTEXITCODE
$ErrorActionPreference = $old
if ($resetCode -ne 0) { Write-Host $reset; Fail 'reset-admin failed' }
if ($reset -notmatch '(?m)^ +[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}\s*$') { Write-Host $reset; Fail 'reset-admin printed no setup code' }
if (-not (Wait-Up)) { Fail 'the node did not come back after reset-admin' }
if ((Get-Status).claimed) { Fail 'the node still has an administrator after reset-admin' }
if (-not (Service-Running)) { Fail 'the service was not started again after reset-admin' }
Ok 'administrator removed, service back, new setup code issued'

Step 'Uninstall, keeping content'
$null = Install-Outpost @('-Uninstall')
if (Get-Status) { Fail 'the node still answers after uninstall' }
if (Get-Service -Name $Service -ErrorAction SilentlyContinue) { Fail 'the service is still registered after uninstall' }
if (Test-Path -LiteralPath $Prefix) { Fail "$Prefix is still there after uninstall" }
if (Get-NetFirewallRule -Name $FirewallRule -ErrorAction SilentlyContinue) { Fail 'the firewall rule is still there after uninstall' }
if (-not (Test-Path -LiteralPath (Join-Path $Data 'state.json'))) { Fail 'uninstall deleted the content without -Purge' }
if (-not (Test-Path -LiteralPath $mapFile.FullName)) { Fail 'uninstall deleted a map without -Purge' }
Ok 'program removed, content kept'

Step 'Install again over the kept content, from PowerShell 7 this time'
$seven = Get-Command pwsh.exe -ErrorAction SilentlyContinue
if ($seven) { $null = Install-Outpost @() $seven.Source } else { Write-Host 'note: PowerShell 7 is not on this machine; Windows PowerShell was used'; $null = Install-Outpost @() }
if (-not (Wait-Up)) { Fail 'the node did not start after reinstall' }
if (-not (Test-Path -LiteralPath $mapFile.FullName)) { Fail 'the kept content did not survive the reinstall' }
if (-not (Wait-For "$Dash/maps/files/$($mapFile.Name)" 30)) { Fail 'the kept map is not served after reinstall' }
Ok 'kept content is served again'

Step 'Uninstall and delete everything'
$purge = Install-Outpost @('-Uninstall', '-Purge')
if (Test-Path -LiteralPath $Data) { Fail 'the content folder is still there after -Purge' }
if (Test-Path -LiteralPath $RegKey) { Fail 'the settings are still in the registry after -Purge' }
if (Test-Path -LiteralPath $Prefix) { Fail "$Prefix is still there after -Purge" }
if (Get-Service -Name $Service -ErrorAction SilentlyContinue) { Fail 'the service is still registered after -Purge' }
if ($purge -notmatch 'Outpost is gone from this computer') { Fail 'the installer did not say Outpost was gone' }
Ok 'nothing left behind'

Step 'Install again after removing everything, with the line people paste: it starts from the beginning'
$fresh = Paste-Line "irm https://localhost:$SitePort/install.ps1 | iex"
if ($fresh -notmatch [regex]::Escape("Outpost $Version is running")) { Write-Host $fresh; Fail 'the pasted line did not install Outpost' }
if (-not (Wait-Up)) { Fail 'the node did not start after the fresh install' }
$status = Get-Status
if ($status.claimed) { Fail 'a fresh install already has an owner' }
if ($status.setupComplete) { Fail 'a fresh install says setup is already done' }
$newCode = ([string](& $Exe setup-code)).Trim()
if (-not $newCode) { Fail 'a fresh install has no setup code' }
if ($newCode -eq $code) { Fail 'a fresh install reused the setup code of the one before it' }
if ($fresh -notmatch 'Setup code:') { Fail 'the fresh install did not print its setup code' }
if (@(Get-ChildItem -LiteralPath (Join-Path $Data 'content') -Recurse -File -ErrorAction SilentlyContinue).Count -ne 0) { Fail 'a fresh install still has content from before' }
Ok 'a new owner, a new setup code and an empty library'

Step 'A folder that holds someone else''s files is not taken for the content folder'
$null = Install-Outpost @('-Uninstall', '-Purge')
$theirs = Join-Path $Work 'documents'
New-Item -ItemType Directory -Path $theirs -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $theirs 'letter.txt'), 'not yours')
$before = (Get-Acl -LiteralPath $theirs).Sddl
$env:OUTPOST_SITE = "https://localhost:$SitePort"
$old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$refused = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Installer -Yes -DataDir $theirs 2>&1 | Out-String)
$refusedCode = $LASTEXITCODE
$ErrorActionPreference = $old
if ($refusedCode -eq 0 -or $refused -notmatch 'already has files in it') { Write-Host $refused; Fail 'the installer accepted a folder with other files in it' }
if ((Get-Acl -LiteralPath $theirs).Sddl -ne $before) { Fail 'the installer changed the permissions of a folder it refused' }
if (Service-Running) { Fail 'the node was started although the installer refused the folder' }
$null = Install-Outpost @('-Uninstall', '-Purge')
if ((Test-Path -LiteralPath $Data) -or (Test-Path -LiteralPath $Prefix)) { Fail 'the clean-up left files behind' }
if (-not (Test-Path -LiteralPath (Join-Path $theirs 'letter.txt'))) { Fail 'the clean-up deleted files that were never Outpost''s' }
Ok 'refused, untouched'

Step 'Install with options, as pasted: another folder (with a space in its name), other ports, no firewall rule'
$custom = Join-Path (Split-Path -Qualifier $Root) '\Outpost Data'
if (Test-Path -LiteralPath $custom) { Fail "$custom is already there" }
$fetched = "& ([scriptblock]::Create((irm https://localhost:$SitePort/install.ps1)))"
$opt = Paste-Line "$fetched -DataDir '$custom' -Port 9080 -LibraryPort 9081 -NoFirewall -Yes"
if ($opt -notmatch [regex]::Escape("Outpost $Version is running")) { Write-Host $opt; Fail 'the installer did not run with options' }
if ($opt -notmatch 'http://localhost:9080') { Write-Host $opt; Fail 'the installer did not report the chosen port' }
$Dash = 'http://127.0.0.1:9080'
if (-not (Wait-Up)) { Fail 'the node does not answer on the chosen port' }
if (-not (Test-Path -LiteralPath (Join-Path $custom 'state.json'))) { Fail 'the node did not use the chosen folder' }
if (Test-Path -LiteralPath $Data) { Fail 'the default content folder was made although another was chosen' }
if (Get-NetFirewallRule -Name $FirewallRule -ErrorAction SilentlyContinue) { Fail 'a firewall rule was added although -NoFirewall was given' }
if (-not (Get-Acl -LiteralPath $custom).AreAccessRulesProtected) { Fail 'the chosen folder was not made private' }
$allowed = @(Who-Can $custom | ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique)
if ((Compare-Object $allowed @('S-1-5-18', $LocalService, 'S-1-5-32-544'))) { Fail "the chosen folder lets in: $($allowed -join ', ')" }
$customCode = ([string](& $Exe setup-code)).Trim()
if ($customCode -notmatch '^[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$') { Fail 'outpost setup-code did not find the chosen folder' }
# Run again with no options: it keeps the folder and the ports it was given.
$again = Paste-Line "irm https://localhost:$SitePort/install.ps1 | iex"
if ($again -notmatch 'http://localhost:9080' -or $again -notmatch [regex]::Escape($custom)) { Write-Host $again; Fail 'an update forgot the chosen folder or port' }
if (-not (Wait-Up)) { Fail 'the node did not come back on the chosen port after an update' }
Ok 'chosen folder and ports used, kept across an update'
$gone = Paste-Line "$fetched -Uninstall -Purge -Yes"
if ($gone -notmatch 'Outpost is gone from this computer') { Write-Host $gone; Fail 'the pasted removal line did not remove Outpost' }
if ((Test-Path -LiteralPath $custom) -or (Test-Path -LiteralPath $Prefix) -or (Test-Path -LiteralPath $RegKey)) { Fail 'the last clean-up left files or settings behind' }
if (Get-Service -Name $Service -ErrorAction SilentlyContinue) { Fail 'the service is still registered after the last clean-up' }
Ok 'removed with the pasted line; nothing left behind'

Cleanup
Write-Host ''
Write-Host "PASS: install, use, update, restart, remove, reset, uninstall, start again, pasted lines and options on Windows $([Environment]::OSVersion.Version) $env:PROCESSOR_ARCHITECTURE"
