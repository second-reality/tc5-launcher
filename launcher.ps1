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

if (-not ('TC5Launcher.Native' -as [type])) {
  Add-Type -Namespace TC5Launcher -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);
'@
}
# Own taskbar identity, so the taskbar shows the window icon instead of grouping it under
# powershell.exe with the PowerShell icon. Must be set before any window is shown.
[void][TC5Launcher.Native]::SetCurrentProcessExplicitAppUserModelID('TC5Launcher.Launcher')

# Remove "Pin to taskbar" from the window taskbar menu (System.AppUserModel.PreventPinning):
# pinning would pin powershell.exe, not the launcher.
if (-not ('TC5Launcher.Taskbar' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace TC5Launcher {
  public static class Taskbar {
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
      void GetCount(out uint count);
      void GetAt(uint index, out PropertyKey key);
      void GetValue(ref PropertyKey key, out PropVariant value);
      void SetValue(ref PropertyKey key, ref PropVariant value);
      void Commit();
    }
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey { public Guid fmtid; public uint pid; }
    // PROPVARIANT holding a VT_BOOL (24 bytes on x64).
    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant {
      [FieldOffset(0)] public ushort vt;
      [FieldOffset(8)] public short boolVal;
      [FieldOffset(16)] public long pad;
    }
    [DllImport("shell32.dll")]
    static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid,
      [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);

    public static void PreventPinning(IntPtr hwnd) {
      Guid iid = typeof(IPropertyStore).GUID;
      IPropertyStore store;
      Marshal.ThrowExceptionForHR(SHGetPropertyStoreForWindow(hwnd, ref iid, out store));
      try {
        PropertyKey key = new PropertyKey();
        key.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"); key.pid = 9;
        PropVariant v = new PropVariant();
        v.vt = 11; v.boolVal = -1;   // VT_BOOL, VARIANT_TRUE
        store.SetValue(ref key, ref v);
        store.Commit();
      } finally {
        Marshal.ReleaseComObject(store);
      }
    }
  }
}
'@
}
# Only keep the GUI: hide the console window this script runs in (errors are shown in
# message boxes).
$console = [TC5Launcher.Native]::GetConsoleWindow()
if ($console -ne [IntPtr]::Zero) { [void][TC5Launcher.Native]::ShowWindow($console, 0) }   # SW_HIDE
# Crisp rendering on high-DPI screens: the layout only uses auto-sized controls and sizes
# scaled with Px.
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

# Default game executable: the usual location next to these scripts, only if it exists.
$DefaultGamePath = Join-Path $Root "TC5\Binaries\Win64\$GameExeName"
if (-not (Test-Path -LiteralPath $DefaultGamePath -PathType Leaf)) { $DefaultGamePath = '' }

$Settings = [ordered]@{
  GamePath   = $DefaultGamePath
  Resolution = $DefaultResolution
  WindowMode = 'Fullscreen'
  Language   = 'INT'
  PlaySide   = 1
  MouseMode  = 'Absolute'
  KeyMapping = [ordered]@{
    Enabled    = $true
    Quit       = 'Escape'
    LeftPedal  = 'L'
    RightPedal = 'R'
    Weapon     = 'W'
    Crosshair  = 'S'
    Credit     = 'C'
  }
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
if (-not $Settings.GamePath) { $Settings.GamePath = $DefaultGamePath }   # nothing selected yet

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
# Window and taskbar icon: icon.png next to this script (Time Crisis 5 icon by Leprechaun2055,
# https://www.steamgriddb.com/icon/83948). Optional, the default icon is kept if missing.
$iconFile = Join-Path $Root 'icon.png'
if (Test-Path -LiteralPath $iconFile -PathType Leaf) {
  try {
    $png = New-Object System.Drawing.Bitmap $iconFile
    $bmp = New-Object System.Drawing.Bitmap $png, 256, 256
    $form.Icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    $png.Dispose()
  } catch {}
}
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

# The extra control (description, button) is placed right after the control, in the same
# cell, rather than in a column aligned after the widest control.
function Add-Row([string]$label, $control, $extra) {
  $row = $table.RowCount
  $table.RowCount++
  $table.Controls.Add((New-Label $label), 0, $row)
  if ($control -and $extra) {
    $p = New-Object System.Windows.Forms.FlowLayoutPanel
    $p.AutoSize = $true
    $p.AutoSizeMode = 'GrowAndShrink'
    $p.WrapContents = $false
    $p.Margin = New-Object System.Windows.Forms.Padding 0
    $control.Anchor = 'Left'   # no Top/Bottom anchor: vertically centered in the flow row
    $extra.Anchor = 'Left'
    $p.Controls.Add($control)
    $p.Controls.Add($extra)
    $p.Anchor = 'Left'
    $table.Controls.Add($p, 1, $row)
    $table.SetColumnSpan($p, 2)
  } elseif ($control) {
    $control.Anchor = 'Left'
    $table.Controls.Add($control, 1, $row)
  }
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
  if (-not $Settings.GamePath) {
    "Select the game executable $GameExeName (in TC5\Binaries\Win64)."
  } elseif (-not (Test-Path -LiteralPath $Settings.GamePath -PathType Leaf)) {
    "Game executable not found:`n$($Settings.GamePath)`n`nSelect $GameExeName (in TC5\Binaries\Win64)."
  }
})

