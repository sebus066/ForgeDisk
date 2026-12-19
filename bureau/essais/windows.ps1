# Essais d'écriture réels sur des disques virtuels (VHD). À lancer en administrateur, sur une machine d'essai.
param([string]$Agent)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$A = (Resolve-Path $Agent).Path
$T = Join-Path $env:RUNNER_TEMP "forgedisk-essai"; New-Item -ItemType Directory $T -Force | Out-Null
$script:ok = 0; $script:ko = 0; $script:vhd = $null
function Verdict($vrai, $nom) { if ($vrai) { $script:ok++; "  ok    $nom" } else { $script:ko++; "  ÉCHEC $nom" } }
function Flasher($image, $disque) { $s = & $A flasher $image $disque --oui --virtuels @args 2>&1 | Out-String; $script:sortie = $s.Trim().Split("`n")[-1]; if ($LASTEXITCODE -ne 0) { Write-Host "        $($script:sortie)" }; $LASTEXITCODE -eq 0 }
function Retirer { if ($script:vhd) { "select vdisk file=`"$($script:vhd)`"`ndetach vdisk" | diskpart | Out-Null; Remove-Item $script:vhd -Force; $script:vhd = $null } }
function Neuf($mo) {
  Retirer
  $script:vhd = Join-Path $T "disque$(Get-Random).vhdx"
  "create vdisk file=`"$($script:vhd)`" maximum=$mo type=expandable`nselect vdisk file=`"$($script:vhd)`"`nattach vdisk" | diskpart | Out-Null
  for ($i = 0; $i -lt 40; $i++) { $d = Get-Disk | Where-Object Location -eq $script:vhd; if ($d) { break }; Start-Sleep -Milliseconds 250 }
  $script:numero = $d.Number; "\\.\PhysicalDrive$($d.Number)"
}
function Pareil($image, $disque) {
  $a = [IO.File]::OpenRead($image); $b = [IO.FileStream]::new([Microsoft.Win32.SafeHandles.SafeFileHandle]::new([Ouvrir]::CreateFile($disque, 2147483648, 3, 0, 3, 0, 0), $true), 'Read', 1MB)
  try {
    $x = [byte[]]::new(1MB); $y = [byte[]]::new(1MB)
    while ($a.Position -lt $a.Length) {
      $n = $a.Read($x, 0, 1MB); [Array]::Clear($x, $n, 1MB - $n); $p = [int]([Math]::Ceiling($n / 512) * 512)
      $b.ReadExactly($y, 0, $p)
      if (-not [Linq.Enumerable]::SequenceEqual([ArraySegment[byte]]::new($x, 0, $p), [ArraySegment[byte]]::new($y, 0, $p))) {
        $e = @(0..($p - 1) | Where-Object { $x[$_] -ne $y[$_] }); $debut = $a.Position - $n
        Write-Host "        $($e.Count) octets différents, de $($debut + $e[0]) à $($debut + $e[-1])"; return $false
      }
    }
    $true
  } finally { $a.Dispose(); $b.Dispose() }
}
Add-Type 'using System; using System.Runtime.InteropServices; public class Ouvrir { [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr CreateFile(string n, uint a, uint s, IntPtr x, uint c, uint f, IntPtr t); }'

# Image de 60 Mo avec une table de partitions, dans plusieurs formats. La signature (octets 440 à 443) est remplie :
# quand elle est vide, Windows en écrit une lui-même dès que le disque réapparaît.
$octets = [byte[]]::new(60MB + 3); $hasard = [byte[]]::new(40MB); [Random]::new(1).NextBytes($hasard); [Array]::Copy($hasard, 0, $octets, 2MB, 40MB)
[Array]::Copy([byte[]](0, 254, 255, 255, 12, 254, 255, 255, 0, 8, 0, 0, 0, 200, 1, 0), 0, $octets, 446, 16); [Array]::Copy([byte[]](1, 2, 3, 4), 0, $octets, 440, 4); $octets[510] = 0x55; $octets[511] = 0xAA
$I = "$T\a.img"; [IO.File]::WriteAllBytes($I, $octets)
Compress-Archive $I "$T\a.zip" -CompressionLevel Fastest
$g = [IO.File]::Create("$T\a.img.gz"); $z = [IO.Compression.GZipStream]::new($g, [IO.Compression.CompressionLevel]::Fastest); $z.Write($octets, 0, $octets.Length); $z.Dispose(); $g.Dispose()

"Écriture et relecture"
$D = Neuf 300
foreach ($f in 'a.img', 'a.img.gz', 'a.zip') { Verdict (Flasher "$T\$f" $D) "flash de $f"; Verdict (Pareil $I $D) "contenu identique ($f)" }
Update-Disk -Number $numero -ErrorAction SilentlyContinue
Verdict ((Get-Partition -DiskNumber $numero -ErrorAction SilentlyContinue | Measure-Object).Count -eq 1) "partition visible"

$vide = [byte[]]$octets.Clone(); [Array]::Clear($vide, 440, 4); [IO.File]::WriteAllBytes("$T\vide.img", $vide)
if (Flasher "$T\vide.img" $D) { "        Pour information, image sans signature, après le passage de Windows :"; $null = Pareil "$T\vide.img" $D }

"Refus"
$systeme = (Get-Partition -DriveLetter $env:SystemDrive[0]).DiskNumber
Verdict (-not ((& $A disques | Out-String) -match 'PhysicalDrive')) "aucun disque de la machine dans la liste"
Verdict (-not ((& $A disques --virtuels | Out-String) -match "PhysicalDrive$systeme`"")) "disque du système ($systeme) jamais proposé"
Verdict (-not (Flasher $I $D --essai-corruption)) "corruption détectée à la relecture"
[IO.File]::WriteAllBytes("$T\coupe.gz", [IO.File]::ReadAllBytes("$T\a.img.gz")[0..20000000] + $octets[0..3])
Verdict (-not (Flasher "$T\coupe.gz" $D)) "archive coupée"
$D = Neuf 30
Verdict (-not (Flasher $I $D)) "disque trop petit"

"Volumes ouverts"
$D = Neuf 300
Initialize-Disk -Number $numero -PartitionStyle MBR
$v = New-Partition -DiskNumber $numero -UseMaximumSize -AssignDriveLetter | Format-Volume -FileSystem NTFS -NewFileSystemLabel ESSAI
$l = $v.DriveLetter; Set-Content "${l}:\x.txt" bonjour
Verdict ((& $A disques --virtuels | Out-String) -match "${l}: ESSAI") "lettre et nom du volume affichés"
$ouvert = [IO.File]::Open("${l}:\x.txt", 'Open', 'Read', 'None')
Verdict (-not (Flasher $I $D)) "fichier ouvert sur le disque : refus"
$ouvert.Dispose()
Verdict ((Get-Content "${l}:\x.txt") -eq 'bonjour') "rien n'a été effacé"
Copy-Item $I "${l}:\a.img"
Verdict (-not (Flasher "${l}:\a.img" $D)) "image posée sur le disque à flasher : refus"
Verdict (Flasher $I $D) "volume monté : fermé puis flashé"
Verdict (Pareil $I $D) "contenu identique"

"Clé Windows"
$W = "$T\iso"; New-Item -ItemType Directory "$W\efi\boot", "$W\sources", "$T\wim" -Force | Out-Null
Set-Content "$W\efi\boot\bootx64.efi" efi; Set-Content "$W\sources\boot.wim" boot; Set-Content "$W\Un nom assez long.txt" bonjour
[IO.File]::WriteAllBytes("$T\wim\x", $hasard); [Random]::new(2).NextBytes($hasard); [IO.File]::WriteAllBytes("$T\wim\y", $hasard)
New-WindowsImage -CapturePath "$T\wim" -ImagePath "$W\sources\install.wim" -Name essai -CompressionType None | Out-Null
$f = New-Object -ComObject IMAPI2FS.MsftFileSystemImage; $f.FileSystemsToCreate = 7; $f.VolumeName = 'WIN'; $f.FreeMediaBlocks = 0; $f.Root.AddTree($W, $false)
Add-Type 'using System; using System.IO; using System.Runtime.InteropServices.ComTypes; public class Iso { public static void Ecrire(object o, string p, int taille, int blocs) { var s = (IStream)o; var b = new byte[taille]; using (var f = File.Create(p)) while (blocs-- > 0) { s.Read(b, taille, IntPtr.Zero); f.Write(b, 0, taille); } } }'
$r = $f.CreateResultImage(); [Iso]::Ecrire($r.ImageStream, "$T\win.iso", $r.BlockSize, $r.TotalBlocks)
$info = & $A image "$T\win.iso" | Out-String
Verdict ($info -match '"is_windows": true') "ISO de Windows reconnue"
$D = Neuf 700
$env:FORGEDISK_LIMITE_WIM = '50000000'; Verdict (Flasher "$T\win.iso" $D) "clé Windows écrite et relue"
Update-Disk -Number $numero -ErrorAction SilentlyContinue
$p = Get-Partition -DiskNumber $numero | Select-Object -First 1
if (-not $p.DriveLetter) { $p | Add-PartitionAccessPath -AssignDriveLetter; $p = Get-Partition -DiskNumber $numero | Select-Object -First 1 }
$l = "$($p.DriveLetter):"
$c = chkdsk $l 2>&1 | Out-String; Verdict ($LASTEXITCODE -eq 0) "FAT32 sans erreur (chkdsk)"
$memes = Get-ChildItem $W -Recurse -File | Where-Object Name -ne install.wim | ForEach-Object { (Get-FileHash $_.FullName).Hash -eq (Get-FileHash ($l + $_.FullName.Substring($W.Length))).Hash }
Verdict ($memes.Count -eq 3 -and $memes -notcontains $false) "fichiers identiques"
$parts = (Get-ChildItem "$l\sources" -Filter *.swm).Count
New-Item -ItemType Directory "$T\sorti" -Force | Out-Null
dism /English /Apply-Image "/ImageFile:$l\sources\install.swm" "/SWMFile:$l\sources\install*.swm" /Index:1 "/ApplyDir:$T\sorti" | Out-Null
Verdict ($parts -ge 2 -and (Get-FileHash "$T\sorti\x").Hash -eq (Get-FileHash "$T\wim\x").Hash -and (Get-FileHash "$T\sorti\y").Hash -eq (Get-FileHash "$T\wim\y").Hash) "install.wim découpé en $parts morceaux valides"
Verdict (-not (Get-DiskImage "$T\win.iso").Attached) "ISO refermée"
Retirer
""; "$ok réussis, $ko échoués"
if ($ko) { exit 1 }
