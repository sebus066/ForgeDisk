# Ouvre l'application installée et prend une photo de l'écran.
param([string]$App, [string]$Photo)
$p = Start-Process $App -PassThru; Start-Sleep 25
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$r = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $b = [Drawing.Bitmap]::new($r.Width, $r.Height)
[Drawing.Graphics]::FromImage($b).CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save($Photo)
$p.Refresh(); if ($p.HasExited) { Write-Error "L'application s'est fermée (code $($p.ExitCode))"; exit 1 }
"Fenêtre : $($p.MainWindowTitle)"; if ($p.MainWindowTitle -ne 'ForgeDisk') { exit 1 }
Stop-Process -Id $p.Id
