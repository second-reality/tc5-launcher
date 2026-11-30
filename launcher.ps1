# Time Crisis 5 - launcher GUI.
#
# Usage: double-click tc5_launcher.bat, or
#   powershell -ExecutionPolicy Bypass -File launcher.ps1
#
# Only uses Windows PowerShell 5.1 and WinForms, both shipped with Windows 10 and 11.
# Settings are saved to settings.json next to this script and reloaded on start.

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
trap {
  [void][System.Windows.Forms.MessageBox]::Show("Unexpected error:`n$($_.Exception.Message)",
    'Time Crisis 5 Launcher', 'OK', 'Error')
  exit 1
}
[System.Windows.Forms.Application]::EnableVisualStyles()

# Crisp rendering on high-DPI screens: the layout only uses auto-sized controls and sizes
# scaled with Px.
if (-not ('TC5Launcher.Native' -as [type])) {
  Add-Type -Namespace TC5Launcher -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
'@
}
[void][TC5Launcher.Native]::SetProcessDPIAware()
$g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $Scale = $g.DpiX / 96; $g.Dispose()
function Px([int]$v) { [int]($v * $Scale) }

$Root = $PSScriptRoot
$SettingsFile = Join-Path $Root 'settings.json'
$PowerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$GameExeName = 'TimeCrisisGame-Win64-Shipping.exe'

# ---------------------------------------------------------------------------------------------
# Settings (defaults, overridden by settings.json)
# ---------------------------------------------------------------------------------------------
# -Language codes supported by the game.
$Languages = [ordered]@{
  INT = 'English'
  JPN = 'Japanese'
  CHN = 'Chinese'
  ESN = 'Spanish'
  IND = 'Indonesian'
  ITA = 'Italian'
  KOR = 'Korean'
  POR = 'Portuguese (Brazilian)'
  RUS = 'Russian'
  THA = 'Thai'
}

$Resolutions = [ordered]@{
  '720p'  = 1280, 720
  '1080p' = 1920, 1080
  '1440p' = 2560, 1440
  '4k'    = 3840, 2160
}
# Default resolution: the primary screen one if listed (the game should match the desktop).
$DefaultResolution = '1080p'
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
foreach ($k in $Resolutions.Keys) {
  if ($Resolutions[$k][0] -eq $screen.Width -and $Resolutions[$k][1] -eq $screen.Height) { $DefaultResolution = $k }
}

$Settings = [ordered]@{
  GamePath   = Join-Path $Root "TC5\Binaries\Win64\$GameExeName"
  Resolution = $DefaultResolution
  Language   = 'INT'
  PlaySide   = 1
  MouseMode  = 'Absolute'
}

# Copy values from the parsed JSON into $target, keeping defaults for missing entries.
function Merge-Settings($target, $source) {
  foreach ($k in @($target.Keys)) {
    $p = $source.PSObject.Properties[$k]
    if (-not $p -or $null -eq $p.Value) { continue }
    if ($target[$k] -is [System.Collections.IDictionary]) {
      if ($p.Value -is [System.Management.Automation.PSCustomObject]) { Merge-Settings $target[$k] $p.Value }
    } else {
      $target[$k] = $p.Value
    }
  }
}

if (Test-Path -LiteralPath $SettingsFile) {
  try {
    Merge-Settings $Settings ([IO.File]::ReadAllText($SettingsFile) | ConvertFrom-Json)
  } catch {
    [void][System.Windows.Forms.MessageBox]::Show(
      "Could not read settings.json, using defaults.`n$($_.Exception.Message)",
      'Time Crisis 5 Launcher', 'OK', 'Warning')
  }
}

# Each section registers:
#  - a collector, copying its control values into $Settings,
#  - optionally an argument builder, returning game command line arguments,
#  - optionally a validator, returning an error message (or nothing),
#  - optionally a helper starter, launching a companion script before the game.
$Collectors = New-Object System.Collections.ArrayList
$ArgBuilders = New-Object System.Collections.ArrayList
$Validators = New-Object System.Collections.ArrayList
$HelperStarters = New-Object System.Collections.ArrayList

function Save-Settings {
  foreach ($c in $Collectors) { & $c }
  $json = $Settings | ConvertTo-Json -Depth 5
  [IO.File]::WriteAllText($SettingsFile, $json, (New-Object System.Text.UTF8Encoding $false))
}

# Start a companion script (next to this one) in a minimized Windows PowerShell window.
function Start-Helper([string]$script, [string[]]$arguments) {
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Minimized',
         '-File', ('"{0}"' -f (Join-Path $Root $script))) + $arguments
  Start-Process -FilePath $PowerShellExe -ArgumentList $a -WindowStyle Minimized
}

