<#
.SYNOPSIS
  Read-only full backup of a JDCloud RE-CS-03 (Houyi AX3000) eMMC, run from Windows.

.DESCRIPTION
  * Opens ONE ssh session to the router and streams, in a framed binary protocol:
      - primary GPT (LBA 0..33) and backup GPT (last 33 LBAs)
      - every GPT partition up to -MaxPartitionMB (default 600 MiB), identified by
        its REAL partition name read from sysfs (no hard-coded partition numbers)
      - a sysupgrade config backup (sysupgrade -b, written to router RAM /tmp only)
  * The router computes SHA256 before streaming; this script recomputes SHA256 on
    the received file and fails loudly on any mismatch.
  * Nothing is written to the router's eMMC. The only router-side write is the
    config tarball in /tmp (RAM), which is deleted at the end of the session.

  Output folder contains PRIVATE data (ART calibration, MAC addresses, serials,
  passwords inside the config backup). Never upload it to a public repository.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Backup-Houyi.ps1 -Router 192.168.10.1
  powershell -ExecutionPolicy Bypass -File .\Backup-Houyi.ps1 -Router 192.168.10.1 -MaxPartitionMB 4096
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Router,
  [string]$User = "root",
  [int]$Port = 22,
  [string]$OutDir = "",
  [int]$MaxPartitionMB = 200,
  [string]$IdentityFile = "",
  [switch]$IgnoreKnownHosts
)

