// Windows tepsi uygulaması. Windows'un kendi C# derleyicisiyle derlenir (C# 5 sözdizimi).
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

static class Native
{
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MONITORINFOEX
    {
        public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAY_DEVICE
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public uint StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 1)]
    public struct PHYSICAL_MONITOR
    {
        public IntPtr Handle;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
    }
    public delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr data);

    [DllImport("user32.dll")]
    public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc cb, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool GetMonitorInfoW(IntPtr h, ref MONITORINFOEX mi);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool EnumDisplayDevicesW(string dev, uint i, ref DISPLAY_DEVICE dd, uint flags);
    [DllImport("dxva2.dll", SetLastError = true)]
    public static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr h, out uint n);
    [DllImport("dxva2.dll", SetLastError = true)]
    public static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr h, uint n, [Out] PHYSICAL_MONITOR[] a);
    [DllImport("dxva2.dll")]
    public static extern bool DestroyPhysicalMonitor(IntPtr h);
    [DllImport("dxva2.dll", SetLastError = true)]
    public static extern bool SetVCPFeature(IntPtr h, byte code, uint value);
    [DllImport("dxva2.dll", SetLastError = true)]
    public static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h, byte code, IntPtr type, out uint cur, out uint max);
}

class Mon
{
    const string Reg = @"HKEY_CURRENT_USER\Software\Wintomac\";
    public string Id;     // ör. MONITOR\GSM5C8B\{...}\0001
    public string Name;   // ör. Ekran 1 (GSM5C8B)
    public List<IntPtr> Handles = new List<IntPtr>();

    static string Key(string id) { return Reg + id.Replace('\\', '_'); }
    // Varsayılan: Windows = DisplayPort 1 (0x0F), Mac = HDMI 1 (0x11)
    public int GetInput(string target)
    {
        object v = Registry.GetValue(Key(Id), target, null);
        return v is int ? (int)v : (target == "windows" ? 0x0F : 0x11);
    }
    public void SetInput(string target, int code) { Registry.SetValue(Key(Id), target, code); }

    public static List<Mon> All()
    {
        var list = new List<Mon>();
        Native.MonitorEnumProc cb = delegate(IntPtr h, IntPtr hdc, ref Native.RECT r, IntPtr d)
        {
            var mi = new Native.MONITORINFOEX();
            mi.cbSize = Marshal.SizeOf(typeof(Native.MONITORINFOEX));
            Native.GetMonitorInfoW(h, ref mi);
            var dd = new Native.DISPLAY_DEVICE();
            dd.cb = Marshal.SizeOf(typeof(Native.DISPLAY_DEVICE));
            bool ok = Native.EnumDisplayDevicesW(mi.szDevice, 0, ref dd, 0);
            var m = new Mon();
            m.Id = ok && !string.IsNullOrEmpty(dd.DeviceID) ? dd.DeviceID : mi.szDevice;
            string[] parts = m.Id.Split('\\');
            m.Name = "Ekran " + (list.Count + 1) + " (" + (ok && parts.Length > 1 ? parts[1] : "?") + ")";
            uint n;
            if (Native.GetNumberOfPhysicalMonitorsFromHMONITOR(h, out n) && n > 0)
            {
                var a = new Native.PHYSICAL_MONITOR[n];
                if (Native.GetPhysicalMonitorsFromHMONITOR(h, n, a))
                    foreach (var p in a) m.Handles.Add(p.Handle);
            }
            list.Add(m);
            return true;
        };
        Native.EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, cb, IntPtr.Zero);
        GC.KeepAlive(cb);
        return list;
    }

    public static void Release(List<Mon> list)
    {
        foreach (var m in list) foreach (var h in m.Handles) Native.DestroyPhysicalMonitor(h);
    }

    // Hata yoksa null döner.
    public string SwitchTo(string target)
    {
        if (Handles.Count == 0) return Name + ": DDC/CI bağlantısı yok";
        string error = null;
        foreach (var h in Handles)
        {
            bool ok = false; int err = 0;
            for (int i = 0; i < 3 && !ok; i++)
            {
                ok = Native.SetVCPFeature(h, 0x60, (uint)GetInput(target));
                if (!ok) { err = Marshal.GetLastWin32Error(); Thread.Sleep(80); }
            }
            if (!ok) error = Name + ": " + new Win32Exception(err).Message;
        }
        return error;
    }
}

