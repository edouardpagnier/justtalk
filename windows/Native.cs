using System.Diagnostics;
using System.Runtime.InteropServices;

namespace JustTalk;

/// <summary>
/// Écoute le clavier au niveau système (hook WH_KEYBOARD_LL).
/// Contrairement à RegisterHotKey, il voit aussi quand la touche est relâchée,
/// ce qui permet le « maintenir pour parler ».
/// </summary>
public sealed class KeyboardHook : IDisposable
{
    private const int WH_KEYBOARD_LL = 13;
    private const int WM_KEYDOWN = 0x0100, WM_KEYUP = 0x0101, WM_SYSKEYDOWN = 0x0104, WM_SYSKEYUP = 0x0105;

    private readonly LowLevelKeyboardProc _proc;   // gardé en champ : sinon le GC le libère
    private IntPtr _hook;
    private bool _active;
    private Action<Shortcut>? _capture;

    public Shortcut Shortcut { get; set; } = Shortcut.Default;
    public event Action? Pressed;
    public event Action? Released;

    public KeyboardHook()
    {
        _proc = Callback;
        using var module = Process.GetCurrentProcess().MainModule!;
        _hook = SetWindowsHookEx(WH_KEYBOARD_LL, _proc, GetModuleHandle(module.ModuleName), 0);
        if (_hook == IntPtr.Zero) Log.Write($"hook clavier impossible : {Marshal.GetLastWin32Error()}");
    }

    /// <summary>La prochaine combinaison tapée est capturée (et avalée) au lieu de déclencher la dictée.</summary>
    public void BeginCapture(Action<Shortcut> onCaptured) => _capture = onCaptured;
    public void CancelCapture() => _capture = null;

    private IntPtr Callback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int msg = (int)wParam;
            int vk = Marshal.ReadInt32(lParam);
            bool down = msg is WM_KEYDOWN or WM_SYSKEYDOWN;
            bool up = msg is WM_KEYUP or WM_SYSKEYUP;

            if (_capture != null && down && !IsModifier(vk))
            {
                var cb = _capture;
                _capture = null;
                cb(new Shortcut(vk, IsDown(Keys.ControlKey), IsDown(Keys.Menu), IsDown(Keys.ShiftKey),
                                IsDown(Keys.LWin) || IsDown(Keys.RWin)));
                return 1;
            }

            if (vk == Shortcut.Key)
            {
                if (down && (_active || ModifiersMatch()))
                {
                    if (!_active)
                    {
                        _active = true;
                        // Empêche Windows d'ouvrir le menu de la fenêtre quand Alt / Win sera relâché seul.
                        if (Shortcut.Alt || Shortcut.Win) Input.Tap(0xE8);
                        Pressed?.Invoke();
                    }
                    return 1; // on avale la touche (et ses répétitions)
                }
                if (up && _active)
                {
                    _active = false;
                    Released?.Invoke();
                    return 1;
                }
            }
        }
        return CallNextHookEx(_hook, nCode, wParam, lParam);
    }

    private bool ModifiersMatch() =>
        IsDown(Keys.ControlKey) == Shortcut.Ctrl &&
        IsDown(Keys.Menu) == Shortcut.Alt &&
        IsDown(Keys.ShiftKey) == Shortcut.Shift &&
        (IsDown(Keys.LWin) || IsDown(Keys.RWin)) == Shortcut.Win;

    public static bool IsDown(Keys k) => (GetAsyncKeyState((int)k) & 0x8000) != 0;

    private static bool IsModifier(int vk) => (Keys)vk is
        Keys.ControlKey or Keys.LControlKey or Keys.RControlKey or
        Keys.Menu or Keys.LMenu or Keys.RMenu or
        Keys.ShiftKey or Keys.LShiftKey or Keys.RShiftKey or
        Keys.LWin or Keys.RWin;

    public void Dispose()
    {
        if (_hook != IntPtr.Zero) UnhookWindowsHookEx(_hook);
        _hook = IntPtr.Zero;
    }

    private delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr hhk);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string lpModuleName);
}

/// <summary>Simulation de frappes clavier (SendInput).</summary>
public static class Input
{
    private const uint INPUT_KEYBOARD = 1, KEYEVENTF_KEYUP = 0x0002;

    public static void Tap(ushort vk) => Send((vk, false), (vk, true));

    /// <summary>Ctrl+V.</summary>
    public static void Paste() =>
        Send(((ushort)Keys.ControlKey, false), ((ushort)Keys.V, false),
             ((ushort)Keys.V, true), ((ushort)Keys.ControlKey, true));

    public static void Enter() => Tap((ushort)Keys.Return);

    private static void Send(params (ushort vk, bool up)[] keys)
    {
        var inputs = keys.Select(k => new INPUT
        {
            type = INPUT_KEYBOARD,
            u = new InputUnion { ki = new KEYBDINPUT { wVk = k.vk, dwFlags = k.up ? KEYEVENTF_KEYUP : 0 } },
        }).ToArray();
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT { public uint type; public InputUnion u; }

    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;   // présent pour donner la bonne taille à l'union
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
}
