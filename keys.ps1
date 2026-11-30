# Time Crisis 5 - runtime key remapper (no file modification).
#
# Usage (in the VM, next to force_guncon.ps1; can be started before the game):
#   powershell -ExecutionPolicy Bypass -File keys.ps1
#
# While the game window is in the foreground, these keys are swallowed and replaced by the
# keys the game actually binds (TimeCrisisGame\Config\DefaultInput.ini):
#
#   Escape, Alt+F4 -> Ctrl+Q    quit (process killed if still alive 5 s later)
#   L              -> T         left pedal   (StartPedalL / OnRelease StopPedalL, held)
#   R              -> Y         right pedal  (StartPedalR / OnRelease StopPedalR, held)
#   W              -> O         weapon       (NextWeapon)
#   S              -> Shift+H   show/hide crosshair (ToggleCrosshair)
#   C              -> Shift+T   credit (DebugAddCredit); also stops C triggering Hide1P
#
# L/R/W follow press and release (holding L holds the left pedal). S, C and the quit keys
# fire once per press. Other windows are not affected. Keys injected by remote-desktop /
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
  static readonly Dictionary<int,int> Hold = new Dictionary<int,int> {
    { 'L', 'T' }, { 'R', 'Y' }, { 'W', 'O' } };
  // One-shot keys: source VK -> (modifier VK, key VK).
  static readonly Dictionary<int,int[]> Shot = new Dictionary<int,int[]> {
    { 'S', new[]{ VK_SHIFT, 'H' } }, { 'C', new[]{ VK_SHIFT, 'T' } } };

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
  static string Name(int vk) { return vk == VK_ESCAPE ? "Escape" : vk == VK_F4 ? "F4" : ((char)vk).ToString(); }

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
    bool isQuit = vk == VK_ESCAPE || (vk == VK_F4 && (alt || swallowed.Contains(vk)));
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
      Log.Enqueue((vk == VK_F4 ? "Alt+F4" : "Escape") + " -> Ctrl+Q (quit)");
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

Write-Host @"
Key mapping (active while the game window has focus):

  Press            Game receives   Action
  ---------------  --------------  ------------------------------------------------
  Escape / Alt+F4  Ctrl+Q          quit (killed if still running 5 s later)
  L                T               left pedal (held while L is held)
  R                Y               right pedal (held while R is held)
  W                O               change weapon
  S                Shift+H         show/hide crosshair
  C                Shift+T         add credit

"@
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