class TrayApp : ApplicationContext
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    static readonly int[] Codes = { 0x0F, 0x10, 0x11, 0x12, 0x1B };
    static readonly string[] Names = { "DisplayPort 1", "DisplayPort 2", "HDMI 1", "HDMI 2", "USB-C" };
    readonly NotifyIcon icon = new NotifyIcon();
    readonly ContextMenuStrip menu = new ContextMenuStrip();
    readonly MacLink link = new MacLink();

    public TrayApp()
    {
        icon.Icon = MakeIcon();
        icon.Text = "Ekran Geçişi";
        icon.ContextMenuStrip = menu;
        icon.Visible = true;
        menu.Opening += delegate(object s, CancelEventArgs e) { Fill(); e.Cancel = false; };
        // Sol tık da menüyü açsın
        icon.MouseUp += delegate(object s, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            typeof(NotifyIcon).GetMethod("ShowContextMenu",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic).Invoke(icon, null);
        };
    }

    static Icon MakeIcon()
    {
        using (var b = new Bitmap(32, 32))
        {
            using (var g = Graphics.FromImage(b))
            using (var pen = new Pen(Color.White, 3))
            {
                g.Clear(Color.Transparent);
                g.FillRectangle(Brushes.DodgerBlue, 3, 5, 26, 17);
                g.DrawRectangle(pen, 3, 5, 26, 17);
                g.DrawLine(pen, 16, 22, 16, 28);
                g.DrawLine(pen, 9, 28, 23, 28);
            }
            return Icon.FromHandle(b.GetHicon());
        }
    }

    void Fill()
    {
        menu.Items.Clear();
        menu.Items.Add("Mac'e geç", null, delegate { Go("mac"); });
        menu.Items.Add("Windows'a geç", null, delegate { Go("windows"); });
        menu.Items.Add(new ToolStripSeparator());
        var monitors = Mon.All();
        Mon.Release(monitors);
        foreach (var m in monitors)
        {
            var sub = new ToolStripMenuItem(m.Name);
            AddInputs(sub, m, "mac", "Mac'in bağlı olduğu giriş");
            AddInputs(sub, m, "windows", "Windows'un bağlı olduğu giriş");
            menu.Items.Add(sub);
        }
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Mac bağlantı bilgisi (" + (link.Connected ? "bağlı" : "bağlı değil") + ")", null, delegate
        {
            MessageBox.Show("Mac uygulamasında Klavye ve mouse > Windows'a bağla'ya bunları yaz:\n\nAdres:\n" + MacLink.Addresses()
                + "\n\nKod:\n" + link.PrettyCode + "\n\nBu kodu kimseyle paylaşma."
                + (link.Error == null ? "" : "\n\nHata: " + link.Error), "Ekran Geçişi");
        });
        var start = new ToolStripMenuItem("Açılışta başlat");
        using (var k = Registry.CurrentUser.OpenSubKey(RunKey)) start.Checked = k != null && k.GetValue("Wintomac") != null;
        start.Click += delegate
        {
            using (var k = Registry.CurrentUser.CreateSubKey(RunKey))
            {
                if (start.Checked) k.DeleteValue("Wintomac", false);
                else k.SetValue("Wintomac", "\"" + Application.ExecutablePath + "\"");
            }
        };
        menu.Items.Add(start);
        menu.Items.Add("Çıkış", null, delegate { icon.Visible = false; ExitThread(); });
    }

    static void AddInputs(ToolStripMenuItem parent, Mon m, string target, string title)
    {
        var sub = new ToolStripMenuItem(title);
        for (int i = 0; i < Codes.Length; i++)
        {
            int code = Codes[i];
            var it = new ToolStripMenuItem(Names[i]);
            it.Checked = m.GetInput(target) == code;
            it.Click += delegate { m.SetInput(target, code); };
            sub.DropDownItems.Add(it);
        }
        parent.DropDownItems.Add(sub);
    }

    void Go(string target)
    {
        var ui = SynchronizationContext.Current;
        ThreadPool.QueueUserWorkItem(delegate
        {
            // Mac bağlıysa ekranları o değiştirir; LG'nin özel komutunu yalnızca Mac gönderebiliyor.
            if (link.Request(target)) return;
            var errors = new List<string>();
            var monitors = Mon.All();
            foreach (var m in monitors) { string e = m.SwitchTo(target); if (e != null) errors.Add(e); }
            Mon.Release(monitors);
            if (errors.Count > 0)
                ui.Post(delegate { icon.ShowBalloonTip(5000, "Komut gönderilemedi", string.Join("\n", errors.ToArray()), ToolTipIcon.Warning); }, null);
        });
    }

    [STAThread]
    static void Main()
    {
        bool first;
        using (var mutex = new Mutex(true, "WintomacTray", out first))
        {
            if (!first) return;
            Application.EnableVisualStyles();
            SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
            Application.Run(new TrayApp());
        }
    }
}
