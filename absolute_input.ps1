# Time Crisis 5 - runtime input-mode injector (no file modification).
#
# Usage (in the VM; can be started before the game, launcher.ps1 does it in absolute mouse mode):
#   powershell -ExecutionPolicy Bypass -File absolute_input.ps1            # force Guncon3 (5)
#   powershell -ExecutionPolicy Bypass -File absolute_input.ps1 -ReadOnly  # only report the mode
#   powershell -ExecutionPolicy Bypass -File absolute_input.ps1 -Mode 0    # force another mode
#
# What it does: finds the RailsShooterPlayerController-derived objects (the
# TimeCrisisPlayerController) through the engine's global object/name tables and keeps their
# InputPeripheral byte at the requested value.
#   0 Mouse, 1 WiiRemote, 2 X, 3 JoyPadRight, 4 GunPeripheral (arcade COM gun), 5 Guncon3, 6 AutoPlay
# Waits for the game to start and exits ~1 s after the game quits.
# Stop with Ctrl+C. Game files are not modified; a log goes to %TEMP%\tc5_injector.log.
#
# ---------------------------------------------------------------------------------------------
# Background: why this exists
# ---------------------------------------------------------------------------------------------
# Problem: with an absolute, cursor-based input (the pointer is positioned in absolute screen
# coordinates, e.g. via SendInput with MOUSEEVENTF_ABSOLUTE), menus followed the pointer
# correctly, but in gameplay the aim used a wrong scale (it jumped far too much and stuck to
# the screen edges).
#
# Findings (reverse engineering of TimeCrisisGame-Win64-Shipping.exe, UE3, and of the
# UnrealScript in TimeCrisisGame.u / RailsShooterGame.u):
#  - Menus are Scaleform UI driven by the Windows cursor, so absolute input just works there.
#  - In gameplay, TCMouseInterfacePlayerInput.UpdatePlayerInput() picks the aim source from
#    PlayerController.InputPeripheral:
#      4 GunPeripheral: arcade light gun on a COM port (raw 0..1023 coords + calibration table)
#      5 Guncon3      : native UpdateMousePositionWithGuncon3() -> GetCursorPos/ScreenToClient
#                       divided by the client size -> aim = cursor * HUD size (absolute, exact)
#      0 Mouse/other  : UpdateWithMouse(): MousePosition += aMouseX/aMouseY, i.e. RELATIVE
#                       DirectInput deltas (1 count = 1 rendered pixel), then the game warps the
#                       Windows cursor onto its crosshair (SetMouse). With absolute injected input
#                       those deltas are huge -> wrong scale, cursor pinned to the edges.
#  - The game starts with InputPeripheral = 4; when no arcade gun answers on a COM port,
#    UpdatePeripheral() applies FallbackInputPeripheral (ini) but then unconditionally forces
#    InputPeripheral = 0 (Mouse). So no ini setting can select Guncon3, and the developer debug
#    menu (Hardware > Input) is locked behind an arcade maintenance dongle in this shipping build.
#  - Verified in the VM with this script: -ReadOnly reported mode 0 (Mouse); forcing 5 (Guncon3)
#    makes the crosshair follow the absolute pointer 1:1.
#
# How it works (engine layout of this exe build):
#  - Name table (TArray<FNameEntry*>) at exe RVA 0x17BCE70; entry flags at +0x08 (bit0 = wide),
#    string at +0x14.
#  - UObject: Index +0x38, Name (FName) +0x48, Class +0x50; UStruct::SuperField +0x78.
#  - The object table (GObjObjects) is located by scanning the exe .data section for a TArray
#    whose element i has Index == i.
#  - UProperty Outer/Offset field positions are self-calibrated using
#    TCMouseInterfacePlayerInput.X1, which the native code stores at object offset 0x2E8; the
#    offset of RailsShooterPlayerController.InputPeripheral is then read from its UProperty.
#  - Every 200 ms the byte is read and, if different, rewritten; objects are rescanned every 5 s
#    because a new controller is spawned on each level load.
param([int]$Mode = 5, [switch]$ReadOnly)