# ---------------------------------------------------------------------------------------------
# Window and layout helpers
# ---------------------------------------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Time Crisis 5 Launcher'
$form.Font = [System.Drawing.SystemFonts]::MessageBoxFont
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.AutoSize = $true
$form.AutoSizeMode = 'GrowAndShrink'
$form.Padding = New-Object System.Windows.Forms.Padding (Px 10)

# Rows of: label | control | extra.
$table = New-Object System.Windows.Forms.TableLayoutPanel
$table.AutoSize = $true
$table.AutoSizeMode = 'GrowAndShrink'
$table.ColumnCount = 3
$table.RowCount = 0
$table.Location = New-Object System.Drawing.Point (Px 10), (Px 10)
$form.Controls.Add($table)

function New-Label([string]$text) {
  $l = New-Object System.Windows.Forms.Label
  $l.Text = $text
  $l.AutoSize = $true
  $l.Anchor = 'Left'
  $l
}

function Add-Row([string]$label, $control, $extra) {
  $row = $table.RowCount
  $table.RowCount++
  $table.Controls.Add((New-Label $label), 0, $row)
  if ($control) { $control.Anchor = 'Left'; $table.Controls.Add($control, 1, $row) }
  if ($extra) { $extra.Anchor = 'Left'; $table.Controls.Add($extra, 2, $row) }
}

function Add-Header([string]$text) {
  $l = New-Label $text
  $l.Font = New-Object System.Drawing.Font $form.Font, ([System.Drawing.FontStyle]::Bold)
  $l.Margin = New-Object System.Windows.Forms.Padding 0, (Px 12), 0, (Px 3)
  $row = $table.RowCount
  $table.RowCount++
  $table.Controls.Add($l, 0, $row)
  $table.SetColumnSpan($l, 3)
}

function New-Combo([string[]]$items) {
  $c = New-Object System.Windows.Forms.ComboBox
  $c.DropDownStyle = 'DropDownList'
  [void]$c.Items.AddRange($items)
  $c.Width = Px 240
  $c
}

# A group of radio buttons (own container, so groups are independent).
function New-RadioGroup([string[]]$texts) {
  $p = New-Object System.Windows.Forms.FlowLayoutPanel
  $p.AutoSize = $true
  $p.AutoSizeMode = 'GrowAndShrink'
  $p.FlowDirection = 'TopDown'
  $p.Margin = New-Object System.Windows.Forms.Padding 0
  foreach ($t in $texts) {
    $r = New-Object System.Windows.Forms.RadioButton
    $r.Text = $t
    $r.AutoSize = $true
    $p.Controls.Add($r)
  }
  $p
}

# ---------------------------------------------------------------------------------------------
# Game executable
# ---------------------------------------------------------------------------------------------
Add-Header 'Game'
$tbPath = New-Object System.Windows.Forms.TextBox
$tbPath.Width = Px 420
$tbPath.Text = [string]$Settings.GamePath
$btBrowse = New-Object System.Windows.Forms.Button
$btBrowse.Text = 'Browse...'
$btBrowse.AutoSize = $true
$btBrowse.Add_Click({
  $d = New-Object System.Windows.Forms.OpenFileDialog
  $d.Title = "Select $GameExeName"
  $d.Filter = "Time Crisis 5 ($GameExeName)|$GameExeName|Executables (*.exe)|*.exe"
  $cur = $tbPath.Text.Trim()
  if ($cur -and (Test-Path -LiteralPath (Split-Path -Parent $cur) -PathType Container)) {
    $d.InitialDirectory = Split-Path -Parent $cur
  }
  if ($d.ShowDialog($form) -eq 'OK') { $tbPath.Text = $d.FileName }
})
Add-Row 'Game executable' $tbPath $btBrowse
[void]$Collectors.Add({ $Settings.GamePath = $tbPath.Text.Trim().Trim('"') })
[void]$Validators.Add({
  if (-not $Settings.GamePath -or -not (Test-Path -LiteralPath $Settings.GamePath -PathType Leaf)) {
    "Game executable not found:`n$($Settings.GamePath)`n`nSelect $GameExeName (in TC5\Binaries\Win64)."
  }
})

# ---------------------------------------------------------------------------------------------
# Resolution
# ---------------------------------------------------------------------------------------------
Add-Header 'Display'
$ResolutionKeys = @($Resolutions.Keys)
$cbRes = New-Combo @($ResolutionKeys | ForEach-Object { '{0}  ({1} x {2})' -f $_, $Resolutions[$_][0], $Resolutions[$_][1] })
$i = [Array]::IndexOf($ResolutionKeys, [string]$Settings.Resolution)
if ($i -lt 0) { $i = [Array]::IndexOf($ResolutionKeys, $DefaultResolution) }
$cbRes.SelectedIndex = $i
Add-Row 'Resolution' $cbRes (New-Label "Desktop: $($screen.Width) x $($screen.Height)")
[void]$Collectors.Add({ $Settings.Resolution = $ResolutionKeys[$cbRes.SelectedIndex] })
[void]$ArgBuilders.Add({
  $r = $Resolutions[$Settings.Resolution]
  "-ResX=$($r[0])"; "-ResY=$($r[1])"
})

