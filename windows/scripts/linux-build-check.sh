#!/usr/bin/env bash
# Compile check of the Windows app from Linux (for example a cloud agent container), for arm64 or x64.
# It can't run the app or the tests: those need Windows. Release builds and installers are made on
# Windows with build-installer.ps1.
#
#   windows/scripts/linux-build-check.sh x64            # build app + tests for win-x64
#   windows/scripts/linux-build-check.sh arm64 publish  # also publish self-contained to windows/dist/publish-win-arm64
#
# Needs the .NET 8 SDK. Microsoft's Linux SDK ships the WindowsDesktop SDK files that
# EnableWindowsTargeting uses. Ubuntu's own dotnet-sdk-8.0 package doesn't, so this script adds a
# minimal stand-in that only adds the Microsoft.WindowsDesktop.App framework reference. That's
# enough here because the app has no XAML and no .resx files.
set -euo pipefail
arch="${1:-x64}"
mode="${2:-build}"
case "$arch" in arm64|x64) ;; *) echo "arch must be arm64 or x64" >&2; exit 2 ;; esac
rid="win-$arch"
here="$(cd "$(dirname "$0")/.." && pwd)"

sdkdir="$(dotnet --list-sdks | awk '/^8\./ {v=$1; p=$2} END {gsub(/[][]/, "", p); print p "/" v}')"
wd="$sdkdir/Sdks/Microsoft.NET.Sdk.WindowsDesktop"
if [ ! -e "$wd/targets/Microsoft.NET.Sdk.WindowsDesktop.targets" ]; then
  echo "== adding a WindowsDesktop SDK stand-in to $wd"
  mkdir -p "$wd/Sdk" "$wd/targets"
  echo '<Project><Import Project="Sdk.props" Sdk="Microsoft.NET.Sdk" /></Project>' > "$wd/Sdk/Sdk.props"
  echo '<Project><Import Project="Sdk.targets" Sdk="Microsoft.NET.Sdk" /></Project>' > "$wd/Sdk/Sdk.targets"
  echo '<Project />' > "$wd/targets/Microsoft.NET.Sdk.WindowsDesktop.props"
  cat > "$wd/targets/Microsoft.NET.Sdk.WindowsDesktop.targets" <<'EOF'
<Project>
  <!-- Stand-in written by HP_TTS windows/scripts/linux-build-check.sh -->
  <ItemGroup Condition="'$(UseWindowsForms)' == 'true' or '$(UseWPF)' == 'true'">
    <FrameworkReference Include="Microsoft.WindowsDesktop.App" IsImplicitlyDefined="true" />
  </ItemGroup>
  <ItemGroup Condition="'$(UseWindowsForms)' == 'true' and '$(ImplicitUsings)' == 'enable'">
    <Using Include="System.Drawing" />
    <Using Include="System.Windows.Forms" />
  </ItemGroup>
</Project>
EOF
fi

# A solution can't be built with -r; the test project references both app projects.
dotnet build "$here/tests/ReadAloud.Tests.csproj" -c Release -r "$rid" -p:EnableWindowsTargeting=true -warnaserror
if [ "$mode" = "publish" ]; then
  dotnet publish "$here/src/ReadAloud/ReadAloud.csproj" -c Release -r "$rid" --self-contained true \
    -p:EnableWindowsTargeting=true -p:DebugType=none -o "$here/dist/publish-$rid"
  file "$here/dist/publish-$rid/ReadAloud.exe" "$here/dist/publish-$rid/onnxruntime.dll" 2>/dev/null || true
fi
echo "OK: $rid $mode"
