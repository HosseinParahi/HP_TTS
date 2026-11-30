using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;

namespace ReadAloud;

/// <summary>Tray icons drawn at runtime: a speaker on a coloured tile, with sound waves while speaking.</summary>
public static class TrayIcons
{
    public enum State { Loading, Idle, Speaking, Error }

    private static readonly Dictionary<(State, int), Icon> Cache = new();

    public static Icon Get(State state, int size = 32)
    {
        lock (Cache)
        {
            if (!Cache.TryGetValue((state, size), out var icon))
            {
                using var bmp = Draw(state, size);
                IntPtr h = bmp.GetHicon();
                icon = (Icon)Icon.FromHandle(h).Clone();
                DestroyIcon(h);
                Cache[(state, size)] = icon;
            }
            return icon;
        }
    }

    public static Bitmap Draw(State state, int size)
    {
        var bmp = new Bitmap(size, size, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.Clear(Color.Transparent);
        float s = size / 32f;

        Color tile = state switch
        {
            State.Speaking => Color.FromArgb(255, 16, 124, 16),  // green
            State.Error => Color.FromArgb(255, 110, 110, 110),   // gray
            State.Loading => Color.FromArgb(255, 90, 120, 160),  // muted blue
            _ => Color.FromArgb(255, 0, 95, 184),                // blue
        };
        using (var path = RoundedRect(new RectangleF(1 * s, 1 * s, 30 * s, 30 * s), 7 * s))
        using (var b = new SolidBrush(tile))
            g.FillPath(b, path);

        // speaker: box + cone
        using var white = new SolidBrush(Color.White);
        g.FillRectangle(white, 6 * s, 12 * s, 5 * s, 8 * s);
        g.FillPolygon(white, new[]
        {
            new PointF(10 * s, 12 * s), new PointF(17 * s, 6.5f * s),
            new PointF(17 * s, 25.5f * s), new PointF(10 * s, 20 * s),
        });

        using var pen = new Pen(Color.White, Math.Max(1.5f, 2.2f * s)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
        if (state == State.Error)
        {
            using var red = new Pen(Color.FromArgb(255, 255, 90, 90), Math.Max(1.5f, 2.6f * s)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawLine(red, 20 * s, 11 * s, 27 * s, 21 * s);
            g.DrawLine(red, 27 * s, 11 * s, 20 * s, 21 * s);
        }
        else
        {
            g.DrawArc(pen, 13 * s, 11 * s, 9 * s, 10 * s, -50, 100);
            if (state != State.Loading)
                g.DrawArc(pen, 13 * s, 7 * s, 14 * s, 18 * s, -50, 100);
        }
        return bmp;
    }

    private static GraphicsPath RoundedRect(RectangleF r, float radius)
    {
        var p = new GraphicsPath();
        float d = radius * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    /// <summary>Writes a multi-size .ico (PNG entries) for the exe / shortcuts.</summary>
    public static void WriteIco(string path, State state = State.Idle)
    {
        int[] sizes = { 16, 24, 32, 48, 64, 256 };
        var pngs = sizes.Select(sz =>
        {
            using var bmp = Draw(state, sz);
            using var ms = new MemoryStream();
            bmp.Save(ms, System.Drawing.Imaging.ImageFormat.Png);
            return ms.ToArray();
        }).ToList();
        using var fs = File.Create(path);
        using var w = new BinaryWriter(fs);
        w.Write((short)0); w.Write((short)1); w.Write((short)sizes.Length);
        int offset = 6 + 16 * sizes.Length;
        for (int i = 0; i < sizes.Length; i++)
        {
            w.Write((byte)(sizes[i] >= 256 ? 0 : sizes[i])); w.Write((byte)(sizes[i] >= 256 ? 0 : sizes[i]));
            w.Write((byte)0); w.Write((byte)0); w.Write((short)1); w.Write((short)32);
            w.Write(pngs[i].Length); w.Write(offset);
            offset += pngs[i].Length;
        }
        foreach (var p in pngs) w.Write(p);
    }

    [DllImport("user32.dll")] private static extern bool DestroyIcon(IntPtr h);
}
