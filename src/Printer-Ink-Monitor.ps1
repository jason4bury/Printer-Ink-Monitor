<#
.SYNOPSIS
    Printer Ink Monitor - See how much ink your printer has left, with a warning when it runs low.

.DESCRIPTION
    PowerShell/WPF tool for seeing how much ink your network printer has left, with a warning when it runs low.

    Asks each network printer you add for its cartridge levels, the standard way (IPP, as phones and
    Macs do, or SNMP for older printers), and shows a bar for each. Warns when a cartridge reaches your
    warning level or the printer says it's low, keeps recent levels to guess how long each one lasts,
    and can check quietly when Windows starts, opening only when ink is low.

.PARAMETER AtStartup
    Used by the "Check when Windows starts" shortcut: checks without a window, and only opens one
    when ink is low.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Printer Ink Monitor v<version>\" release folders, their zips and
                                        "Printer Ink Monitor.lnk", made by Build.cmd (no exe)
    Settings, printers and log: %APPDATA%\Printer Ink Monitor

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1
[CmdletBinding()]
param([switch]$AtStartup)

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Printer Ink Monitor v<version>".
$script:AppName     = 'Printer Ink Monitor'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for seeing how much ink your network printer has left, with a warning when it runs low'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Printer-Ink-Monitor'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Printer-Ink-Monitor'   # taskbar ID; the shortcut made by New-PrinterInkMonitorShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Printer Ink Monitor v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"") + @(if ($AtStartup) { '-AtStartup' }))
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own, so data kept there would be left behind by the next
       version). PIM_DATA_DIR overrides it (for tests). #>
    if ($env:PIM_DATA_DIR) { return $env:PIM_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.IO.Compression, System.IO.Compression.FileSystem

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look      = 'System'   # Light, Dark or System (the same as Windows)
        LastCheck = ''         # yyyy-MM-dd HH:mm
        WarnAt    = '15'       # warn when a cartridge is at or below this percentage
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows), used from the next start.
#  The colour is fixed: it's chosen when the app is built, not in Settings.
#  The light and dark shades are worked out from it. (PIM_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # deliberate: the Windows light/dark setting cannot be read, so the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#0A7FA8'   # Ink cyan, picked by Jason 2026-12-15
if ($env:PIM_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:PIM_PREVIEW_ACCENT }
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#121418' 0.45); Hover = (Get-Mix $script:AccentColour '#121418' 0.22); Band = (Get-Mix $script:AccentColour '#121418' 0.16) }
} else {
    @{ Accent = $script:AccentColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#868C99'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('PimDwm' -as [type])) { Add-Type -Namespace '' -Name 'PimDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][PimDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Printer-Ink-Monitor.ico'

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes (ClearBox has
# its own clear button), tick boxes, round choice buttons, drop-down lists, list rows, menus and the calendar.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="32"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="0,4,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
              <Button.Template><ControlTemplate TargetType="Button">
                <Border x:Name="C" Background="Transparent" CornerRadius="4"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
              </ControlTemplate></Button.Template>
            </Button>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="Text" Value=""><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsReadOnly" Value="True"><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Accent}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style x:Key="MiniList" TargetType="ListBox">
      <Setter Property="BorderThickness" Value="1"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="Background" Value="{Field}"/><Setter Property="Padding" Value="3"/>
      <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBox">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ScrollViewer Focusable="False" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
        </Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Printer-Ink-Monitor.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings, printers and log: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX


# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Printer Ink Monitor asks your printer how much ink (or toner) is left in each cartridge, shows it as bars, and warns you when one runs low, so you can buy more before it runs out in the middle of something.
## Adding your printer
Press Add printer... It lists the printers Windows already knows that are on your network, and Look on my network finds others (anything that answers on the printing port, 631). Pick one and press Add, or type the printer's network address (like 192.168.1.40 or a name such as MyPrinter.local) and press Add.
The printer needs to be on your network (Wi-Fi or a cable to the router). Printers plugged in with a USB cable can't be asked.
## How it asks
Most network printers answer the same standard question that phones and Macs use to print (IPP). Older ones are asked the other usual way (SNMP). Nothing is printed and no settings on the printer are changed.
- If a printer is asleep or switched off it can't answer: the app says so and shows the last levels it had.
- The app asks each time it opens. Check now (or F5) asks your printers again straight away.

=== The levels
## The levels
Each cartridge has a bar in its own colour and a percentage. Some printers only say "some left" or don't say at all for some cartridges; the app shows that instead of guessing.
- Low is when a cartridge is at or below your warning level (at the bottom of the window), or when the printer itself says it's low.
- How long it lasts: after a couple of weeks of checks, the app works out roughly how fast each cartridge goes down and says about how long is left. A new cartridge (the level going up) starts the count again.
- Find ink online searches the web for that printer's cartridge.
## Checking when Windows starts
Tick Check when Windows starts and the app checks quietly each time you sign in, and only opens its window when ink is low. It adds a shortcut to your Startup folder (no admin, nothing else changed); untick it to take it away.

=== More
## Look
Light, Dark or the same as Windows, at the bottom right. The new look is used the next time the app starts.
## Where your settings are kept
On this PC in %APPDATA%\Printer Ink Monitor: settings.json (the look and warning level), printers.json (your printers and their recent levels) and a log. About shows the full path. Nothing is sent anywhere except the question to your own printer.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region ASKING
# ---------------------------------------------------------------------------
#  Asking a printer: IPP (Get-Printer-Attributes, the marker-* attributes) and,
#  for older printers, SNMP (the standard Printer MIB supplies table).
# ---------------------------------------------------------------------------
if (-not ('InkMonitor.Ipp' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
namespace InkMonitor {
public static class Ipp {
    static void Attr(BinaryWriter w, byte tag, string name, byte[] value) {
        w.Write(tag);
        byte[] n = Encoding.ASCII.GetBytes(name ?? "");
        w.Write((byte)(n.Length >> 8)); w.Write((byte)n.Length); w.Write(n);
        w.Write((byte)(value.Length >> 8)); w.Write((byte)value.Length); w.Write(value);
    }
    // Asks the printer at uri (http://host:port/path) for these attributes. Returns name -> list of values (int or string).
    public static Dictionary<string, List<object>> GetAttributes(string url, string printerUri, string[] wanted, int timeoutMs) {
        var ms = new MemoryStream(); var w = new BinaryWriter(ms);
        w.Write((byte)2); w.Write((byte)0);            // IPP 2.0
        w.Write((byte)0); w.Write((byte)0x0B);         // Get-Printer-Attributes
        w.Write(new byte[] { 0, 0, 0, 1 });            // request id
        w.Write((byte)0x01);                            // operation attributes
        Attr(w, 0x47, "attributes-charset", Encoding.ASCII.GetBytes("utf-8"));
        Attr(w, 0x48, "attributes-natural-language", Encoding.ASCII.GetBytes("en"));
        Attr(w, 0x45, "printer-uri", Encoding.UTF8.GetBytes(printerUri));
        for (int i = 0; i < wanted.Length; i++) Attr(w, 0x44, i == 0 ? "requested-attributes" : "", Encoding.ASCII.GetBytes(wanted[i]));
        w.Write((byte)0x03);
        byte[] body = ms.ToArray();
        var req = (HttpWebRequest)WebRequest.Create(url);
        req.Method = "POST"; req.ContentType = "application/ipp"; req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs;
        req.ContentLength = body.Length; req.Proxy = null; req.KeepAlive = false;
        using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
        byte[] resp;
        using (var r = (HttpWebResponse)req.GetResponse()) using (var rs = r.GetResponseStream()) using (var buf = new MemoryStream()) { rs.CopyTo(buf); resp = buf.ToArray(); }
        return Parse(resp);
    }
    public static Dictionary<string, List<object>> Parse(byte[] d) {
        var result = new Dictionary<string, List<object>>(StringComparer.OrdinalIgnoreCase);
        if (d.Length < 8) throw new InvalidDataException("The printer's answer was too short.");
        int status = (d[2] << 8) | d[3];
        if (status >= 0x0400) throw new InvalidDataException("The printer said no (IPP status 0x" + status.ToString("X4") + ").");
        int p = 8; string last = null;
        while (p < d.Length) {
            byte tag = d[p++];
            if (tag == 0x03) break;
            if (tag < 0x10) { last = null; continue; }   // a new group
            if (p + 2 > d.Length) break;
            int nl = (d[p] << 8) | d[p + 1]; p += 2;
            string name = Encoding.UTF8.GetString(d, p, nl); p += nl;
            int vl = (d[p] << 8) | d[p + 1]; p += 2;
            if (p + vl > d.Length) break;
            object v;
            if ((tag == 0x21 || tag == 0x23) && vl == 4) v = (d[p] << 24) | (d[p + 1] << 16) | (d[p + 2] << 8) | d[p + 3];
            else if (tag == 0x22 && vl == 1) v = d[p] != 0 ? 1 : 0;
            else if (tag >= 0x40) v = Encoding.UTF8.GetString(d, p, vl);
            else v = null;
            p += vl;
            if (nl > 0) last = name;
            if (last == null || v == null) continue;
            List<object> list;
            if (!result.TryGetValue(last, out list)) { list = new List<object>(); result[last] = list; }
            list.Add(v);
        }
        return result;
    }
}

public static class Snmp {
    static byte[] Len(int n) {
        if (n < 128) return new[] { (byte)n };
        if (n < 256) return new byte[] { 0x81, (byte)n };
        return new byte[] { 0x82, (byte)(n >> 8), (byte)n };
    }
    static byte[] Tlv(byte tag, byte[] v) { var l = Len(v.Length); var o = new byte[1 + l.Length + v.Length]; o[0] = tag; Buffer.BlockCopy(l, 0, o, 1, l.Length); Buffer.BlockCopy(v, 0, o, 1 + l.Length, v.Length); return o; }
    static byte[] Cat(params byte[][] parts) { var ms = new MemoryStream(); foreach (var p in parts) ms.Write(p, 0, p.Length); return ms.ToArray(); }
    static byte[] Int(int v) { var b = new List<byte>(); do { b.Insert(0, (byte)(v & 0xFF)); v >>= 8; } while (v != 0 && v != -1); if ((b[0] & 0x80) != 0 && v == 0) b.Insert(0, 0); return Tlv(0x02, b.ToArray()); }
    public static byte[] OidBytes(string oid) {
        var parts = oid.Trim('.').Split('.'); var ms = new MemoryStream();
        ms.WriteByte((byte)(int.Parse(parts[0]) * 40 + int.Parse(parts[1])));
        for (int i = 2; i < parts.Length; i++) {
            uint n = uint.Parse(parts[i]); var tmp = new List<byte>(); tmp.Add((byte)(n & 0x7F)); n >>= 7;
            while (n > 0) { tmp.Insert(0, (byte)(0x80 | (n & 0x7F))); n >>= 7; }
            foreach (var t in tmp) ms.WriteByte(t);
        }
        return ms.ToArray();
    }
    public static string OidText(byte[] d, int p, int len) {
        var sb = new StringBuilder(); sb.Append(d[p] / 40).Append('.').Append(d[p] % 40);
        uint n = 0;
        for (int i = p + 1; i < p + len; i++) { n = (n << 7) | (uint)(d[i] & 0x7F); if ((d[i] & 0x80) == 0) { sb.Append('.').Append(n); n = 0; } }
        return sb.ToString();
    }
    public static byte[] Request(string community, int id, string oid, byte pduType) {
        var vb = Tlv(0x30, Tlv(0x30, Cat(Tlv(0x06, OidBytes(oid)), new byte[] { 0x05, 0x00 })));
        var pdu = Tlv(pduType, Cat(Int(id), Int(0), Int(0), vb));
        return Tlv(0x30, Cat(Int(0), Tlv(0x04, Encoding.ASCII.GetBytes(community)), pdu));
    }
    static void Skip(byte[] d, ref int p) { p++; int n = ReadLen(d, ref p); p += n; }
    static int ReadLen(byte[] d, ref int p) { int b = d[p++]; if (b < 128) return b; int n = 0; for (int i = 0; i < (b & 0x7F); i++) n = (n << 8) | d[p++]; return n; }
    // The one variable in a response: its OID and value (long, string or null).
    public static KeyValuePair<string, object> ParseResponse(byte[] d, out int errorStatus) {
        int p = 0; errorStatus = 0;
        if (d[p++] != 0x30) throw new InvalidDataException("Not an SNMP answer."); ReadLen(d, ref p);
        Skip(d, ref p);                    // version
        Skip(d, ref p);                    // community
        p++; ReadLen(d, ref p);                         // PDU
        Skip(d, ref p);                    // request id
        p++; int el = ReadLen(d, ref p); for (int i = 0; i < el; i++) errorStatus = (errorStatus << 8) | d[p++];
        Skip(d, ref p);                    // error index
        p++; ReadLen(d, ref p);                         // varbind list
        p++; ReadLen(d, ref p);                         // varbind
        p++; int ol = ReadLen(d, ref p); string oid = OidText(d, p, ol); p += ol;
        byte vt = d[p++]; int vl = ReadLen(d, ref p);
        object v = null;
        if (vt == 0x02 || vt == 0x41 || vt == 0x42 || vt == 0x43) { long n = (vt == 0x02 && vl > 0 && (d[p] & 0x80) != 0) ? -1 : 0; for (int i = 0; i < vl; i++) n = (n << 8) | d[p + i]; v = n; }
        else if (vt == 0x04) v = Encoding.UTF8.GetString(d, p, vl).TrimEnd('\0');
        else if (vt == 0x06) v = OidText(d, p, vl);
        return new KeyValuePair<string, object>(oid, v);
    }
    // Every value under prefix (GetNext walk), SNMP v1.
    public static List<KeyValuePair<string, object>> Walk(string host, int port, string community, string prefix, int timeoutMs, int max) {
        var result = new List<KeyValuePair<string, object>>();
        using (var udp = new UdpClient()) {
            udp.Client.ReceiveTimeout = timeoutMs;
            udp.Connect(host, port);
            string oid = prefix; int id = 1;
            while (result.Count < max) {
                var q = Request(community, id++, oid, 0xA1);
                udp.Send(q, q.Length);
                IPEndPoint from = null;
                byte[] a = udp.Receive(ref from);
                int err; var kv = ParseResponse(a, out err);
                if (err != 0 || !kv.Key.StartsWith(prefix + ".") || kv.Key == oid) break;
                result.Add(kv); oid = kv.Key;
            }
        }
        return result;
    }
}

public static class Net {
    // Which of these hosts accept a connection on port within timeoutMs (all tried at once).
    public static List<string> Answering(string[] hosts, int port, int timeoutMs) {
        var tries = new List<KeyValuePair<string, TcpClient>>(); var waits = new List<IAsyncResult>();
        foreach (var h in hosts) {
            var c = new TcpClient();
            try { waits.Add(c.BeginConnect(h, port, null, null)); tries.Add(new KeyValuePair<string, TcpClient>(h, c)); } catch { c.Close(); }
        }
        var until = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        var ok = new List<string>();
        for (int i = 0; i < tries.Count; i++) {
            int left = (int)Math.Max(0, (until - DateTime.UtcNow).TotalMilliseconds);
            try { if (waits[i].AsyncWaitHandle.WaitOne(left) && tries[i].Value.Connected) ok.Add(tries[i].Key); } catch { /* deliberate: a printer that does not answer is left out */ }
        }
        foreach (var t in tries) { try { t.Value.Close(); } catch { /* best effort: closing a test connection */ } }
        return ok;
    }
}
}
'@
}

$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:UK = [Globalization.CultureInfo]::GetCultureInfo('en-GB')
$script:IppPaths = @('/ipp/print', '/ipp/printer', '/ipp', '/printer', '/')
$script:Wanted = [string[]]@('marker-names', 'marker-colors', 'marker-levels', 'marker-low-levels', 'marker-high-levels', 'marker-types',
    'printer-make-and-model', 'printer-name', 'printer-info', 'printer-state', 'printer-state-reasons', 'printer-more-info')
$script:SnmpColours = @{ black = '#202020'; cyan = '#00A8E0'; magenta = '#D6007E'; yellow = '#F2D600'; red = '#D02020'; green = '#209040'; blue = '#2050D0'; gray = '#808080'; grey = '#808080' }

function Split-Address([string]$Address, [int]$DefaultPort) {
    <# "192.168.1.40", "printer.local", "127.0.0.1:6310" or "[::1]:631" -> host and port. #>
    $a = $Address.Trim()
    if ($a -match '^\[(.+)\](?::(\d+))?$') { return @{ Host = $Matches[1]; Port = $(if ($Matches[2]) { [int]$Matches[2] } else { $DefaultPort }) } }
    if ($a -match '^([^:]+):(\d+)$') { return @{ Host = $Matches[1]; Port = [int]$Matches[2] } }
    return @{ Host = $a; Port = $DefaultPort }
}

function Get-HexColour([string]$Text) {
    <# IPP colours are "#RRGGBB" (or several for multi-colour cartridges); otherwise a colour name. #>
    $hex = @([regex]::Matches($Text, '#[0-9A-Fa-f]{6}') | ForEach-Object { $_.Value.ToUpperInvariant() })
    if ($hex.Count) { return ($hex -join '') }
    foreach ($k in $script:SnmpColours.Keys) { if ($Text -match "\b$k\b") { return $script:SnmpColours[$k] } }
    return ''
}

function Get-IppInk([string]$Address) {
    $a = Split-Address $Address 631
    $hostPart = if ($a.Host -match ':') { "[$($a.Host)]" } else { $a.Host }
    $errors = @()
    foreach ($path in $script:IppPaths) {
        $url = "http://${hostPart}:$($a.Port)$path"
        try {
            $r = [InkMonitor.Ipp]::GetAttributes($url, "ipp://${hostPart}:$($a.Port)$path", $script:Wanted, 6000)
        } catch {
            $ex = if ($_.Exception.InnerException) { $_.Exception.InnerException } else { $_.Exception }
            $errors += $ex.Message
            # Nothing listening, or no answer at all: the other paths won't do better.
            if ($ex -is [Net.WebException] -and $ex.Status -in 'ConnectFailure', 'Timeout', 'NameResolutionFailure') { break }
            continue
        }
        if (-not $r.ContainsKey('printer-make-and-model') -and -not $r.ContainsKey('marker-names') -and -not $r.ContainsKey('printer-state')) { continue }
        $names = @($r['marker-names']); $levels = @($r['marker-levels']); $colours = @($r['marker-colors']); $lows = @($r['marker-low-levels']); $types = @($r['marker-types'])
        $supplies = for ($i = 0; $i -lt $names.Count; $i++) {
            [pscustomobject]@{
                Name = [string]$names[$i]
                Colour = $(if ($i -lt $colours.Count) { Get-HexColour ([string]$colours[$i]) } else { Get-HexColour ([string]$names[$i]) })
                Level = $(if ($i -lt $levels.Count) { [int]$levels[$i] } else { -2 })
                Low = $(if ($i -lt $lows.Count) { [int]$lows[$i] } else { -1 })
                Type = $(if ($i -lt $types.Count) { [string]$types[$i] } else { '' })
            }
        }
        $model = [string]@($r['printer-make-and-model'])[0]
        if (-not $model) { $model = [string]@($r['printer-info'])[0] }
        return [pscustomobject]@{ Model = $model; Supplies = @($supplies); Reasons = @($r['printer-state-reasons'] | ForEach-Object { [string]$_ }); Web = [string]@($r['printer-more-info'])[0]; How = 'IPP' }
    }
    throw ("IPP: " + (@($errors | Select-Object -First 1) -join ''))
}

function Get-SnmpInk([string]$Address) {
    $a = Split-Address $Address 161
    $port = if ($env:PIM_SNMP_PORT) { [int]$env:PIM_SNMP_PORT } else { 161 }   # SNMP is always port 161 (tests use another)
    $table = [InkMonitor.Snmp]::Walk($a.Host, $port, 'public', '1.3.6.1.2.1.43.11.1.1', 3000, 400)
    if (-not $table.Count) { throw 'SNMP: no supplies listed' }
    $rows = @{}
    foreach ($kv in $table) {
        if ($kv.Key -notmatch '^1\.3\.6\.1\.2\.1\.43\.11\.1\.1\.(\d+)\.\d+\.(\d+)$') { continue }
        $col = [int]$Matches[1]; $idx = [int]$Matches[2]
        if (-not $rows.ContainsKey($idx)) { $rows[$idx] = @{} }
        $rows[$idx][$col] = $kv.Value
    }
    $supplies = foreach ($idx in ($rows.Keys | Sort-Object)) {
        $r = $rows[$idx]
        $max = [long]$r[8]; $lvl = [long]$r[9]
        $level = if ($lvl -lt 0) { [int]$lvl } elseif ($max -gt 0) { [int][Math]::Round(100.0 * $lvl / $max) } else { -2 }
        $name = [string]$r[6]
        [pscustomobject]@{ Name = $name; Colour = (Get-HexColour $name); Level = [Math]::Min(100, $level); Low = -1; Type = '' }
    }
    $model = ''
    try { $sys = [InkMonitor.Snmp]::Walk($a.Host, $port, 'public', '1.3.6.1.2.1.25.3.2.1.3', 3000, 1); if ($sys.Count) { $model = [string]$sys[0].Value } } catch { Write-Verbose 'no model' }
    return [pscustomobject]@{ Model = $model; Supplies = @($supplies); Reasons = @(); Web = ''; How = 'SNMP' }
}

function Get-PrinterInk([string]$Address) {
    <# The printer's model and supplies, asked by IPP first and SNMP if that doesn't list any. #>
    $ipp = $null; $why = ''
    try { $ipp = Get-IppInk $Address } catch { $why = $_.Exception.Message }
    if ($ipp -and @($ipp.Supplies).Count) { return $ipp }
    try { $snmp = Get-SnmpInk $Address; if ($ipp -and -not $snmp.Model) { $snmp.Model = $ipp.Model }; return $snmp }
    catch { if ($ipp) { return $ipp }; throw "No answer from the printer ($($why -replace '^IPP: ', ''))." }
}
#endregion ASKING

#region PRINTERS
# ---------------------------------------------------------------------------
#  Your printers (printers.json): address, name, and the recent levels, which give the
#  "about how long is left" guess.
# ---------------------------------------------------------------------------
$script:PrintersPath = Join-Path $script:DataDir 'printers.json'
$script:MaxHistory = 120

function Get-SavedPrinter {
    if (-not (Test-Path -LiteralPath $script:PrintersPath)) { return @() }
    try {
        $all = @(Get-Content -LiteralPath $script:PrintersPath -Raw -Encoding UTF8 | ConvertFrom-Json)   # PS 5.1 passes a JSON array as one item
        return @($all | ForEach-Object { $_ } | Where-Object { $_.Address } | ForEach-Object {
                if (-not $_.PSObject.Properties['History']) { $_ | Add-Member History @() }
                $_.History = @($_.History)
                $_
            })
    } catch { Write-AppLog "printers.json couldn't be read: $($_.Exception.Message)"; return @() }
}
function Save-Printer([object[]]$List) { ConvertTo-Json -InputObject @($List) -Depth 6 | Set-Content -LiteralPath $script:PrintersPath -Encoding UTF8 }

function Get-WindowsNetworkPrinter {
    <# Printers set up in Windows whose port is a network address (Standard TCP/IP ports). #>
    $out = @()
    try {
        $ports = @{}; foreach ($p in @(Get-PrinterPort -ErrorAction Stop)) { if ($p.PrinterHostAddress) { $ports[$p.Name] = $p.PrinterHostAddress } }
        foreach ($pr in @(Get-Printer -ErrorAction Stop)) {
            $addr = $ports[$pr.PortName]
            if (-not $addr -and $pr.PortName -match '^(?:IP_)?(\d{1,3}(?:\.\d{1,3}){3})') { $addr = $Matches[1] }
            if ($addr) { $out += [pscustomobject]@{ Name = $pr.Name; Address = $addr; From = 'Set up in Windows' } }
        }
    } catch { Write-AppLog "Couldn't list Windows printers: $($_.Exception.Message)" }
    return $out
}

function Find-NetworkPrinter {
    <# Everything on this PC's local networks (up to /24 each) that accepts a connection on the printing port. #>
    $hosts = @(if ($env:PIM_SCAN_HOSTS) { @($env:PIM_SCAN_HOSTS -split ',') } else {
        $list = @()
        foreach ($ip in @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' -and $_.PrefixLength -ge 16 })) {
            $parts = $ip.IPAddress.Split('.')
            foreach ($n in 1..254) { $h = "$($parts[0]).$($parts[1]).$($parts[2]).$n"; if ($h -ne $ip.IPAddress) { $list += $h } }
        }
        @($list | Select-Object -Unique)
    })
    $port = if ($env:PIM_SCAN_PORT) { [int]$env:PIM_SCAN_PORT } else { 631 }
    $found = @()
    for ($i = 0; $i -lt $hosts.Count; $i += 128) {
        $batch = [string[]]@($hosts[$i..([Math]::Min($hosts.Count, $i + 128) - 1)])
        foreach ($h in [InkMonitor.Net]::Answering($batch, $port, 700)) {
            $addr = if ($port -ne 631) { "${h}:$port" } else { $h }
            $name = $h
            try { $info = Get-IppInk $addr; if ($info.Model) { $name = $info.Model } } catch { Write-Verbose 'no IPP' }
            $found += [pscustomobject]@{ Name = $name; Address = $addr; From = 'Found on the network' }
        }
    }
    return $found
}

function Add-SavedPrinter([string]$Address, [string]$Name) {
    $Address = $Address.Trim()
    if (-not $Address) { return $false }
    $list = @(Get-SavedPrinter)
    if (@($list | Where-Object { $_.Address -eq $Address }).Count) { [void](Show-AppMessage "$Address is already on your list."); return $false }
    $info = $null
    try { $info = Get-PrinterInk $Address } catch {
        if (-not (Show-AppMessage "Couldn't reach a printer at $Address just now.`n`n$($_.Exception.Message)`n`nAdd it anyway? (It may be asleep or switched off.)" -YesText 'Add it anyway' -NoText 'Cancel')) { return $false }
    }
    $label = if ($info -and $info.Model) { $info.Model } elseif ($Name) { $Name } else { $Address }
    $list += [pscustomobject]@{ Name = $label; Address = $Address; Added = (Get-Date).ToString('yyyy-MM-dd', $script:Inv); History = @() }
    Save-Printer $list
    Write-AppLog "Added printer $label ($Address)"
    return $true
}

function Add-LevelReading($Printer, $Info) {
    $levels = [ordered]@{}
    foreach ($s in $Info.Supplies) { $levels[$s.Name] = $s.Level }
    $entry = [pscustomobject]@{ When = (Get-Date).ToString('yyyy-MM-dd HH:mm', $script:Inv); Levels = [pscustomobject]$levels }
    $h = @($Printer.History) + $entry
    if ($h.Count -gt $script:MaxHistory) { $h = $h[($h.Count - $script:MaxHistory)..($h.Count - 1)] }
    $Printer.History = $h
}

function Get-DaysLeft($Printer, [string]$Supply, [int]$Level) {
    <# Roughly how many days this cartridge lasts at the usual rate: from the readings since it was last
       refilled (a rise of 10 or more points), when they span at least a week and it went down. #>
    if ($Level -le 0) { return $null }
    $points = @()
    foreach ($e in @($Printer.History)) {
        $v = $e.Levels.PSObject.Properties[$Supply]; if (-not $v -or [int]$v.Value -lt 0) { continue }
        $d = [datetime]::MinValue
        if (-not [datetime]::TryParseExact([string]$e.When, 'yyyy-MM-dd HH:mm', $script:Inv, 'None', [ref]$d)) { continue }
        if ($points.Count -and [int]$v.Value -ge $points[-1].L + 10) { $points = @() }   # new cartridge
        $points += [pscustomobject]@{ D = $d; L = [int]$v.Value }
    }
    if ($points.Count -lt 2) { return $null }
    $span = ($points[-1].D - $points[0].D).TotalDays
    $used = $points[0].L - $points[-1].L
    if ($span -lt 7 -or $used -le 0) { return $null }
    return [int][Math]::Round($Level / ($used / $span))
}

function Format-DaysLeft([int]$Days) {
    if ($Days -lt 7) { return 'about a few days left' }
    if ($Days -lt 60) { $w = [int][Math]::Round($Days / 7.0); return "about $w week$(if ($w -ne 1) { 's' }) left" }
    $m = [int][Math]::Round($Days / 30.4); return "about $m months left"
}

function Test-SupplyLow($Supply, $Info) {
    if ($Supply.Level -ge 0 -and $Supply.Level -le [int]$script:Settings.WarnAt) { return $true }
    if ($Supply.Level -ge 0 -and $Supply.Low -gt 0 -and $Supply.Level -le $Supply.Low) { return $true }
    return $false
}

function Update-Check {
    <# Asks every saved printer. Returns one result per printer: Printer, Info (or $null), Problem, Low (supply names). #>
    $list = @(Get-SavedPrinter)
    $results = foreach ($p in $list) {
        $r = [pscustomobject]@{ Printer = $p; Info = $null; Problem = ''; Low = @() }
        try {
            $r.Info = Get-PrinterInk $p.Address
            if ($r.Info.Model -and $p.Name -eq $p.Address) { $p.Name = $r.Info.Model }
            Add-LevelReading $p $r.Info
            $r.Low = @($r.Info.Supplies | Where-Object { Test-SupplyLow $_ $r.Info } | ForEach-Object Name)
        } catch { $r.Problem = $_.Exception.Message; Write-AppLog "Couldn't ask $($p.Name) ($($p.Address)): $($r.Problem)" }
        $r
    }
    Save-Printer $list
    $script:Settings.LastCheck = (Get-Date).ToString('yyyy-MM-dd HH:mm', $script:Inv)
    Save-AppSetting
    return , @($results)
}
#endregion PRINTERS

#region STARTUP
# ---------------------------------------------------------------------------
#  Check when Windows starts: a shortcut in the Startup folder runs the app with -AtStartup. It checks
#  quietly and only opens its window when ink is low. No admin, nothing else changed.
# ---------------------------------------------------------------------------
function Get-StartupLink {
    $dir = if ($env:PIM_STARTUP_DIR) { $env:PIM_STARTUP_DIR } else { [Environment]::GetFolderPath('Startup') }
    return (Join-Path $dir "$script:AppName (check at start).lnk")
}
function Test-CheckAtStart { return (Test-Path -LiteralPath (Get-StartupLink)) }
function Set-CheckAtStart([bool]$On) {
    $link = Get-StartupLink
    if (-not $On) { if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force }; return }
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $sh = New-Object -ComObject WScript.Shell
    $lnk = $sh.CreateShortcut($link)
    if ([Environment]::OSVersion.Version.Build -ge 22000 -and (Test-Path -LiteralPath $conhost)) {
        $lnk.TargetPath = $conhost
        $lnk.Arguments = "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -STA -File `"$PSCommandPath`" -AtStartup"
    } else {
        $lnk.TargetPath = $ps
        $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$PSCommandPath`" -AtStartup"
        $lnk.WindowStyle = 7
    }
    $lnk.WorkingDirectory = $script:ProgramDir
    $ico = Join-Path $script:AssetsDir 'Printer-Ink-Monitor.ico'
    if (Test-Path -LiteralPath $ico) { $lnk.IconLocation = "$ico,0" }
    $lnk.Description = 'Checks your printer''s ink when Windows starts'
    $lnk.Save()
}
#endregion STARTUP

#region WINDOW
# ---------------------------------------------------------------------------
#  The main window: one card for each printer, with a bar for each cartridge.
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="960" Height="720" MinWidth="780" MinHeight="500" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Background="{Page}">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="22,16">
      <DockPanel>
        <Image x:Name="Logo" Width="44" Height="44" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnCheck" Style="{StaticResource Accent}" Content="Check now" MinWidth="110"/>
          <Button x:Name="BtnAdd" Content="Add printer..."/>
          <Button x:Name="BtnHelp" Content="Help" MinWidth="70"/>
          <Button x:Name="BtnAbout" Content="About" MinWidth="70" Margin="0"/>
        </StackPanel>
        <StackPanel VerticalAlignment="Center">
          <TextBlock x:Name="TxtSummary" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap"/>
          <TextBlock x:Name="TxtChecked" Foreground="{Soft}" Margin="0,2,0,0" TextWrapping="Wrap"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="22,10">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Look" VerticalAlignment="Center" Foreground="{Soft}" Margin="0,0,8,0"/>
          <ComboBox x:Name="CmbLook" Width="190">
            <ComboBoxItem Content="Light"/>
            <ComboBoxItem Content="Dark"/>
            <ComboBoxItem Content="The same as Windows"/>
          </ComboBox>
        </StackPanel>
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Warn me at" VerticalAlignment="Center" Foreground="{Soft}" Margin="0,0,8,0"/>
          <ComboBox x:Name="CmbWarn" Width="90">
            <ComboBoxItem Content="10%"/>
            <ComboBoxItem Content="15%"/>
            <ComboBoxItem Content="20%"/>
            <ComboBoxItem Content="25%"/>
            <ComboBoxItem Content="30%"/>
          </ComboBox>
          <CheckBox x:Name="ChkStartup" VerticalAlignment="Center" Margin="20,0,0,0" Content="Check when Windows starts (only opens if ink is low)"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="22,16,22,8">
      <StackPanel>
        <StackPanel x:Name="CardList"/>
        <TextBlock x:Name="TxtFooter" Foreground="{Soft}" TextWrapping="Wrap" Margin="2,6,2,10" FontSize="12.5"/>
      </StackPanel>
    </ScrollViewer>
  </DockPanel>
</Window>
'@

function Add-Line([Windows.Controls.Panel]$Panel, [string]$Text, [string]$Tone = 'Ink', [double]$Size = 14, [string]$Weight = 'Normal', [string]$Margin = '0,3,0,0') {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $Text; $t.Foreground = Get-Brush $Tone; $t.FontSize = $Size; $t.FontWeight = $Weight; $t.Margin = $Margin; $t.TextWrapping = 'Wrap'
    [void]$Panel.Children.Add($t)
    return $t
}

function New-Button([string]$Text, [scriptblock]$Click, $Tag, [switch]$Accent) {
    $b = New-Object Windows.Controls.Button
    $b.Content = $Text; $b.Tag = $Tag
    if ($Accent) { $b.Style = $script:Window.FindResource('Accent') }
    $b.Add_Click($Click)
    return $b
}

function Get-SupplyBrush([string]$Colours) {
    <# One colour, or a striped bar for a cartridge with several (like a tri-colour one). Near-black is shown
       as dark grey in the Dark look so it can be seen. #>
    $list = @([regex]::Matches("$Colours", '#[0-9A-Fa-f]{6}') | ForEach-Object Value)
    if (-not $list.Count) { return Get-Brush 'Soft' }
    $dark = ([Windows.Media.Color]$script:BrushConv.ConvertFromString($script:Palette['Page']).Color).R -lt 100
    $cols = foreach ($h in $list) {
        $c = [Windows.Media.Color][Windows.Media.ColorConverter]::ConvertFromString($h)
        if ($dark -and ($c.R + $c.G + $c.B) -lt 120) { $c = [Windows.Media.Color]::FromRgb(0x6A, 0x70, 0x7C) }
        $c
    }
    if ($cols.Count -eq 1) { return New-Object Windows.Media.SolidColorBrush $cols[0] }
    $g = New-Object Windows.Media.LinearGradientBrush; $g.StartPoint = '0,0'; $g.EndPoint = '1,0'
    for ($i = 0; $i -lt $cols.Count; $i++) {
        $g.GradientStops.Add((New-Object Windows.Media.GradientStop $cols[$i], ($i / $cols.Count)))
        $g.GradientStops.Add((New-Object Windows.Media.GradientStop $cols[$i], (($i + 1) / $cols.Count)))
    }
    return $g
}

function New-SupplyRow($Supply, $Printer, $Info) {
    $grid = New-Object Windows.Controls.Grid
    $grid.Margin = '0,10,0,0'
    foreach ($w in '230', '*', '220') { $c = New-Object Windows.Controls.ColumnDefinition; $c.Width = $w; [void]$grid.ColumnDefinitions.Add($c) }
    $name = New-Object Windows.Controls.StackPanel; $name.Orientation = 'Horizontal'; $name.VerticalAlignment = 'Center'
    $dot = New-Object Windows.Shapes.Ellipse; $dot.Width = 14; $dot.Height = 14; $dot.Fill = Get-SupplyBrush $Supply.Colour; $dot.Margin = '0,0,10,0'
    $dot.Stroke = Get-Brush 'Line'; $dot.StrokeThickness = 1
    [void]$name.Children.Add($dot)
    $nt = New-Object Windows.Controls.TextBlock; $nt.Text = $Supply.Name; $nt.TextTrimming = 'CharacterEllipsis'; $nt.ToolTip = $Supply.Name; $nt.MaxWidth = 200
    [void]$name.Children.Add($nt)
    [void]$grid.Children.Add($name)
    # The bar: a track with a fill whose width is the level.
    $track = New-Object Windows.Controls.Border; $track.Height = 14; $track.CornerRadius = '7'; $track.Background = Get-Brush 'Band'; $track.VerticalAlignment = 'Center'; $track.Margin = '0,0,16,0'
    $inner = New-Object Windows.Controls.Grid
    $level = [int]$Supply.Level
    $pct = if ($level -ge 0) { $level } elseif ($level -eq -3) { 50 } else { 0 }
    foreach ($w in @($pct, (100 - $pct))) { $c = New-Object Windows.Controls.ColumnDefinition; $c.Width = New-Object Windows.GridLength ([Math]::Max(0.0001, $w)), 'Star'; [void]$inner.ColumnDefinitions.Add($c) }
    $fill = New-Object Windows.Controls.Border; $fill.CornerRadius = '7'; $fill.Background = Get-SupplyBrush $Supply.Colour
    if ($level -eq -3) { $fill.Opacity = 0.35 }
    if ($pct -gt 0) { [void]$inner.Children.Add($fill) }
    $track.Child = $inner
    [Windows.Controls.Grid]::SetColumn($track, 1); [void]$grid.Children.Add($track)
    $right = New-Object Windows.Controls.StackPanel; $right.VerticalAlignment = 'Center'
    $low = Test-SupplyLow $Supply $Info
    $text = switch ($level) { -3 { 'Some left' } -2 { 'Not known' } -1 { 'No level given' } default { "$level%" } }
    $pt = New-Object Windows.Controls.TextBlock; $pt.Text = $text + $(if ($low) { '  ·  low' } elseif ($level -eq 0) { '  ·  empty' } else { '' })
    $pt.FontWeight = 'SemiBold'; $pt.Foreground = Get-Brush $(if ($low -or $level -eq 0) { 'Warn' } else { 'Ink' })
    [void]$right.Children.Add($pt)
    $days = Get-DaysLeft $Printer $Supply.Name $level
    if ($null -ne $days) { $dt = New-Object Windows.Controls.TextBlock; $dt.Text = Format-DaysLeft $days; $dt.Foreground = Get-Brush 'Soft'; $dt.FontSize = 12.5; [void]$right.Children.Add($dt) }
    [Windows.Controls.Grid]::SetColumn($right, 2); [void]$grid.Children.Add($right)
    return $grid
}

function Show-Cards {
    $ui = $script:UI
    $ui.CardList.Children.Clear()
    $results = @($script:Results)
    if (-not $results.Count) {
        $ui.TxtSummary.Text = 'Add your printer to start'
        $b = New-Object Windows.Controls.Border; $b.Style = $script:Window.FindResource('Card')
        $p = New-Object Windows.Controls.StackPanel; $b.Child = $p
        [void](Add-Line $p 'No printers yet' 'Ink' 17 'SemiBold' '0')
        [void](Add-Line $p 'Press Add printer... to pick a network printer that Windows knows about, look for one on your network, or type its address.' 'Soft')
        $btns = New-Object Windows.Controls.WrapPanel; $btns.Margin = '0,12,0,0'
        [void]$btns.Children.Add((New-Button 'Add printer...' { Invoke-Safely { Show-AddPrinter } } $null -Accent))
        [void]$p.Children.Add($btns)
        [void]$ui.CardList.Children.Add($b)
        return
    }
    $lowAll = @($results | ForEach-Object { $_.Low } | Where-Object { $_ })
    $failed = @($results | Where-Object { $_.Problem })
    $ui.TxtSummary.Text = if ($lowAll.Count -eq 1) { "$($lowAll[0]) is running low" }
        elseif ($lowAll.Count -gt 1) { "$($lowAll.Count) cartridges are running low" }
        elseif ($failed.Count -eq $results.Count) { "Couldn't reach your printer$(if ($results.Count -gt 1) { 's' })" }
        else { 'Ink levels are fine' }
    foreach ($r in $results) {
        $p = $r.Printer
        $border = New-Object Windows.Controls.Border; $border.Style = $script:Window.FindResource('Card'); $border.Margin = '0,0,0,12'
        $stack = New-Object Windows.Controls.StackPanel; $border.Child = $stack
        $head = New-Object Windows.Controls.DockPanel
        $btns = New-Object Windows.Controls.StackPanel; $btns.Orientation = 'Horizontal'; $btns.VerticalAlignment = 'Top'
        $web = if ($r.Info -and $r.Info.Web) { $r.Info.Web } else { "http://$((Split-Address $p.Address 80).Host)/" }
        [void]$btns.Children.Add((New-Button 'Printer''s web page' { Invoke-Safely { Start-Process $this.Tag } } $web))
        [void]$btns.Children.Add((New-Button 'Remove' { Invoke-Safely { Remove-SavedPrinter $this.Tag } } $p))
        $btns.Children[1].Margin = '0'
        [Windows.Controls.DockPanel]::SetDock($btns, 'Right'); [void]$head.Children.Add($btns)
        $names = New-Object Windows.Controls.StackPanel
        [void](Add-Line $names $p.Name 'Ink' 17 'SemiBold' '0')
        $sub = "$($p.Address)$(if ($r.Info) { "  ·  asked by $($r.Info.How)" })"
        [void](Add-Line $names $sub 'Soft' 13)
        [void]$head.Children.Add($names)
        [void]$stack.Children.Add($head)
        if ($r.Problem) {
            [void](Add-Line $stack "Couldn't reach it just now: is it switched on and on the network?" 'Bad' 15 'SemiBold' '0,12,0,0')
            [void](Add-Line $stack $r.Problem 'Soft' 12.5)
            $last = @($p.History)[-1]
            if ($last) {
                $lw = [datetime]::MinValue; $when = if ([datetime]::TryParseExact([string]$last.When, 'yyyy-MM-dd HH:mm', $script:Inv, 'None', [ref]$lw)) { "$($lw.ToString('dddd d MMMM', $script:UK)) at $($lw.ToString('HH:mm', $script:Inv))" } else { [string]$last.When }
                [void](Add-Line $stack "Last levels it gave, on $($when):" 'Soft' 13.5 'Normal' '0,10,0,0')
                foreach ($prop in $last.Levels.PSObject.Properties) {
                    $s = [pscustomobject]@{ Name = $prop.Name; Colour = (Get-HexColour $prop.Name); Level = [int]$prop.Value; Low = -1; Type = '' }
                    [void]$stack.Children.Add((New-SupplyRow $s $p $null))
                }
            }
        } elseif (-not @($r.Info.Supplies).Count) {
            [void](Add-Line $stack 'The printer answered, but doesn''t say how much ink it has. Its web page may show it.' 'Soft' 14.5 'Normal' '0,12,0,0')
        } else {
            foreach ($s in $r.Info.Supplies) { [void]$stack.Children.Add((New-SupplyRow $s $p $r.Info)) }
            if ($r.Low.Count) {
                $shop = New-Object Windows.Controls.WrapPanel; $shop.Margin = '0,14,0,0'
                foreach ($n in $r.Low) {
                    $q = "$(if ($r.Info.Model) { $r.Info.Model } else { $p.Name }) $n cartridge"
                    [void]$shop.Children.Add((New-Button "Find $n online" { Invoke-Safely { Start-Process ('https://www.bing.com/search?q=' + [Uri]::EscapeDataString($this.Tag)) } } $q))
                }
                [void]$stack.Children.Add($shop)
            }
        }
        [void]$ui.CardList.Children.Add($border)
    }
}

function Remove-SavedPrinter($Printer) {
    if (-not (Show-AppMessage "Take $($Printer.Name) off the list? Its saved levels go too. Nothing on the printer is changed." -YesText 'Remove' -NoText 'Cancel')) { return }
    Save-Printer @(Get-SavedPrinter | Where-Object { $_.Address -ne $Printer.Address })
    $script:Results = @($script:Results | Where-Object { $_.Printer.Address -ne $Printer.Address })
    Write-AppLog "Removed printer $($Printer.Name) ($($Printer.Address))"
    Show-Cards
}

function Show-AddPrinter {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="640" Height="560" ShowInTaskbar="False" WindowStartupLocation="CenterOwner" ResizeMode="CanResizeWithGrip"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="22,18,22,16">
    <TextBlock DockPanel.Dock="Top" Text="Add a printer" FontSize="18" FontWeight="SemiBold"/>
    <TextBlock DockPanel.Dock="Top" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,4,0,10" Text="Network printers Windows knows about are listed. Look on my network finds others. Or type the printer's address below."/>
    <DockPanel DockPanel.Dock="Bottom" Margin="0,12,0,0">
      <Button x:Name="AddCancel" DockPanel.Dock="Right" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
      <Button x:Name="AddOk" DockPanel.Dock="Right" Content="Add" Style="{StaticResource Accent}" MinWidth="84"/>
      <TextBox x:Name="AddAddress" Style="{StaticResource ClearBox}" Margin="0,0,10,0" ToolTip="For example 192.168.1.40 or MyPrinter.local"/>
    </DockPanel>
    <DockPanel DockPanel.Dock="Bottom" Margin="0,10,0,0">
      <Button x:Name="AddScan" DockPanel.Dock="Left" Content="Look on my network"/>
      <TextBlock x:Name="AddNote" Foreground="{Soft}" VerticalAlignment="Center" TextWrapping="Wrap" Margin="8,0,0,0"/>
    </DockPanel>
    <ListBox x:Name="AddList" BorderBrush="{Line}" BorderThickness="1" Background="{Page}"/>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $script:Window
    $w.Title = 'Add a printer'
    $script:Add = @{ Window = $w; Added = $false }
    $fill = {
        param($Items)
        $l = $script:Add.Window.FindName('AddList')
        foreach ($it in $Items) {
            if (@($l.Items | Where-Object { $_.Tag.Address -eq $it.Address }).Count) { continue }
            $li = New-Object Windows.Controls.ListBoxItem
            $sp = New-Object Windows.Controls.StackPanel; $sp.Margin = '4,3'
            $a = New-Object Windows.Controls.TextBlock; $a.Text = $it.Name; $a.FontWeight = 'SemiBold'
            $b = New-Object Windows.Controls.TextBlock; $b.Text = "$($it.Address)  ·  $($it.From)"; $b.Foreground = Get-Brush 'Soft'; $b.FontSize = 12.5
            [void]$sp.Children.Add($a); [void]$sp.Children.Add($b)
            $li.Content = $sp; $li.Tag = $it
            [void]$l.Items.Add($li)
        }
        $script:Add.Window.FindName('AddNote').Text = if ($l.Items.Count) { '' } else { 'No network printers set up in Windows.' }
    }
    $script:Add.Fill = $fill
    & $fill @(Get-WindowsNetworkPrinter)
    $w.FindName('AddList').Add_SelectionChanged({ $i = $this.SelectedItem; if ($i) { $script:Add.Window.FindName('AddAddress').Text = $i.Tag.Address } })
    $w.FindName('AddList').Add_MouseDoubleClick({ if ($this.SelectedItem) { $script:Add.Window.FindName('AddOk').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent))) } })
    $w.FindName('AddScan').Add_Click({
            $aw = $script:Add.Window
            $aw.FindName('AddNote').Text = 'Looking... (up to half a minute)'
            $aw.Cursor = [Windows.Input.Cursors]::Wait
            [void]$aw.Dispatcher.Invoke([Action] {}, [Windows.Threading.DispatcherPriority]::Background)
            try { $found = @(Find-NetworkPrinter) } finally { $aw.Cursor = $null }
            & $script:Add.Fill $found
            $aw.FindName('AddNote').Text = if ($found.Count) { "Found $($found.Count) on your network." } else { 'Nothing on your network answered as a printer. Is it switched on?' }
        })
    $w.FindName('AddOk').Add_Click({
            $aw = $script:Add.Window
            $addr = $aw.FindName('AddAddress').Text
            if (-not $addr.Trim()) { [void](Show-AppMessage 'Pick a printer, or type its address.'); return }
            $sel = $aw.FindName('AddList').SelectedItem
            $name = if ($sel -and $sel.Tag.Address -eq $addr.Trim()) { $sel.Tag.Name } else { '' }
            $aw.Cursor = [Windows.Input.Cursors]::Wait
            try { $ok = Add-SavedPrinter $addr $name } finally { $aw.Cursor = $null }
            if ($ok) { $script:Add.Added = $true; $aw.Close() }
        })
    [void]$w.ShowDialog()
    if ($script:Add.Added) { Start-Check }
}