Add-Type @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public class TC5 {
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(int a, bool i, int pid);
  [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr h, IntPtr a, byte[] b, IntPtr n, out IntPtr r);
  [DllImport("kernel32.dll")] static extern bool WriteProcessMemory(IntPtr h, IntPtr a, byte[] b, IntPtr n, out IntPtr r);
  IntPtr h; long baseAddr;
  // Engine layout of this build (TimeCrisisGame-Win64-Shipping.exe, UE3 x64):
  const long RVA_GNAMES = 0x17bce70;              // TArray<FNameEntry*>
  const long RVA_DATA = 0x1687000, DATA_SIZE = 0x200240;
  const int OBJ_INDEX = 0x38, OBJ_NAME = 0x48, OBJ_CLASS = 0x50, NAME_STR = 0x14, NAME_FLAGS = 0x8;
  public int OuterOff = -1, PropOffsetOff = -1;
  long gnData; int gnNum; long goData; int goNum;
  Dictionary<int,string> nameCache = new Dictionary<int,string>();
  public List<string> Log = new List<string>();

  public TC5(int pid, long moduleBase) {
    h = OpenProcess(0x0438, false, pid);   // VM_READ|VM_WRITE|VM_OPERATION|QUERY_INFORMATION
    if (h == IntPtr.Zero) throw new Exception("OpenProcess failed (run PowerShell as administrator?)");
    baseAddr = moduleBase;
  }
  public byte[] Read(long a, int n) { var b = new byte[n]; IntPtr r; if (!ReadProcessMemory(h, (IntPtr)a, b, (IntPtr)n, out r) || (long)r != n) return null; return b; }
  public long Q(long a) { var b = Read(a, 8); return b == null ? 0 : BitConverter.ToInt64(b, 0); }
  public int I(long a) { var b = Read(a, 4); return b == null ? int.MinValue : BitConverter.ToInt32(b, 0); }
  public bool WriteByte(long a, byte v) { IntPtr r; return WriteProcessMemory(h, (IntPtr)a, new byte[]{v}, (IntPtr)1, out r); }

  public string Name(int idx) {
    string s; if (nameCache.TryGetValue(idx, out s)) return s;
    if (idx < 0 || idx >= gnNum) return null;
    long e = Q(gnData + 8L * idx); if (e == 0) return null;
    int flags = I(e + NAME_FLAGS); var b = Read(e + NAME_STR, 256); if (b == null) return null;
    if ((flags & 1) != 0) { s = Encoding.Unicode.GetString(b); } else { s = Encoding.ASCII.GetString(b); }
    int z = s.IndexOf('\0'); if (z >= 0) s = s.Substring(0, z);
    nameCache[idx] = s; return s;
  }
  public string ObjName(long o) { if (o == 0) return null; return Name(I(o + OBJ_NAME)); }
  public string ClassName(long o) { long c = Q(o + OBJ_CLASS); return c == 0 ? null : ObjName(c); }

  public void Init() {
    gnData = Q(baseAddr + RVA_GNAMES); gnNum = I(baseAddr + RVA_GNAMES + 8);
    if (gnData == 0 || gnNum < 1000 || Name(0) != "None" || Name(1) != "ByteProperty")
      throw new Exception("Name table not found/valid (different exe version?) num=" + gnNum + " name0=" + Name(0));
    Log.Add(String.Format("Names: {0} entries", gnNum));
    // Find GObjObjects: a TArray<UObject*> in .data whose element i has Index == i.
    var data = Read(baseAddr + RVA_DATA, (int)DATA_SIZE);
    for (int off = 0; off + 16 <= data.Length; off += 8) {
      long p = BitConverter.ToInt64(data, off); int num = BitConverter.ToInt32(data, off + 8), max = BitConverter.ToInt32(data, off + 12);
      if (p == 0 || num < 10000 || max < num || num > 10000000) continue;
      bool ok = true;
      for (int i = 1; i <= 5 && ok; i++) { long o = Q(p + 8L * i); if (o == 0 || I(o + OBJ_INDEX) != i) ok = false; }
      if (!ok) continue;
      goData = p; goNum = num;
      Log.Add(String.Format("Objects: table at exe+0x{0:X}, {1} entries", RVA_DATA + off, num));
      break;
    }
    if (goData == 0) throw new Exception("Object table not found");
  }

  // Returns list of objects matching (class name, object name or null).
  public List<long> FindObjects(string cls, string name) {
    var res = new List<long>();
    // re-read count (objects get added)
    var ptrs = Read(goData, 8 * goNum); if (ptrs == null) return res;
    for (int i = 0; i < goNum; i++) {
      long o = BitConverter.ToInt64(ptrs, 8 * i); if (o == 0) continue;
      var hdr = Read(o + OBJ_NAME, 16); if (hdr == null) continue;
      int ni = BitConverter.ToInt32(hdr, 0); long c = BitConverter.ToInt64(hdr, 8);
      if (name != null && Name(ni) != name) continue;
      if (c == 0 || ObjName(c) != cls) continue;
      res.Add(o);
    }
    return res;
  }
  // Walk the class chain via UStruct::SuperField (+0x78).
  public bool IsA(long o, string cls) {
    long c = Q(o + OBJ_CLASS);
    for (int depth = 0; c != 0 && depth < 32; depth++) { if (ObjName(c) == cls) return true; c = Q(c + 0x78); }
    return false;
  }
  public List<long> FindDerived(string baseCls) {
    var res = new List<long>();
    var ptrs = Read(goData, 8 * goNum); if (ptrs == null) return res;
    for (int i = 0; i < goNum; i++) {
      long o = BitConverter.ToInt64(ptrs, 8 * i); if (o == 0) continue;
      string cn = ClassName(o); if (cn == null || !cn.Contains("Controller")) continue;
      if (IsA(o, baseCls)) res.Add(o);
    }
    return res;
  }
  public List<string> ListControllers() {
    var res = new List<string>();
    var ptrs = Read(goData, 8 * goNum); if (ptrs == null) return res;
    for (int i = 0; i < goNum; i++) {
      long o = BitConverter.ToInt64(ptrs, 8 * i); if (o == 0) continue;
      string cn = ClassName(o); if (cn == null || !cn.Contains("PlayerController")) continue;
      res.Add(String.Format("{0} : {1}", ObjName(o), cn));
    }
    return res;
  }
  public int ObjCount { get { return goNum; } }
  public void ReloadObjects() {
    // goData may be reallocated when the array grows: rescan .data quickly for the same layout.
    long old = goData; goData = 0; Init(); if (goData == 0) goData = old;
  }

  // Locate a UProperty by owner class + property name, self-calibrating Outer/Offset field positions.
  public long FindProp(string owner, string prop, string propClass) {
    foreach (var p in FindObjects(propClass, prop)) {
      for (int oo = 0x38; oo <= 0x60; oo += 4) {
        if (OuterOff >= 0 && oo != OuterOff) continue;
        long outer = Q(p + oo);
        if (outer != 0 && ObjName(outer) == owner) { OuterOff = oo; return p; }
      }
    }
    return 0;
  }
  public int PropOffset(long p) { return I(p + PropOffsetOff); }
  public void Calibrate() {
    // X1 in TCMouseInterfacePlayerInput is known (from the native code) to live at +0x2E8.
    long x1 = FindProp("TCMouseInterfacePlayerInput", "X1", "IntProperty");
    if (x1 == 0) throw new Exception("Calibration property X1 not found");
    for (int f = 0x68; f <= 0xB0; f += 4) if (I(x1 + f) == 0x2E8) { PropOffsetOff = f; break; }
    if (PropOffsetOff < 0) throw new Exception("Could not calibrate UProperty::Offset");
    Log.Add(String.Format("Calibrated: Outer @+0x{0:X}, UProperty.Offset @+0x{1:X} (X1 -> 0x2E8)", OuterOff, PropOffsetOff));
  }
}
"@

