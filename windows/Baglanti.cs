// Mac'ten gelen klavye ve mouse olaylarını alır (şifreli TCP). Protokol: mac/Link.swift
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Microsoft.Win32;

static class Input
{
    [StructLayout(LayoutKind.Sequential)]
    struct MOUSEINPUT { public int dx, dy; public uint data, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)]
    struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Explicit)]
    struct UNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)]
    struct INPUT { public uint type; public UNION u; }
    [DllImport("user32.dll", SetLastError = true)]
    static extern uint SendInput(uint n, INPUT[] a, int size);

    static readonly HashSet<int> keys = new HashSet<int>();
    static readonly HashSet<int> buttons = new HashSet<int>();
    static readonly object gate = new object();

    static void Mouse(int dx, int dy, int data, uint flags)
    {
        var i = new INPUT();
        i.type = 0;
        i.u.mi.dx = dx; i.u.mi.dy = dy; i.u.mi.data = unchecked((uint)data); i.u.mi.flags = flags;
        SendInput(1, new INPUT[] { i }, Marshal.SizeOf(typeof(INPUT)));
    }
    public static void Key(int code, bool down)
    {
        lock (gate)
        {
            if (down) keys.Add(code); else keys.Remove(code);
            var i = new INPUT();
            i.type = 1;
            i.u.ki.scan = (ushort)(code & 0xFF);
            i.u.ki.flags = 8u | ((code & 0xFF00) == 0xE000 ? 1u : 0u) | (down ? 0u : 2u);
            SendInput(1, new INPUT[] { i }, Marshal.SizeOf(typeof(INPUT)));
        }
    }
    public static void Move(int dx, int dy) { Mouse(dx, dy, 0, 0x0001); }
    public static void Wheel(int v, int h)
    {
        if (v != 0) Mouse(0, 0, v, 0x0800);
        if (h != 0) Mouse(0, 0, h, 0x1000);
    }
    public static void Button(int b, bool down)
    {
        if (b > 4) return;
        lock (gate)
        {
            if (down) buttons.Add(b); else buttons.Remove(b);
            if (b == 0) Mouse(0, 0, 0, down ? 0x02u : 0x04u);
            else if (b == 1) Mouse(0, 0, 0, down ? 0x08u : 0x10u);
            else if (b == 2) Mouse(0, 0, 0, down ? 0x20u : 0x40u);
            else Mouse(0, 0, b - 2, down ? 0x80u : 0x100u);
        }
    }
    // Bağlantı koparsa hiçbir tuş basılı kalmasın.
    public static void AllUp()
    {
        lock (gate)
        {
            foreach (int k in new List<int>(keys)) Key(k, false);
            foreach (int b in new List<int>(buttons)) Button(b, false);
        }
    }
}

class MacLink
{
    public const int Port = 47800;
    const string Reg = @"HKEY_CURRENT_USER\Software\Wintomac";
    public readonly string Code;
    public volatile string Error;
    readonly object gate = new object();
    Session current;
    int pending;

    public MacLink()
    {
        string c = Registry.GetValue(Reg, "Code", null) as string;
        if (c == null || c.Length != 16)
        {
            const string abc = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
            var b = Session.Random(16);
            var sb = new StringBuilder();
            foreach (byte x in b) sb.Append(abc[x & 31]);
            c = sb.ToString();
            Registry.SetValue(Reg, "Code", c);
        }
        Code = c;
        var t = new Thread(Accept);
        t.IsBackground = true;
        t.Start();
    }

    public bool Connected { get { lock (gate) return current != null; } }
    public string PrettyCode { get { return Code.Substring(0, 4) + "-" + Code.Substring(4, 4) + "-" + Code.Substring(8, 4) + "-" + Code.Substring(12, 4); } }

    // Ağ geçidi olan bağdaştırıcıların IPv4 adresleri
    public static string Addresses()
    {
        var list = new List<string>();
        foreach (var n in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (n.OperationalStatus != OperationalStatus.Up) continue;
            var p = n.GetIPProperties();
            if (p.GatewayAddresses.Count == 0) continue;
            foreach (var u in p.UnicastAddresses)
                if (u.Address.AddressFamily == AddressFamily.InterNetwork) list.Add(u.Address + "  (" + n.Name + ")");
        }
        return list.Count == 0 ? "Ağ bağlantısı yok" : string.Join("\n", list.ToArray());
    }

    // Mac'ten geçiş ister. Bağlı değilse false.
    public bool Request(string target)
    {
        Session s;
        lock (gate) s = current;
        if (s == null) return false;
        try { s.Write(new byte[] { (byte)(target == "mac" ? 3 : 4) }); return true; }
        catch (Exception) { return false; }
    }

    void Accept()
    {
        TcpListener l;
        try { l = new TcpListener(IPAddress.Any, Port); l.Start(); }
        catch (SocketException e) { Error = e.Message; return; }
        while (true)
        {
            TcpClient c;
            try { c = l.AcceptTcpClient(); }
            catch (SocketException) { Thread.Sleep(200); continue; }
            if (Interlocked.Increment(ref pending) > 4) { Interlocked.Decrement(ref pending); c.Close(); continue; }
            var t = new Thread(delegate() { Serve(c); });
            t.IsBackground = true;
            t.Start();
        }
    }