# ---------------------------------------------------------------------------------------------
# Resolution and window mode
# ---------------------------------------------------------------------------------------------
Add-Header 'Display'
$ResolutionKeys = @($Resolutions.Keys)
$cbRes = New-Combo @($ResolutionKeys | ForEach-Object { '{0}  ({1} x {2})' -f $_, $Resolutions[$_][0], $Resolutions[$_][1] })
$i = [Array]::IndexOf($ResolutionKeys, [string]$Settings.Resolution)
if ($i -lt 0) { $i = [Array]::IndexOf($ResolutionKeys, $DefaultResolution) }
$cbRes.SelectedIndex = $i
$rgWindow = New-RadioGroup @('Fullscreen', 'Windowed')
$rgWindow.FlowDirection = 'LeftToRight'
$rgWindow.Controls[$(if ($Settings.WindowMode -eq 'Windowed') { 1 } else { 0 })].Checked = $true
Add-Row 'Resolution' $cbRes (New-Label "Desktop: $($screen.Width) x $($screen.Height)")
Add-Row 'Window mode' $rgWindow
[void]$Collectors.Add({
  $Settings.Resolution = $ResolutionKeys[$cbRes.SelectedIndex]
  $Settings.WindowMode = $(if ($rgWindow.Controls[1].Checked) { 'Windowed' } else { 'Fullscreen' })
})
[void]$ArgBuilders.Add({
  $r = $Resolutions[$Settings.Resolution]
  "-ResX=$($r[0])"; "-ResY=$($r[1])"
  if ($Settings.WindowMode -eq 'Windowed') { '-windowed' } else { '-fullscreen' }
})

# ---------------------------------------------------------------------------------------------
# Language
# ---------------------------------------------------------------------------------------------
Add-Header 'Language'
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
Add-Header 'Gameplay'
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
# Absolute mode: absolute_input.ps1 keeps the game in Guncon3 input mode (5), which maps the
# Windows cursor position to the crosshair.
[void]$HelperStarters.Add({
  if ($Settings.MouseMode -eq 'Absolute') { Start-Helper 'absolute_input.ps1' @('-Mode', '5') }
})

# ---------------------------------------------------------------------------------------------
# Key mapping (keys.ps1)
# ---------------------------------------------------------------------------------------------
# Action id (keys.ps1 parameter), label, key the game receives.
$KeyActions = @(
  @('Quit',       'Quit',                'Ctrl+Q (Alt+F4 also quits)'),
  @('LeftPedal',  'Left pedal',          'T (held)'),
  @('RightPedal', 'Right pedal',         'Y (held)'),
  @('Weapon',     'Change weapon',       'O'),
  @('Crosshair',  'Show/hide crosshair', 'Shift+H'),
  @('Credit',     'Add credit',          'Shift+T'))
$DefaultKeys = @{ Quit = 'Escape'; LeftPedal = 'L'; RightPedal = 'R'; Weapon = 'W'; Crosshair = 'S'; Credit = 'C' }
# Keys that cannot be remapped on their own.
$ModifierKeys = 'ShiftKey', 'ControlKey', 'Menu', 'LShiftKey', 'RShiftKey', 'LControlKey',
                'RControlKey', 'LMenu', 'RMenu', 'LWin', 'RWin', 'Apps', 'None'

function Test-KeyName([string]$name) {
  $vk = 0
  try { $vk = [int][System.Windows.Forms.Keys]$name } catch {}
  $vk -gt 0 -and $vk -le 0xFE -and $ModifierKeys -notcontains $name
}

$cbKeys = New-Object System.Windows.Forms.CheckBox
$cbKeys.Text = 'Remap keys while the game has focus'
$cbKeys.AutoSize = $true
$cbKeys.Checked = [bool]$Settings.KeyMapping.Enabled
Add-Row 'Key mapping' $cbKeys
$table.SetColumnSpan($cbKeys, 2)