$modeNames = @('Mouse','WiiRemote','X','JoyPadRight','GunPeripheral(arcade COM gun)','Guncon3','AutoPlay')
function MName($v) { if ($v -ge 0 -and $v -lt $modeNames.Count) { "$v ($($modeNames[$v]))" } else { "$v (?)" } }

# Log everything to %TEMP%\tc5_injector.log (useful when started minimized from a .bat).
$logFile = Join-Path $env:TEMP 'tc5_injector.log'
try { Start-Transcript -Path $logFile -Force | Out-Null } catch {}

function Find-Game { Get-Process | Where-Object { $_.ProcessName -like 'TimeCrisisGame*' } | Sort-Object StartTime -Descending | Select-Object -First 1 }

# Attach to the game, run the forcing loop, and re-attach if the process is replaced
# (the game may relaunch itself). Quit 1 s after the game we were attached to exits
# (15 s grace only while the game is still starting, in case its launcher relaunches it).
$seenGame = $false; $attached = $false; $goneSince = [DateTime]::Now
Write-Host @"
Time Crisis 5 - absolute input mode

Purpose: make the in-game crosshair follow the absolute pointer position 1:1 (lightgun,
touchscreen, remote desktop). By default the game aims with relative mouse movement, which
jumps far too much with absolute input. This script keeps the game's input mode set to
$(MName $Mode) in memory while the game runs (game files are not modified).
Keep this window open while playing; it closes by itself when the game exits.
Log: $logFile

