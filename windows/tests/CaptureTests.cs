using System.Diagnostics;
using ReadAloud;

namespace ReadAloud.Tests;

public class CapturePlanTests
{
    [Theory]
    [InlineData("Chrome_WidgetWin_1", "chrome")]       // Chrome
    [InlineData("Chrome_WidgetWin_1", "msedge")]       // Edge (incl. PDF viewer)
    [InlineData("Chrome_WidgetWin_1", "claude")]       // Claude desktop (Electron)
    [InlineData("Chrome_WidgetWin_1", "Code")]         // VS Code (Electron)
    [InlineData("Chrome_WidgetWin_0", "msedgewebview2")]
    [InlineData("MozillaWindowClass", "firefox")]
    [InlineData("OpusApp", "WINWORD")]
    [InlineData("rctrl_renwnd32", "OUTLOOK")]
    public void ChromiumElectronOfficeUseClipboardFirst(string cls, string proc)
    {
        var kind = SelectionCapture.Classify(cls, proc);
        Assert.Equal(SelectionCapture.AppKind.ClipboardFirst, kind);
        Assert.Equal("ctrl+c", SelectionCapture.Plan(kind)[0]);
        Assert.Contains("uia", SelectionCapture.Plan(kind)); // still tried last
    }

    [Theory]
    [InlineData("CASCADIA_HOSTING_WINDOW_CLASS", "WindowsTerminal")]
    [InlineData("ConsoleWindowClass", "conhost")]
    [InlineData("Chrome_WidgetWin_1", "Tabby")]          // Electron terminal: terminal rules win
    public void TerminalsNeverGetCtrlC(string cls, string proc)
    {
        var kind = SelectionCapture.Classify(cls, proc);
        Assert.Equal(SelectionCapture.AppKind.Terminal, kind);
        Assert.DoesNotContain("ctrl+c", SelectionCapture.Plan(kind)); // Ctrl+C would interrupt the shell
        Assert.Equal("uia", SelectionCapture.Plan(kind)[0]);
    }

    [Theory]
    [InlineData("Notepad", "Notepad")]
    [InlineData("CabinetWClass", "explorer")]
    [InlineData("ApplicationFrameWindow", "ApplicationFrameHost")]
    public void NativeAppsTryUiaThenClipboard(string cls, string proc)
    {
        var plan = SelectionCapture.Plan(SelectionCapture.Classify(cls, proc));
        Assert.Equal(new[] { "uia", "ctrl+c", "wm_copy", "ctrl+insert" }, plan);
    }

    [Fact]
    public void OwnProcessIsNotMoreElevated() =>
        Assert.False(SelectionCapture.IsMoreElevatedThanUs((uint)Environment.ProcessId));

    [Fact]
    public void SameUserShellIsNotMoreElevated()
    {
        // explorer.exe runs at the user's normal (medium) level, like an ordinary app window.
        var shell = Process.GetProcessesByName("explorer").FirstOrDefault();
        if (shell == null || Environment.IsPrivilegedProcess) return;
        Assert.False(SelectionCapture.IsMoreElevatedThanUs((uint)shell.Id));
    }

    [Fact]
    public void ReleaseModifiersReturnsQuicklyWhenNothingHeld()
    {
        var sw = Stopwatch.StartNew();
        Assert.True(SelectionCapture.ReleaseModifiers(TimeSpan.FromMilliseconds(500)));
        Assert.True(sw.ElapsedMilliseconds < 400);
    }
}