$KeyBoxes = @{}
foreach ($a in $KeyActions) {
  $id = $a[0]
  $tb = New-Object System.Windows.Forms.TextBox
  $tb.ReadOnly = $true
  $tb.BackColor = [System.Drawing.SystemColors]::Window
  $tb.Cursor = [System.Windows.Forms.Cursors]::Hand
  $tb.Width = Px 140
  $name = [string]$Settings.KeyMapping[$id]
  if (-not (Test-KeyName $name)) { $name = $DefaultKeys[$id] }
  $tb.Text = $name
  # Click the box, then press the new key. All keys (Tab, Enter, Escape, arrows) are captured
  # instead of being used for dialog navigation.
  $tb.Add_PreviewKeyDown({ param($s, $e) $e.IsInputKey = $true })
  $tb.Add_KeyDown({
    param($s, $e)
    $e.Handled = $true
    $e.SuppressKeyPress = $true
    $k = $e.KeyCode.ToString()
    if (Test-KeyName $k) { $s.Text = $k }
  })
  $tb.Add_Enter({ param($s, $e) $s.BackColor = [System.Drawing.Color]::LightYellow })
  $tb.Add_Leave({ param($s, $e) $s.BackColor = [System.Drawing.SystemColors]::Window })
  $KeyBoxes[$id] = $tb
  Add-Row ('    ' + $a[1]) $tb (New-Label ('-> game key ' + $a[2]))
}
$lbKeysHint = New-Label 'Click a box, then press the key to use.'
$lbKeysHint.ForeColor = [System.Drawing.SystemColors]::GrayText
Add-Row '' $lbKeysHint
$table.SetColumnSpan($lbKeysHint, 2)

$updateKeys = { foreach ($tb in $KeyBoxes.Values) { $tb.Enabled = $cbKeys.Checked } }
$cbKeys.Add_CheckedChanged($updateKeys)
& $updateKeys

[void]$Collectors.Add({
  $Settings.KeyMapping.Enabled = $cbKeys.Checked
  foreach ($a in $KeyActions) { $Settings.KeyMapping[$a[0]] = $KeyBoxes[$a[0]].Text }
})
[void]$Validators.Add({
  if ($Settings.KeyMapping.Enabled) {
    $used = @($KeyActions | ForEach-Object { $Settings.KeyMapping[$_[0]] })
    $dups = @($used | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($dups.Count) { "Key mapping: each key can only be used once ($($dups -join ', '))." }
  }
})
[void]$HelperStarters.Add({
  if ($Settings.KeyMapping.Enabled) {
    $a = @(foreach ($act in $KeyActions) { '-' + $act[0]; $Settings.KeyMapping[$act[0]] })
    Start-Helper 'keys.ps1' $a
  }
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

# ---------------------------------------------------------------------------------------------
# Banner
# ---------------------------------------------------------------------------------------------
# banner.png next to this script (Time Crisis 5 grid by Ichiron47,
# https://www.steamgriddb.com/grid/444277), shown above the settings and scaled to their
# width. Only the middle half of its height is shown (the logo is centered), to keep the
# window compact. Optional, skipped if missing.
$bannerFile = Join-Path $Root 'banner.png'
if (Test-Path -LiteralPath $bannerFile -PathType Leaf) {
  try {
    $src = [System.Drawing.Image]::FromFile($bannerFile)
    $crop = New-Object System.Drawing.Rectangle 0, ([int]($src.Height / 4)), $src.Width, ([int]($src.Height / 2))
    $img = New-Object System.Drawing.Bitmap $crop.Width, $crop.Height
    $gr = [System.Drawing.Graphics]::FromImage($img)
    $gr.DrawImage($src, (New-Object System.Drawing.Rectangle 0, 0, $crop.Width, $crop.Height), $crop,
      [System.Drawing.GraphicsUnit]::Pixel)
    $gr.Dispose(); $src.Dispose()
    $w = $table.PreferredSize.Width
    $pb = New-Object System.Windows.Forms.PictureBox
    $pb.Image = $img
    $pb.SizeMode = 'Zoom'
    $pb.Location = $table.Location
    $pb.Size = New-Object System.Drawing.Size $w, ([int]($w * $img.Height / $img.Width))
    $form.Controls.Add($pb)
    $table.Location = New-Object System.Drawing.Point $table.Left, ($pb.Bottom + (Px 6))
  } catch {}
}

# Save on close too (also after launching: saving twice is harmless).
$form.Add_FormClosing({ try { Save-Settings } catch {} })
# Before the window is shown, so the taskbar button never offers "Pin to taskbar".
$form.Add_HandleCreated({ try { [TC5Launcher.Taskbar]::PreventPinning($form.Handle) } catch {} })

[void]$form.ShowDialog()