"@
if ($ReadOnly) { Write-Host "Read-only: the input mode is only reported, not changed.`n" }
Write-Host "Waiting for TimeCrisisGame..."
while ($true) {
  $p = Find-Game
  if (-not $p) {
    $grace = 15; if ($attached) { $grace = 1 }
    if ($seenGame -and ([DateTime]::Now - $goneSince).TotalSeconds -ge $grace) { break }
    Start-Sleep -Milliseconds 250; continue
  }
  $seenGame = $true
  try {
    # Wait until the engine tables are ready.
    $t = $null
    while (-not $t -and -not $p.HasExited) {
      try {
        $base = $p.MainModule.BaseAddress.ToInt64()
        $c = New-Object TC5 -ArgumentList $p.Id, $base
        $c.Init(); $c.Calibrate()
        $prop = $c.FindProp("RailsShooterPlayerController", "InputPeripheral", "ByteProperty")
        if ($prop -ne 0) { $t = $c }
      } catch { $err = $_.Exception.Message }
      if (-not $t) { Start-Sleep -Seconds 2 }
    }
    if (-not $t) { $goneSince = [DateTime]::Now; continue }
    $attached = $true
    Write-Host ("Game pid {0}, module base 0x{1:X}" -f $p.Id, $base)
    $t.Log | ForEach-Object { Write-Host $_ }
    $off = $t.PropOffset($prop)
    Write-Host ("RailsShooterPlayerController.InputPeripheral at object offset 0x{0:X}" -f $off)
    if ($ReadOnly) { Write-Host "Read-only mode." } else { Write-Host "Forcing mode $(MName $Mode)." }

    $pcs = @(); $last = @{}; $nextScan = [DateTime]::MinValue
    while (-not $p.HasExited) {
      if ([DateTime]::Now -ge $nextScan -or $pcs.Count -eq 0) {
        try { $t.ReloadObjects() } catch {}
        $pcs = @($t.FindDerived("RailsShooterPlayerController") | Where-Object { $n = $t.ObjName($_); $n -and -not $n.StartsWith("Default__") })
        $nextScan = [DateTime]::Now.AddSeconds(5)
      }
      foreach ($pc in $pcs) {
        $b = $t.Read($pc + $off, 1)
        if ($null -eq $b) { $pcs = @(); break }
        $v = [int]$b[0]
        if (-not $last.ContainsKey($pc) -or $last[$pc] -ne $v) {
          Write-Host ("{0:HH:mm:ss} {1} (0x{2:X}): InputPeripheral = {3}" -f [DateTime]::Now, $t.ObjName($pc), $pc, (MName $v))
          $last[$pc] = $v
        }
        if (-not $ReadOnly -and $v -ne $Mode) {
          if ($t.WriteByte($pc + $off, [byte]$Mode)) { Write-Host ("{0:HH:mm:ss}   -> set to {1}" -f [DateTime]::Now, (MName $Mode)) }
          else { Write-Host "   write failed (run as administrator?)" }
        }
      }
      Start-Sleep -Milliseconds 200
    }
    Write-Host ("{0:HH:mm:ss} game process {1} exited" -f [DateTime]::Now, $p.Id)
  } catch {
    Write-Host ("Error: " + $_.Exception.Message)
    Start-Sleep -Seconds 2
  }
  $goneSince = [DateTime]::Now
}
Write-Host "Game exited, injector stopping."
try { Stop-Transcript | Out-Null } catch {}
exit 0
