# Time Crisis 5 - runtime key remapper (no file modification).
#
# Usage (in the VM, next to absolute_input.ps1; can be started before the game):
#   powershell -ExecutionPolicy Bypass -File keys.ps1
#   powershell -ExecutionPolicy Bypass -File keys.ps1 -LeftPedal A -RightPedal D -Credit D5
#
# While the game window is in the foreground, these keys are swallowed and replaced by the
# keys the game actually binds (TimeCrisisGame\Config\DefaultInput.ini). Parameter, default:
#
#   -Quit       Escape (+ Alt+F4) -> Ctrl+Q   quit (process killed if still alive 5 s later)
#   -LeftPedal  L                 -> T        left pedal (StartPedalL / OnRelease StopPedalL, held)
#   -RightPedal R                 -> Y        right pedal (StartPedalR / OnRelease StopPedalR, held)
#   -Weapon     W                 -> O        weapon (NextWeapon)
#   -Crosshair  S                 -> Shift+H  show/hide crosshair (ToggleCrosshair)
#   -Credit     C                 -> Shift+T  credit (DebugAddCredit); also stops C triggering Hide1P
#
# Keys are System.Windows.Forms.Keys names: A..Z, D0..D9 (digits), NumPad0..NumPad9, F1..F12,
# Escape, Space, Left, Up, ... Each key can only be used once.
# Pedal and weapon keys follow press and release (holding the left pedal key holds the left
# pedal). Crosshair, credit and quit keys fire once per press. Other windows are not affected. Keys injected by remote-desktop /
# streaming tools (Moonlight/Sunshine) are remapped too; only this script's own injected
# keys are ignored (tagged through dwExtraInfo).
# Waits for the game to start and exits ~1 s after the game quits. Stop with Ctrl+C.
# A log goes to %TEMP%\tc5_keys.log.
#
# How: a WH_KEYBOARD_LL hook (needs this thread to pump messages, done in the main loop);
# replacement keys are sent with keybd_event (VK + scan code, so both window messages and
# DirectInput see them) from a worker thread, with short delays so the game sees the
# modifier held while the key is pressed.
# If the game runs as administrator, run this script as administrator too (Windows blocks
# input injection into a more privileged process).
param(
  [string]$Quit = 'Escape',
  [string]$LeftPedal = 'L',
  [string]$RightPedal = 'R',
  [string]$Weapon = 'W',
  [string]$Crosshair = 'S',
  [string]$Credit = 'C')

Add-Type -AssemblyName System.Windows.Forms   # for the Keys enum (key name -> virtual-key code)
Add-Type @"
using System; using System.Collections.Generic; using System.Collections.Concurrent;
using System.Diagnostics; using System.Runtime.InteropServices; using System.Threading;
public static class TC5Keys {
  delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
  [StructLayout(LayoutKind.Sequential)] struct KBDLLHOOKSTRUCT { public uint vk, scan, flags, time; public UIntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public int x, y; }
  [DllImport("user32.dll", SetLastError=true)] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
  [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool PeekMessage(out MSG m, IntPtr hwnd, uint min, uint max, uint remove);
  [DllImport("user32.dll")] static extern bool TranslateMessage(ref MSG m);
  [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG m);
  [DllImport("user32.dll")] static extern uint MsgWaitForMultipleObjects(uint n, IntPtr[] h, bool all, uint ms, uint mask);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint type);
  [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string name);

  const int WH_KEYBOARD_LL = 13;
  const int WM_KEYDOWN = 0x100, WM_KEYUP = 0x101, WM_SYSKEYDOWN = 0x104, WM_SYSKEYUP = 0x105;
  const uint LLKHF_ALTDOWN = 0x20, KEYEVENTF_KEYUP = 2;
  const uint MARK = 0x54433521;   // dwExtraInfo tag of our own injected keys
  const int VK_SHIFT = 0x10, VK_CONTROL = 0x11, VK_MENU = 0x12, VK_ESCAPE = 0x1B, VK_F4 = 0x73;
  const int VK_LSHIFT = 0xA0, VK_RSHIFT = 0xA1, VK_LMENU = 0xA4, VK_RMENU = 0xA5;

  // Held keys: source VK -> target VK (press and release mirrored).
  static Dictionary<int,int> Hold = new Dictionary<int,int>();
  // One-shot keys: source VK -> (modifier VK, key VK).
  static Dictionary<int,int[]> Shot = new Dictionary<int,int[]>();
  static int quitVk = VK_ESCAPE;
  static Dictionary<int,string> names = new Dictionary<int,string>();