function Start-Check {
    $ui = $script:UI
    if (-not @(Get-SavedPrinter).Count) { $script:Results = @(); Show-Checked; Show-Cards; return }
    $ui.TxtSummary.Text = 'Checking...'
    $ui.TxtChecked.Text = 'Asking your printers how much ink they have.'
    $ui.BtnCheck.IsEnabled = $false
    $script:Window.Cursor = [Windows.Input.Cursors]::Wait
    [void]$script:Window.Dispatcher.Invoke([Action] {}, [Windows.Threading.DispatcherPriority]::Background)
    try { $script:Results = Update-Check } finally { $script:Window.Cursor = $null; $ui.BtnCheck.IsEnabled = $true }
    Show-Checked
    Show-Cards
}

function Show-Checked {
    $d = [datetime]::MinValue
    $script:UI.TxtChecked.Text = if ([datetime]::TryParseExact("$($script:Settings.LastCheck)", 'yyyy-MM-dd HH:mm', $script:Inv, 'None', [ref]$d)) {
        "Last checked $($d.ToString('dddd d MMMM yyyy', $script:UK)) at $($d.ToString('HH:mm', $script:Inv))"
    } else { 'Not checked yet' }
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch { Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"; [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)") }
}
#endregion WINDOW

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    if (-not ("$($script:Settings.WarnAt)" -match '^\d+$')) { $script:Settings.WarnAt = '15' }
    if ($AtStartup) {
        # Quietly, when Windows starts: only open the window if ink is low.
        $script:Results = Update-Check
        $low = @($script:Results | ForEach-Object { $_.Low } | Where-Object { $_ })
        Write-AppLog "Checked at start: $(if ($low.Count) { "low: $($low -join ', ')" } else { 'nothing low' })"
        if (-not $low.Count) { exit 0 }
    }
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $window.Icon = Get-AssetImage 'Printer-Ink-Monitor.ico'
    Set-TitleBar $window
    $ui = @{}
    foreach ($n in 'Logo', 'BtnCheck', 'BtnAdd', 'BtnHelp', 'BtnAbout', 'TxtSummary', 'TxtChecked', 'CmbLook', 'CmbWarn', 'ChkStartup', 'CardList', 'TxtFooter') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.Logo.Source = Get-AssetImage 'Printer-Ink-Monitor.png'
    $ui.TxtFooter.Text = 'Levels are what the printer reports; they are often rounded, and many printers keep printing for a while after saying a cartridge is low.'
    $ui.CmbLook.SelectedIndex = switch ($script:Settings.Look) { 'Light' { 0 } 'Dark' { 1 } default { 2 } }
    $ui.CmbLook.Add_SelectionChanged({
            $script:Settings.Look = @('Light', 'Dark', 'System')[$ui.CmbLook.SelectedIndex]; Save-AppSetting
            $ui.TxtChecked.Text = 'The new look is used the next time the app starts.'
        })
    $ui.CmbWarn.SelectedIndex = [Math]::Max(0, @('10', '15', '20', '25', '30').IndexOf([string]$script:Settings.WarnAt))
    $ui.CmbWarn.Add_SelectionChanged({
            $script:Settings.WarnAt = @('10', '15', '20', '25', '30')[$ui.CmbWarn.SelectedIndex]; Save-AppSetting
            foreach ($r in @($script:Results)) { if ($r.Info) { $r.Low = @($r.Info.Supplies | Where-Object { Test-SupplyLow $_ $r.Info } | ForEach-Object Name) } }
            Show-Cards
        })
    $ui.ChkStartup.IsChecked = Test-CheckAtStart
    $ui.ChkStartup.Add_Click({ Invoke-Safely { Set-CheckAtStart ([bool]$ui.ChkStartup.IsChecked) }; $ui.ChkStartup.IsChecked = Test-CheckAtStart })
    $ui.BtnCheck.Add_Click({ Invoke-Safely { Start-Check } })
    $ui.BtnAdd.Add_Click({ Invoke-Safely { Show-AddPrinter } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About $window })
    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } elseif ($e.Key -eq 'F5') { $e.Handled = $true; Invoke-Safely { Start-Check } } })
    if ($AtStartup) { Show-Checked; Show-Cards }
    else { $ui.TxtSummary.Text = 'Checking...'; Show-Checked }
    $window.Add_ContentRendered({
            if (-not $AtStartup) { Invoke-Safely { Start-Check } }
            if ($env:PIM_TEST_HOOK) { Invoke-Safely { . $env:PIM_TEST_HOOK } }
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir$(if ($AtStartup) { ' (at Windows start)' })"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    if (-not $AtStartup) { [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error') }
    exit 1
}