$ErrorActionPreference = "Stop"
if (-not (Get-Command ssh.exe -ErrorAction SilentlyContinue)) {
  throw "ssh.exe not found. Install the Windows 'OpenSSH Client' optional feature first."
}
if ([string]::IsNullOrEmpty($OutDir)) {
  $OutDir = Join-Path (Get-Location) ("houyi-backup-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path
$maxBytes = [int64]$MaxPartitionMB * 1024 * 1024

# ---------------------------------------------------------------- remote script
# Runs under busybox ash on the router. READ-ONLY except /tmp/houyi-cfg-backup.tar.gz.
$remote = @'
DISK=""
for d in /sys/block/mmcblk[0-9]; do [ -d "$d" ] && { DISK=$(basename "$d"); break; }; done
[ -n "$DISK" ] || { echo "HOUYI-ERROR no-mmc-disk"; exit 1; }
LIMIT=__LIMIT__

emit_range() { # name dev skip_sectors count_sectors
  sha=$(dd if="$2" bs=512 skip="$3" count="$4" 2>/dev/null | sha256sum | cut -d' ' -f1)
  printf 'HOUYI-PART %s %s %s %s %s %s\n' "$1" "$(basename "$2")" "$3" "$4" "$(( $4 * 512 ))" "$sha"
  dd if="$2" bs=512 skip="$3" count="$4" 2>/dev/null
}
emit_part() { # name blockdev start_lba sectors
  sha=$(sha256sum "/dev/$2" | cut -d' ' -f1)
  printf 'HOUYI-PART %s %s %s %s %s %s\n' "$1" "$2" "$3" "$4" "$(( $4 * 512 ))" "$sha"
  dd if="/dev/$2" bs=65536 2>/dev/null
}
emit_file() { # name path
  sz=$(wc -c < "$2")
  sha=$(sha256sum "$2" | cut -d' ' -f1)
  printf 'HOUYI-FILE %s %s %s\n' "$1" "$sz" "$sha"
  cat "$2"
}

TOTAL=$(cat /sys/block/$DISK/size)
printf 'HOUYI-INFO disk=%s sectors=%s board=%s kernel=%s arch=%s\n' "$DISK" "$TOTAL" \
  "$(cat /tmp/sysinfo/board_name 2>/dev/null | tr ' ' '_')" "$(uname -r)" "$(uname -m)"

# Sort partitions numerically by PARTN (1..N) instead of lexical p1,p10..p2,p20
PARTS=$(for p in /sys/class/block/${DISK}p*; do
  [ -d "$p" ] || continue
  idx=$(grep '^PARTN=' "$p/uevent" | cut -d= -f2)
  printf '%03d %s\n' "$idx" "$p"
done | sort -n | awk '{print $2}')

for p in $PARTS; do
  dev=$(basename "$p")
  name=$(grep '^PARTNAME=' "$p/uevent" | cut -d= -f2- | tr ' /' '__')
  [ -n "$name" ] || name="noname_$dev"
  printf 'HOUYI-TABLE %s %s %s %s\n' "$(grep '^PARTN=' "$p/uevent" | cut -d= -f2)" "$dev" "$name" "$(cat "$p/start") $(cat "$p/size")"
done

emit_range "GPT-primary" "/dev/$DISK" 0 34
emit_range "GPT-backup"  "/dev/$DISK" $((TOTAL - 33)) 33

for p in $PARTS; do
  dev=$(basename "$p")
  name=$(grep '^PARTNAME=' "$p/uevent" | cut -d= -f2- | tr ' /' '__')
  [ -n "$name" ] || name="noname_$dev"
  st=$(cat "$p/start"); sz=$(cat "$p/size")
  case "$name" in
    swap|log|plugin|storage)
      printf 'HOUYI-SKIP %s %s %s %s %s\n' "$name" "$dev" "$st" "$sz" "$(( sz * 512 ))"
      continue
      ;;
  esac
  if [ $(( sz * 512 )) -le "$LIMIT" ]; then
    emit_part "$name" "$dev" "$st" "$sz"
  else
    printf 'HOUYI-SKIP %s %s %s %s %s\n' "$name" "$dev" "$st" "$sz" "$(( sz * 512 ))"
  fi
done

if command -v sysupgrade >/dev/null 2>&1; then
  sysupgrade -b /tmp/houyi-cfg-backup.tar.gz >/dev/null 2>&1 && \
    emit_file "sysupgrade-config-backup.tar.gz" /tmp/houyi-cfg-backup.tar.gz
  rm -f /tmp/houyi-cfg-backup.tar.gz
fi
printf 'HOUYI-END\n'
'@
$remote = $remote.Replace("__LIMIT__", [string]$maxBytes).Replace("`r`n", "`n")

# ---------------------------------------------------------------- ssh process
$hostKeyOpt = if ($IgnoreKnownHosts) { @("-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=NUL") } else { @("-o", "StrictHostKeyChecking=accept-new") }
$sshArgs = @("-p", "$Port", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=10") + $hostKeyOpt
if ($IdentityFile) { $sshArgs += @("-i", $IdentityFile) }
$sshArgs += @("$User@$Router", "sh -s")

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = "ssh.exe"
$psi.Arguments = ($sshArgs | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $false   # password prompt / errors go straight to the console

Write-Host "Connecting to $User@$Router (enter the router password if asked) ..."
$proc = [System.Diagnostics.Process]::Start($psi)
$stdinBytes = [System.Text.Encoding]::ASCII.GetBytes($remote)
$proc.StandardInput.BaseStream.Write($stdinBytes, 0, $stdinBytes.Length)
$proc.StandardInput.Close()
$in = $proc.StandardOutput.BaseStream

function Read-HeaderLine([System.IO.Stream]$s) {
  $ms = New-Object System.IO.MemoryStream
  while ($true) {
    $b = $s.ReadByte()
    if ($b -lt 0) { if ($ms.Length -eq 0) { return $null } else { break } }
    if ($b -eq 10) { break }
    $ms.WriteByte([byte]$b)
  }
  return [System.Text.Encoding]::ASCII.GetString($ms.ToArray())
}

function Copy-Exact([System.IO.Stream]$s, [string]$path, [int64]$count) {
  $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $buf = New-Object byte[] 1048576
    $left = $count
    $lastPct = -1
    while ($left -gt 0) {
      $want = [int][Math]::Min([int64]$buf.Length, $left)
      $n = $s.Read($buf, 0, $want)
      if ($n -le 0) { throw "Stream ended early while writing $path ($left bytes missing)" }
      $fs.Write($buf, 0, $n)
      [void]$sha.TransformBlock($buf, 0, $n, $null, 0)
      $left -= $n
      $pct = [int](100 - ($left * 100 / [Math]::Max($count, 1)))
      if ($pct -ne $lastPct -and ($pct % 10 -eq 0)) { Write-Host -NoNewline " $pct%"; $lastPct = $pct }
    }
    [void]$sha.TransformFinalBlock((New-Object byte[] 0), 0, 0)
    return ([BitConverter]::ToString($sha.Hash) -replace '-', '').ToLower()
  } finally { $fs.Close(); $sha.Dispose() }
}

$sums = New-Object System.Collections.Generic.List[string]
$table = New-Object System.Collections.Generic.List[string]
$skipped = New-Object System.Collections.Generic.List[string]
$errors = 0
$info = ""

while ($true) {
  $line = Read-HeaderLine $in
  if ($null -eq $line) { break }
  $f = $line.Split(' ')
  switch ($f[0]) {
    "HOUYI-INFO"  { $info = $line; Write-Host $line }
    "HOUYI-TABLE" { $table.Add($line.Substring(12)) }
    "HOUYI-SKIP"  { $skipped.Add($line.Substring(11)); Write-Host "SKIP (too large, use -MaxPartitionMB): $($f[1]) $($f[5]) bytes" }
    "HOUYI-ERROR" { throw "Router reported: $line" }
    "HOUYI-END"   { break }
    "HOUYI-PART" {
      # name dev start count bytes sha
      $name = $f[1]; $bytes = [int64]$f[5]; $want = $f[6]
      $file = ($name -replace '[:\\/ ]', '_') + ".bin"
      Write-Host -NoNewline ("{0,-24} {1,12} bytes " -f $name, $bytes)
      $got = Copy-Exact $in (Join-Path $OutDir $file) $bytes
      if ($got -eq $want) { Write-Host "  OK" } else { Write-Host "  SHA256 MISMATCH" -ForegroundColor Red; $errors++ }
      $sums.Add("$got  $file")
    }
    "HOUYI-FILE" {
      $name = $f[1]; $bytes = [int64]$f[2]; $want = $f[3]
      Write-Host -NoNewline ("{0,-24} {1,12} bytes " -f $name, $bytes)
      $got = Copy-Exact $in (Join-Path $OutDir $name) $bytes
      if ($got -eq $want) { Write-Host "  OK" } else { Write-Host "  SHA256 MISMATCH" -ForegroundColor Red; $errors++ }
      $sums.Add("$got  $name")
    }
    default { if ($line.Trim()) { Write-Warning "Unexpected line from router: $line" } }
  }
  if ($f[0] -eq "HOUYI-END") { break }
}
$proc.WaitForExit()

# ---------------------------------------------------------------- manifests
[System.IO.File]::WriteAllLines((Join-Path $OutDir "SHA256SUMS"), $sums)
$ref = New-Object System.Collections.Generic.List[string]
$ref.Add("# Partition map captured from the router (READ-ONLY reference for future recovery)")
$ref.Add("# $info")
$ref.Add("# PARTN DEV NAME START_LBA SECTORS | START_HEX COUNT_HEX (for U-Boot 'mmc read/write' - only after explicit review!)")
foreach ($t in $table) {
  $p = $t.Split(' ')
  $ref.Add(("{0} | 0x{1:x} 0x{2:x}" -f $t, [int64]$p[3], [int64]$p[4]))
}
if ($skipped.Count -gt 0) { $ref.Add("# Skipped (larger than limit): "); foreach ($s in $skipped) { $ref.Add("#   $s") } }
[System.IO.File]::WriteAllLines((Join-Path $OutDir "partition-map.txt"), $ref)
@(
  "THIS FOLDER CONTAINS PRIVATE DEVICE DATA.",
  "ART / calibration, MAC addresses, serial numbers and the config backup (passwords, keys).",
  "Keep at least two offline copies. NEVER upload to GitHub or any public place.",
  "Verify later with:  Get-FileHash -Algorithm SHA256 *.bin   (compare with SHA256SUMS)"
) | Set-Content -Encoding ASCII (Join-Path $OutDir "README-PRIVATE.txt")

Write-Host ""
Write-Host "Backup folder: $OutDir"
Write-Host ("Files: {0}   Skipped: {1}   SHA256 errors: {2}" -f $sums.Count, $skipped.Count, $errors)
if ($errors -gt 0 -or $proc.ExitCode -ne 0 -or $sums.Count -eq 0) {
  Write-Host "BACKUP INCOMPLETE OR CORRUPTED - do NOT proceed with any flashing." -ForegroundColor Red
  exit 1
}
Write-Host "Backup verified. Store it offline (2 copies) before any flashing step." -ForegroundColor Green