  // Source keys (virtual-key codes) of each action; call before Start.
  public static void Configure(int quit, int left, int right, int weapon, int crosshair, int credit) {
    Hold = new Dictionary<int,int> { { left, 'T' }, { right, 'Y' }, { weapon, 'O' } };
    Shot = new Dictionary<int,int[]> { { crosshair, new[]{ VK_SHIFT, 'H' } }, { credit, new[]{ VK_SHIFT, 'T' } } };
    quitVk = quit;
  }
  public static void SetName(int vk, string name) { names[vk] = name; }

  static HookProc proc = Hook;          // keep the delegate alive
  static IntPtr hook;
  static int gamePid;
  static HashSet<int> swallowed = new HashSet<int>();   // source keys whose release we must eat
  static BlockingCollection<Action> work = new BlockingCollection<Action>();
  public static ConcurrentQueue<string> Log = new ConcurrentQueue<string>();
  public static DateTime QuitRequested = DateTime.MinValue;

  public static void Start(int pid) {
    gamePid = pid;
    if (hook != IntPtr.Zero) return;
    var t = new Thread(() => { foreach (var a in work.GetConsumingEnumerable()) { try { a(); } catch {} } });
    t.IsBackground = true; t.Start();
    hook = SetWindowsHookEx(WH_KEYBOARD_LL, proc, GetModuleHandle("user32.dll"), 0);
    if (hook == IntPtr.Zero) throw new Exception("SetWindowsHookEx failed: " + Marshal.GetLastWin32Error());
  }
  public static void Stop() { if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; } }

  // Pump this thread's messages for up to ms (the LL hook is called from here).
  public static void Pump(int ms) {
    var end = DateTime.Now.AddMilliseconds(ms);
    do {
      MSG m;
      while (PeekMessage(out m, IntPtr.Zero, 0, 0, 1)) { TranslateMessage(ref m); DispatchMessage(ref m); }
      int left = (int)(end - DateTime.Now).TotalMilliseconds; if (left <= 0) break;
      MsgWaitForMultipleObjects(0, null, false, (uint)left, 0x04FF);   // QS_ALLINPUT
    } while (true);
  }

  static bool GameFocused() {
    uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid); return pid == (uint)gamePid;
  }
  static void Key(int vk, bool up) {
    keybd_event((byte)vk, (byte)MapVirtualKey((uint)vk, 0), up ? KEYEVENTF_KEYUP : 0, (UIntPtr)MARK);
  }
  static void Combo(int mod, int vk) {
    Key(mod, false); Thread.Sleep(40); Key(vk, false); Thread.Sleep(60); Key(vk, true); Thread.Sleep(40); Key(mod, true);
  }
  static string Name(int vk) {
    string n; if (names.TryGetValue(vk, out n)) return n;
    return vk == VK_ESCAPE ? "Escape" : vk == VK_F4 ? "F4" : ((char)vk).ToString();
  }

  static IntPtr Hook(int code, IntPtr wParam, IntPtr lParam) {
    if (code >= 0) {
      var k = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
      int msg = (int)wParam, vk = (int)k.vk;
      bool down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN, up = msg == WM_KEYUP || msg == WM_SYSKEYUP;
      if (k.extra != (UIntPtr)MARK && (down || up) && Handle(vk, down, (k.flags & LLKHF_ALTDOWN) != 0))
        return (IntPtr)1;   // swallow
    }
    return CallNextHookEx(hook, code, wParam, lParam);
  }

  // Returns true if the event must be swallowed.
  static bool Handle(int vk, bool down, bool alt) {
    bool isHold = Hold.ContainsKey(vk), isShot = Shot.ContainsKey(vk);
    bool isQuit = vk == quitVk || (vk == VK_F4 && (alt || swallowed.Contains(vk)));
    if (!isHold && !isShot && !isQuit) return false;
    if (!down) {
      // Release: eat it only if we ate the press (focus may have changed meanwhile).
      if (!swallowed.Remove(vk)) return false;
      if (isHold) { int t = Hold[vk]; work.Add(() => Key(t, true)); }
      return true;
    }
    bool repeat = swallowed.Contains(vk);
    if (!repeat && !GameFocused()) return false;
    swallowed.Add(vk);
    if (isHold) {
      int t = Hold[vk]; work.Add(() => Key(t, false));          // auto-repeat mirrored too
      if (!repeat) Log.Enqueue(String.Format("{0} -> {1}", Name(vk), Name(t)));
    } else if (isShot && !repeat) {
      int[] c = Shot[vk]; work.Add(() => Combo(c[0], c[1]));
      Log.Enqueue(String.Format("{0} -> Shift+{1}", Name(vk), Name(c[1])));
    } else if (isQuit && !repeat) {
      Log.Enqueue((vk == quitVk ? Name(vk) : "Alt+F4") + " -> Ctrl+Q (quit)");
      QuitRequested = DateTime.Now;
      work.Add(() => {
        // Release Alt first: Alt+Q is a debug binding (WeaponAddAmmo).
        Key(VK_LMENU, true); Key(VK_RMENU, true); Key(VK_MENU, true);
        Combo(VK_CONTROL, 'Q');
      });
    }
    return true;
  }
}
"@