# ---------------------------------------------------------------------------------------------
# Language
# ---------------------------------------------------------------------------------------------
$LanguageKeys = @($Languages.Keys)
$cbLang = New-Combo @($LanguageKeys | ForEach-Object { '{0}  ({1})' -f $Languages[$_], $_ })
$i = [Array]::IndexOf($LanguageKeys, ([string]$Settings.Language).ToUpper())
$cbLang.SelectedIndex = [Math]::Max(0, $i)
Add-Row 'Language' $cbLang
[void]$Collectors.Add({ $Settings.Language = $LanguageKeys[$cbLang.SelectedIndex] })
[void]$ArgBuilders.Add({ "-Language=$($Settings.Language)" })

# ---------------------------------------------------------------------------------------------
# Player view
# ---------------------------------------------------------------------------------------------
$rgSide = New-RadioGroup @('Player 1', 'Player 2')
$rgSide.FlowDirection = 'LeftToRight'
$side = 1
try { $side = [int]$Settings.PlaySide } catch {}
if ($side -ne 2) { $side = 1 }
$rgSide.Controls[$side - 1].Checked = $true
Add-Row 'Player view' $rgSide (New-Label 'Each player sees the stage from their own angle')
[void]$Collectors.Add({ $Settings.PlaySide = $(if ($rgSide.Controls[1].Checked) { 2 } else { 1 }) })
[void]$ArgBuilders.Add({ "-playside=$($Settings.PlaySide)" })

# ---------------------------------------------------------------------------------------------
# Mouse coordinates
# ---------------------------------------------------------------------------------------------
Add-Header 'Input'
$rgMouse = New-RadioGroup @(
  'Absolute: aim follows the pointer position 1:1 (lightgun, touchscreen, remote desktop)',
  'Relative: game default mouse mode (aim moved by mouse deltas)')
$rgMouse.Controls[$(if ($Settings.MouseMode -eq 'Relative') { 1 } else { 0 })].Checked = $true
Add-Row 'Mouse coordinates' $rgMouse
$table.SetColumnSpan($rgMouse, 2)
[void]$Collectors.Add({ $Settings.MouseMode = $(if ($rgMouse.Controls[1].Checked) { 'Relative' } else { 'Absolute' }) })
# Absolute mode: force_guncon.ps1 keeps the game in Guncon3 input mode (5), which maps the
# Windows cursor position to the crosshair.
[void]$HelperStarters.Add({
  if ($Settings.MouseMode -eq 'Absolute') { Start-Helper 'force_guncon.ps1' @('-Mode', '5') }
})

# ---------------------------------------------------------------------------------------------
# Launch
# ---------------------------------------------------------------------------------------------
function Start-Game {
  try {
    Save-Settings
    $errors = @(foreach ($v in $Validators) { & $v })
    if ($errors.Count) {
      [void][System.Windows.Forms.MessageBox]::Show($form, ($errors -join "`n`n"),
        'Time Crisis 5 Launcher', 'OK', 'Warning')
      return
    }
    $gameArgs = @('-NOINI') + @(foreach ($b in $ArgBuilders) { & $b })
    foreach ($h in $HelperStarters) { & $h }   # helpers wait for the game, start them first
    Start-Process -FilePath $Settings.GamePath -ArgumentList $gameArgs `
      -WorkingDirectory (Split-Path -Parent $Settings.GamePath)
    $form.Close()
  } catch {
    [void][System.Windows.Forms.MessageBox]::Show($form, "Launch failed:`n$($_.Exception.Message)",
      'Time Crisis 5 Launcher', 'OK', 'Error')
  }
}

$btLaunch = New-Object System.Windows.Forms.Button
$btLaunch.Text = 'Launch game'
$btLaunch.AutoSize = $true
$btLaunch.Padding = New-Object System.Windows.Forms.Padding (Px 8), (Px 2), (Px 8), (Px 2)
$btLaunch.Margin = New-Object System.Windows.Forms.Padding 0, (Px 14), 0, 0
$btLaunch.Anchor = 'Right'
$btLaunch.Add_Click({ Start-Game })
$row = $table.RowCount
$table.RowCount++
$table.Controls.Add($btLaunch, 0, $row)
$table.SetColumnSpan($btLaunch, 3)
$form.AcceptButton = $btLaunch

# Save on close too (also after launching: saving twice is harmless).
$form.Add_FormClosing({ try { Save-Settings } catch {} })

[void]$form.ShowDialog()