    void Serve(TcpClient c)
    {
        Session s = null;
        bool waiting = true;
        try
        {
            c.NoDelay = true;
            c.ReceiveTimeout = 6000;
            c.SendTimeout = 3000;
            s = new Session(c, Code);
            s.Read();                       // kod yanlışsa burada hata verir
            Interlocked.Decrement(ref pending);
            waiting = false;
            Session old;
            lock (gate) { old = current; current = s; }
            if (old != null) old.Close();
            s.Write(new byte[] { 1 });
            while (true) Handle(s, s.Read());
        }
        catch (IOException) { }
        catch (SocketException) { }
        catch (CryptographicException) { }
        catch (ObjectDisposedException) { }
        finally
        {
            if (waiting) Interlocked.Decrement(ref pending);
            bool mine;
            lock (gate) { mine = s != null && current == s; if (mine) current = null; }
            if (mine) Input.AllUp();
            c.Close();
        }
    }

    static int S16(byte[] m, int i) { return (short)((m[i] << 8) | m[i + 1]); }

    static void Handle(Session s, byte[] m)
    {
        if (m.Length == 0) return;
        switch (m[0])
        {
            case 1: if (m.Length == 4) Input.Key((m[1] << 8) | m[2], m[3] != 0); break;
            case 2: if (m.Length == 5) Input.Move(S16(m, 1), S16(m, 3)); break;
            case 3: if (m.Length == 3) Input.Button(m[1], m[2] != 0); break;
            case 4: if (m.Length == 5) Input.Wheel(S16(m, 1), S16(m, 3)); break;
            case 5: Input.AllUp(); break;
            case 6: s.Write(new byte[] { 2 }); break;
        }
    }
}

class Session
{
    readonly TcpClient client;
    readonly NetworkStream net;
    readonly byte[] encIn, macIn, encOut, macOut;
    readonly object writeGate = new object();
    ulong ctrIn, ctrOut;

    public static byte[] Random(int n)
    {
        var b = new byte[n];
        using (var r = new RNGCryptoServiceProvider()) r.GetBytes(b);
        return b;
    }

    public Session(TcpClient c, string code)
    {
        client = c;
        net = c.GetStream();
        byte[] ns = Random(16);
        net.Write(ns, 0, 16);
        byte[] nc = Exact(16);
        byte[] k = Encoding.ASCII.GetBytes(code);
        encIn = Hmac(k, Encoding.ASCII.GetBytes("c2s-enc"), ns, nc);
        macIn = Hmac(k, Encoding.ASCII.GetBytes("c2s-mac"), ns, nc);
        encOut = Hmac(k, Encoding.ASCII.GetBytes("s2c-enc"), ns, nc);
        macOut = Hmac(k, Encoding.ASCII.GetBytes("s2c-mac"), ns, nc);
    }

    public void Close() { client.Close(); }

    static byte[] Join(params byte[][] parts)
    {
        var ms = new MemoryStream();
        foreach (var p in parts) ms.Write(p, 0, p.Length);
        return ms.ToArray();
    }
    static byte[] Hmac(byte[] key, params byte[][] parts)
    {
        using (var h = new HMACSHA256(key)) return h.ComputeHash(Join(parts));
    }
    static byte[] Counter(ulong v)
    {
        var b = new byte[8];
        for (int i = 7; i >= 0; i--) { b[i] = (byte)v; v >>= 8; }
        return b;
    }
    static byte[] Aes(bool encrypt, byte[] key, byte[] iv, byte[] d)
    {
        using (var a = new RijndaelManaged())
        {
            a.BlockSize = 128; a.KeySize = 256; a.Mode = CipherMode.CBC; a.Padding = PaddingMode.PKCS7;
            using (var t = encrypt ? a.CreateEncryptor(key, iv) : a.CreateDecryptor(key, iv))
                return t.TransformFinalBlock(d, 0, d.Length);
        }
    }
    byte[] Exact(int n)
    {
        var b = new byte[n];
        int got = 0;
        while (got < n)
        {
            int r = net.Read(b, got, n - got);
            if (r <= 0) throw new IOException("kapandi");
            got += r;
        }
        return b;
    }
    static byte[] Part(byte[] a, int from, int n) { var b = new byte[n]; Buffer.BlockCopy(a, from, b, 0, n); return b; }

    public byte[] Read()
    {
        byte[] h = Exact(2);
        int n = (h[0] << 8) | h[1];
        if (n < 48 || n > 512) throw new IOException("bozuk veri");
        byte[] f = Exact(n);
        byte[] body = Part(f, 0, n - 16);
        byte[] want = Hmac(macIn, Counter(ctrIn), body);
        int diff = 0;
        for (int i = 0; i < 16; i++) diff |= want[i] ^ f[n - 16 + i];
        if (diff != 0) throw new CryptographicException("dogrulama");
        ctrIn++;
        return Aes(false, encIn, Part(f, 0, 16), Part(f, 16, n - 32));
    }

    public void Write(byte[] m)
    {
        lock (writeGate)
        {
            byte[] iv = Random(16);
            byte[] body = Join(iv, Aes(true, encOut, iv, m));
            byte[] tag = Part(Hmac(macOut, Counter(ctrOut), body), 0, 16);
            ctrOut++;
            int n = body.Length + 16;
            byte[] o = Join(new byte[] { (byte)(n >> 8), (byte)n }, body, tag);
            net.Write(o, 0, o.Length);
        }
    }
}