$logFile = Join-Path $env:TEMP 'tc5_keys.log'
try { Start-Transcript -Path $logFile -Force | Out-Null } catch {}

function Find-Game { Get-Process | Where-Object { $_.ProcessName -like 'TimeCrisisGame*' } | Sort-Object StartTime -Descending | Select-Object -First 1 }
function Flush-Log { $m = $null; while ([TC5Keys]::Log.TryDequeue([ref]$m)) { Write-Host ("{0:HH:mm:ss} {1}" -f [DateTime]::Now, $m) } }

# Key names -> virtual-key codes.
$vks = @{}
foreach ($action in 'Quit', 'LeftPedal', 'RightPedal', 'Weapon', 'Crosshair', 'Credit') {
  $name = (Get-Variable -Name $action -ValueOnly).Trim()
  $vk = 0
  try { $vk = [int][System.Windows.Forms.Keys]$name } catch {}
  if ($vk -le 0 -or $vk -gt 0xFE) {
    Write-Host "Invalid key '$name' for -$action (use a System.Windows.Forms.Keys name: A, D1, F5, Escape, ...)."
    try { Stop-Transcript | Out-Null } catch {}
    exit 1
  }
  $vks[$action] = $vk
  [TC5Keys]::SetName($vk, $name)
}
if (@($vks.Values | Select-Object -Unique).Count -ne $vks.Count) {
  Write-Host "The same key is used for several actions: $(($vks.Keys | ForEach-Object { "$_=$((Get-Variable -Name $_ -ValueOnly))" }) -join ', ')"
  try { Stop-Transcript | Out-Null } catch {}
  exit 1
}
[TC5Keys]::Configure($vks.Quit, $vks.LeftPedal, $vks.RightPedal, $vks.Weapon, $vks.Crosshair, $vks.Credit)

$fmt = '  {0,-17}  {1,-14}  {2}'
Write-Host "Key mapping (active while the game window has focus):`n"
Write-Host ($fmt -f 'Press', 'Game receives', 'Action')
Write-Host ($fmt -f ('-' * 17), ('-' * 14), ('-' * 48))
Write-Host ($fmt -f "$Quit / Alt+F4", 'Ctrl+Q', 'quit (killed if still running 5 s later)')
Write-Host ($fmt -f $LeftPedal, 'T', "left pedal (held while $LeftPedal is held)")
Write-Host ($fmt -f $RightPedal, 'Y', "right pedal (held while $RightPedal is held)")
Write-Host ($fmt -f $Weapon, 'O', 'change weapon')
Write-Host ($fmt -f $Crosshair, 'Shift+H', 'show/hide crosshair')
Write-Host ($fmt -f $Credit, 'Shift+T', 'add credit')
Write-Host ''
Write-Host "Waiting for TimeCrisisGame..."
$seenGame = $false; $attached = $false; $goneSince = [DateTime]::Now
try {
  while ($true) {
    $p = Find-Game
    if (-not $p) {
      $grace = 15; if ($attached) { $grace = 1 }
      if ($seenGame -and ([DateTime]::Now - $goneSince).TotalSeconds -ge $grace) { break }
      [TC5Keys]::Pump(250); continue   # keep pumping: an unpumped LL hook lags all keyboard input
    }
    $seenGame = $true; $attached = $true
    [TC5Keys]::Start($p.Id)
    [TC5Keys]::QuitRequested = [DateTime]::MinValue
    Write-Host ("Game pid {0}: key mapping active." -f $p.Id)
    while (-not $p.HasExited) {
      [TC5Keys]::Pump(50)
      Flush-Log
      $q = [TC5Keys]::QuitRequested
      if ($q -ne [DateTime]::MinValue -and ([DateTime]::Now - $q).TotalSeconds -ge 5) {
        Write-Host ("{0:HH:mm:ss} game still running 5 s after quit request, killing it" -f [DateTime]::Now)
        try { $p.Kill() } catch {}
        [TC5Keys]::QuitRequested = [DateTime]::MinValue
      }
    }
    Write-Host ("{0:HH:mm:ss} game process {1} exited" -f [DateTime]::Now, $p.Id)
    $goneSince = [DateTime]::Now
  }
} finally {
  [TC5Keys]::Stop()
  Write-Host "Game exited, key remapper stopping."
  try { Stop-Transcript | Out-Null } catch {}
}
exit 0
