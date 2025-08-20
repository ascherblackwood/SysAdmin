#Requires -Version 5.1
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# ================== SysAdmin Toolkit (Elemental Themes + Winget) ==================

#region Admin / Elevation
function Test-IsAdmin {
    try {
        (New-Object Security.Principal.WindowsPrincipal(
            [Security.Principal.WindowsIdentity]::GetCurrent()
        )).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { $false }
}
function Ensure-Admin {
    param([string]$Reason="This action requires administrator permissions.")
    if (Test-IsAdmin) { return $true }
    if ([System.Windows.MessageBox]::Show("$Reason`n`nRelaunch as Administrator now?","Elevation Required",'YesNo','Warning') -eq 'Yes') {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName="powershell.exe"; $psi.Verb="runas"
        $psi.Arguments="-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
        try { [Diagnostics.Process]::Start($psi) | Out-Null } catch {
            [System.Windows.MessageBox]::Show("Elevation cancelled or failed.","Info",'OK','Information') | Out-Null
        }
    }
    $false
}
#endregion

#region Logging
$Global:LogBuffer = New-Object System.Collections.Generic.List[string]
function Write-Log {
    param([string]$Message,[ValidateSet('info','ok','warn','error')]$Level='info')
    $stamp=(Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $prefix = switch($Level){'ok'{'[ OK ]'}'warn'{'[WARN]'}'error'{'[ERR ]'}default{'[INFO]'}}
    $line="$stamp $prefix $Message"; $Global:LogBuffer.Add($line)
    if ($Global:TxtLog -and !$Global:TxtLog.Dispatcher.HasShutdownStarted) {
        $Global:TxtLog.AppendText($line + [Environment]::NewLine); $Global:TxtLog.ScrollToEnd()
    }
}
function Confirm-Action { param([string]$Text,[string]$Title="Confirm")
    [System.Windows.MessageBox]::Show($Text,$Title,'YesNo','Question') -eq 'Yes'
}
#endregion

#region Utilities / Tasks
function Stop-IfRunning { param([string[]]$ProcessNames)
    $stopped=0; foreach($n in $ProcessNames){ try{
        $procs=Get-Process -Name $n -ErrorAction SilentlyContinue
        if($procs){ Write-Log "Stopping '$n' ($($procs.Count))..."; $procs|Stop-Process -Force -ErrorAction SilentlyContinue; $stopped+=$procs.Count }
    }catch{ Write-Log "Failed to stop '$n': $($_.Exception.Message)" 'warn' } }
    if($stopped -gt 0){ Start-Sleep -Milliseconds 600 }; $stopped
}
function Remove-PathSafe { param([Parameter(Mandatory)][string]$Path,[switch]$RecreateDir)
    $expanded=[Environment]::ExpandEnvironmentVariables($Path)
    if(-not (Test-Path -LiteralPath $expanded)){ return 0 }
    $count=0; try{
        if((Get-Item -LiteralPath $expanded).PSIsContainer){
            $items=Get-ChildItem -LiteralPath $expanded -Force -Recurse -ErrorAction SilentlyContinue; $count=$items.Count
            Remove-Item -LiteralPath $expanded -Force -Recurse -ErrorAction SilentlyContinue
            if($RecreateDir){ New-Item -ItemType Directory -Force -Path $expanded | Out-Null }
        } else { Remove-Item -LiteralPath $expanded -Force -ErrorAction SilentlyContinue; $count=1 }
        $count
    }catch{ Write-Log "Cannot remove '$expanded': $($_.Exception.Message)" 'warn'; $count }
}
function Task-ClearTempFiles {
    Write-Log "Clearing user temp: $env:TEMP"; $c1=Remove-PathSafe -Path "$env:TEMP\*" -RecreateDir
    Write-Log "Removed $c1 items from user temp." 'ok'
    if(Test-IsAdmin){ Write-Log "Clearing system temp: C:\Windows\Temp"; $c2=Remove-PathSafe -Path "C:\Windows\Temp\*" -RecreateDir; Write-Log "Removed $c2 items from system temp." 'ok' }
    else{ Write-Log "Skipping system temp (admin required)." 'warn' }
}
function Task-EmptyRecycleBin { try{ Write-Log "Emptying Recycle Bin..."; Clear-RecycleBin -Force -ErrorAction Stop; Write-Log "Recycle Bin emptied." 'ok' }catch{ Write-Log "Clear-RecycleBin failed: $($_.Exception.Message)" 'warn' } }
function Task-FlushDNS { try{ Write-Log "Flushing DNS cache..."; ipconfig /flushdns | Out-Null; Write-Log "DNS cache flushed." 'ok' }catch{ Write-Log "ipconfig failed: $($_.Exception.Message)" 'error' } }
function Task-ResetWinsock {
    if(-not (Ensure-Admin -Reason "Resetting Winsock requires elevation.")){ return }
    try{ Write-Log "Resetting Winsock (netsh winsock reset)..."; & netsh winsock reset | Out-Null
         Write-Log "Winsock reset complete. Restart recommended." 'ok'
         [System.Windows.MessageBox]::Show("Winsock was reset. Please restart Windows.","Restart Recommended",'OK','Information')|Out-Null }
    catch{ Write-Log "Winsock reset failed: $($_.Exception.Message)" 'error' }
}
function Task-ClearPrintSpooler {
    if(-not (Ensure-Admin -Reason "Clearing the print spooler requires elevation.")){ return }
    try{ Write-Log "Stopping Print Spooler..."; Stop-Service -Name Spooler -Force -ErrorAction Stop
         $dir="C:\Windows\System32\spool\PRINTERS"; Write-Log "Clearing $dir"; $c=Remove-PathSafe -Path "$dir\*" -RecreateDir; Write-Log "Removed $c queued file(s)." 'ok' }
    catch{ Write-Log "Spooler stop/clear failed: $($_.Exception.Message)" 'error' }
    finally{ try{ Start-Service -Name Spooler -ErrorAction Stop; Write-Log "Print Spooler started." 'ok' }catch{ Write-Log "Failed to start Spooler: $($_.Exception.Message)" 'error' } }
}
function Task-ClearWUCache {
    if(-not (Ensure-Admin -Reason "Clearing Windows Update cache requires elevation.")){ return }
    try{ Write-Log "Stopping wuauserv/bits..."; Stop-Service wuauserv -Force -ErrorAction SilentlyContinue; Stop-Service bits -Force -ErrorAction SilentlyContinue
         $p="C:\Windows\SoftwareDistribution\Download"; Write-Log "Clearing $p ..."; $c=Remove-PathSafe -Path "$p\*" -RecreateDir; Write-Log "Removed $c items." 'ok' }
    catch{ Write-Log "WU cache clear failed: $($_.Exception.Message)" 'error' }
    finally{ Start-Service bits -ErrorAction SilentlyContinue; Start-Service wuauserv -ErrorAction SilentlyContinue; Write-Log "Windows Update services resumed." 'ok' }
}
function Task-OpenDiskCleanup {
    try{ Write-Log "Launching Disk Cleanup..."; Start-Process cleanmgr.exe -ArgumentList '/sageset:1' -WindowStyle Normal; Start-Process cleanmgr.exe -ArgumentList '/sagerun:1' -WindowStyle Normal; Write-Log "Disk Cleanup launched." 'ok' }
    catch{ Write-Log "Failed to start cleanmgr: $($_.Exception.Message)" 'error' }
}
function Clear-ChromiumCache { param([string]$Base)
    $targets=@('Cache\*','Code Cache\*','GPUCache\*','Service Worker\CacheStorage\*','Service Worker\ScriptCache\*','Media Cache\*','Network\*') | % { Join-Path $Base $_ }
    $t=0; foreach($x in $targets){ $t += Remove-PathSafe -Path $x -RecreateDir }; $t
}
function Delete-ChromiumCookies { param([string]$Base)
    $cands=@('Cookies','Network\Cookies','Cookies-journal','Network\Cookies-journal') | % { Join-Path $Base $_ }
    $d=0; foreach($f in $cands){ try{ if(Test-Path -LiteralPath $f){ Remove-Item -LiteralPath $f -Force -ErrorAction Stop; $d++ } }catch{ Write-Log "Cannot delete cookie DB '$f': $($_.Exception.Message)" 'warn' } }; $d
}
function Task-ClearBrowserCache { param([switch]$AutoCloseBrowsers)
    if($AutoCloseBrowsers){ $k=Stop-IfRunning -ProcessNames @('msedge','chrome','firefox'); if($k -gt 0){ Write-Log "Closed $k browser instance(s)." 'ok' } } else { Write-Log "If caches are locked, close browsers then retry." 'warn' }
    $edge="$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default"; $chrome="$env:LOCALAPPDATA\Google\Chrome\User Data\Default"; $ff=Join-Path $env:APPDATA 'Mozilla\Firefox\Profiles'
    if(Test-Path $edge){ Write-Log "Clearing Edge cache..."; $n=Clear-ChromiumCache -Base $edge; Write-Log "Edge cache cleared ($n items)." 'ok' } else { Write-Log "Edge profile not found." 'warn' }
    if(Test-Path $chrome){ Write-Log "Clearing Chrome cache..."; $n=Clear-ChromiumCache -Base $chrome; Write-Log "Chrome cache cleared ($n items)." 'ok' } else { Write-Log "Chrome profile not found." 'warn' }
    if(Test-Path $ff){ $total=0; Get-ChildItem $ff -Directory -ErrorAction SilentlyContinue | % { $c=Join-Path $_.FullName 'cache2'; if(Test-Path $c){ Write-Log "Clearing Firefox cache: $($_.Name)"; $total += Remove-PathSafe -Path (Join-Path $c '*') -RecreateDir } }; Write-Log "Firefox cache cleared ($total items)." 'ok' } else { Write-Log "Firefox profiles not found." 'warn' }
}
function Task-DeleteBrowserCookies { param([switch]$AutoCloseBrowsers)
    if($AutoCloseBrowsers){ $k=Stop-IfRunning -ProcessNames @('msedge','chrome','firefox'); if($k -gt 0){ Write-Log "Closed $k browser instance(s)." 'ok' } } else { Write-Log "Close browsers or enable 'Auto-close' for reliable deletion." 'warn' }
    $edge="$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default"; $chrome="$env:LOCALAPPDATA\Google\Chrome\User Data\Default"; $ff=Join-Path $env:APPDATA 'Mozilla\Firefox\Profiles'
    if(Test-Path $edge){ Write-Log "Deleting Edge cookies DB..."; $k=Delete-ChromiumCookies -Base $edge; Write-Log "Edge cookie stores deleted ($k file(s))." 'ok' } else { Write-Log "Edge profile not found." 'warn' }
    if(Test-Path $chrome){ Write-Log "Deleting Chrome cookies DB..."; $k=Delete-ChromiumCookies -Base $chrome; Write-Log "Chrome cookie stores deleted ($k file(s))." 'ok' } else { Write-Log "Chrome profile not found." 'warn' }
    if(Test-Path $ff){ $d=0; Get-ChildItem $ff -Directory -ErrorAction SilentlyContinue | % { foreach($f in 'cookies.sqlite','cookies.sqlite-wal'){ $fp=Join-Path $_.FullName $f; try{ if(Test-Path -LiteralPath $fp){ Remove-Item $fp -Force -ErrorAction Stop; $d++ } }catch{ Write-Log "Cannot delete Firefox cookie DB '$fp': $($_.Exception.Message)" 'warn' } } }; Write-Log "Firefox cookie stores deleted ($d file(s))." 'ok' } else { Write-Log "Firefox profiles not found." 'warn' }
}
#endregion

#region Winget model/helpers
function Ensure-WingetItemType {
    $exists=[AppDomain]::CurrentDomain.GetAssemblies() | % { try{ $_.GetTypes() }catch{ @() } } | ? { $_.Name -eq 'WingetItem' }
    if(-not $exists){
        $code=@"
using System;
using System.ComponentModel;
public class WingetItem : INotifyPropertyChanged {
  private bool selected; private string name,id,version,available,source,status; private int progress; private bool isIndeterminate;
  public event PropertyChangedEventHandler PropertyChanged;
  private void OnChanged(string n){ var h=PropertyChanged; if(h!=null) h(this,new PropertyChangedEventArgs(n)); }
  public bool Selected { get{ return selected; } set{ selected=value; OnChanged("Selected"); } }
  public string Name { get{ return name; } set{ name=value; OnChanged("Name"); } }
  public string Id { get{ return id; } set{ id=value; OnChanged("Id"); } }
  public string Version { get{ return version; } set{ version=value; OnChanged("Version"); } }
  public string Available { get{ return available; } set{ available=value; OnChanged("Available"); } }
  public string Source { get{ return source; } set{ source=value; OnChanged("Source"); } }
  public string Status { get{ return status; } set{ status=value; OnChanged("Status"); } }
  public int Progress { get{ return progress; } set{ progress=value; OnChanged("Progress"); } }
  public bool IsIndeterminate { get{ return isIndeterminate; } set{ isIndeterminate=value; OnChanged("IsIndeterminate"); } }
}
"@
        Add-Type -Language CSharp -TypeDefinition $code | Out-Null
    }
}
Ensure-WingetItemType
$Global:WingetItems = New-Object System.Collections.ObjectModel.ObservableCollection[WingetItem]

function Test-WingetAvailable {
    $cmd=Get-Command winget.exe -ErrorAction SilentlyContinue
    if(-not $cmd){ return $null }
    if($cmd.Path){ return $cmd.Path }
    if($cmd.Source){ return $cmd.Source }
    $null
}
function Get-WingetUpgrades {
    $winget=Test-WingetAvailable; if(-not $winget){ throw "winget.exe not found on PATH." }
    $json=& $winget upgrade --accept-source-agreements --output json 2>$null
    if($LASTEXITCODE -eq 0 -and $json){
        try{
            $obj=$json|ConvertFrom-Json; $rows=@()
            if($obj -is [Array]){ $rows=$obj } elseif($obj.Upgrade){ $rows=$obj.Upgrade } elseif($obj.Packages){ $rows=$obj.Packages } elseif($obj.Sources){ foreach($s in $obj.Sources){ if($s.Packages){ $rows+=$s.Packages } } }
            foreach($p in $rows){
                $i=New-Object WingetItem
                $i.Selected=$false
                $i.Name= if($p.PSObject.Properties['PackageName']){$p.PackageName}else{$p.Name}
                $i.Id  = if($p.PSObject.Properties['PackageIdentifier']){$p.PackageIdentifier}else{$p.Id}
                $i.Version   = if($p.PSObject.Properties['InstalledVersion']){$p.InstalledVersion}else{$p.Version}
                $i.Available = if($p.PSObject.Properties['AvailableVersion']){$p.AvailableVersion}else{$p.Available}
                $i.Source=$p.Source; $i.Status=""; $i.Progress=0; $i.IsIndeterminate=$false; $i
            }; return
        }catch{ Write-Log "Winget JSON parse failed; falling back to text. $($_.Exception.Message)" 'warn' }
    }
    $txt=& $winget upgrade --accept-source-agreements 2>$null; if(-not $txt){ return @() }
    ($txt -split "`r?`n" | ?{ $_ -and ($_ -notmatch '^-{3,}') } | ?{ $_ -notmatch '^(Name\s+Id\s+Version\s+Available\s+Source)' }) | % {
        $parts=($_ -replace '\s{2,}','|').Split('|'); if($parts.Count -ge 5){
            $i=New-Object WingetItem; $i.Selected=$false; $i.Name=$parts[0].Trim(); $i.Id=$parts[1].Trim()
            $i.Version=$parts[2].Trim(); $i.Available=$parts[3].Trim(); $i.Source=$parts[4].Trim(); $i.Status=""; $i.Progress=0; $i.IsIndeterminate=$false; $i
        }
    }
}
function Load-WingetGrid {
    $Global:WingetItems.Clear()
    try{ $items=Get-WingetUpgrades; if(-not $items -or $items.Count -eq 0){ Write-Log "Winget: no upgrades available." 'ok' } else { $items | % { $Global:WingetItems.Add($_) }; Write-Log "Winget: found $($Global:WingetItems.Count) package(s)." 'ok' } }
    catch{ Write-Log "Winget refresh failed: $($_.Exception.Message)" 'error' }
}
function Start-WingetUpgrades { param([WingetItem[]]$Packages,[switch]$Silent)
    if(-not $Packages -or $Packages.Count -eq 0){ [System.Windows.MessageBox]::Show("No packages selected.","Info",'OK','Information')|Out-Null; return }
    if(-not (Ensure-Admin -Reason "Winget upgrades often require elevation.")){ return }
    $winget=Test-WingetAvailable; if(-not $winget){ [System.Windows.MessageBox]::Show("winget.exe not found on PATH.","Error",'OK','Error')|Out-Null; return }

    $Global:Window.Dispatcher.Invoke({
        $Global:BtnWGUpgradeSel.IsEnabled=$false; $Global:BtnWGUpgradeAll.IsEnabled=$false; $Global:BtnWGRefresh.IsEnabled=$false
        $Global:ProgWGOverall.IsIndeterminate=$false; $Global:ProgWGOverall.Minimum=0; $Global:ProgWGOverall.Maximum=$Packages.Count
        $Global:ProgWGOverall.Value=0; $Global:TxtWGOverall.Text="0 / $($Packages.Count) completed"
    })
    [System.Threading.Tasks.Task]::Run({
        $done=0
        foreach($pkg in $Packages){
            $Global:Window.Dispatcher.Invoke({ $pkg.Status="Installing…"; $pkg.IsIndeterminate=$true; $pkg.Progress=0 })
            $args=@('upgrade','--id',$pkg.Id,'-e','--accept-package-agreements','--accept-source-agreements'); if($Silent){ $args+='--silent' }
            Write-Log "Upgrading $($pkg.Name) ($($pkg.Id)) from $($pkg.Version) -> $($pkg.Available) ..."
            try{
                $p=Start-Process -FilePath $winget -ArgumentList $args -PassThru -WindowStyle Hidden; $p.WaitForExit()
                if($p.ExitCode -eq 0){ $Global:Window.Dispatcher.Invoke({ $pkg.IsIndeterminate=$false; $pkg.Progress=100; $pkg.Status="Completed" }); Write-Log "Upgraded: $($pkg.Name)" 'ok' }
                else{ $Global:Window.Dispatcher.Invoke({ $pkg.IsIndeterminate=$false; $pkg.Progress=0; $pkg.Status="Failed (code $($p.ExitCode))" }); Write-Log "winget exit code $($p.ExitCode) for $($pkg.Name)." 'warn' }
            }catch{
                $Global:Window.Dispatcher.Invoke({ $pkg.IsIndeterminate=$false; $pkg.Progress=0; $pkg.Status="Failed" }); Write-Log "Failed to upgrade $($pkg.Name): $($_.Exception.Message)" 'error'
            }
            $done++; $Global:Window.Dispatcher.Invoke({ $Global:ProgWGOverall.Value=$done; $Global:TxtWGOverall.Text="$done / $($Packages.Count) completed" })
        }
        $Global:Window.Dispatcher.Invoke({ $Global:BtnWGUpgradeSel.IsEnabled=$true; $Global:BtnWGUpgradeAll.IsEnabled=$true; $Global:BtnWGRefresh.IsEnabled=$true })
        Load-WingetGrid
    }) | Out-Null
}
#endregion

#region Elemental Themes — default Earth
$BrushConv = New-Object Windows.Media.BrushConverter
$Global:Themes = @{
    Earth = @{ BG="#F4EFE6"; Panel="#2F3E34"; Accent="#445C43"; Content="#F7F3EC"; Text="#d8a03d"; Btn="#3C4A3D"; BtnText="#F4EFE6"; Accent2="#6C8A6E" }
    Air   = @{ BG="#F7FBFF"; Panel="#E8F0F8"; Accent="#5AA0E6"; Content="#FFFFFF"; Text="#1A2730"; Btn="#EDF5FF"; BtnText="#1A2730"; Accent2="#A7C8EF" }
    Fire  = @{ BG="#FFF5F2"; Panel="#3B1F1E"; Accent="#E4572E"; Content="#FFEAE5"; Text="#f08e80"; Btn="#5A2A24"; BtnText="#FFFFFF"; Accent2="#F29D35" }
    Water = @{ BG="#E6F0F5"; Panel="#244B5A"; Accent="#1B6A85"; Content="#F1F7FA"; Text="#fdf0e6"; Btn="#2E5B6B"; BtnText="#FFFFFF"; Accent2="#3FA7D6" }
}
$Global:CurrentTheme = 'Earth'

function Set-Brush($key,$hex) {
    $brush=[Windows.Media.Brush]$BrushConv.ConvertFromString($hex)
    if ($Global:Window.Resources.Contains($key)) { $null=$Global:Window.Resources.Remove($key) }
    $Global:Window.Resources.Add($key,$brush)
}
function Set-Theme([ValidateSet('Earth','Air','Fire','Water')]$Name) {
    $t = $Global:Themes[$Name]; if(-not $t){ return }
    Set-Brush 'Bg'        $t.BG
    Set-Brush 'Fg'        $t.Text
    Set-Brush 'Panel'     $t.Panel
    Set-Brush 'PanelAlt'  $t.Content
    Set-Brush 'BorderCol' $t.Accent2
    Set-Brush 'Accent'    $t.Accent
    Set-Brush 'Accent2'   $t.Accent2
    Set-Brush 'ButtonBg'  $t.Btn
    Set-Brush 'ButtonFg'  $t.BtnText
    Set-Brush 'Danger'    '#E74C3C'
    $Global:CurrentTheme = $Name
    $Global:Window.InvalidateVisual()
    Write-Log "Theme applied: $Name" 'ok'
}
#endregion

#region XAML
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:shell="clr-namespace:System.Windows.Shell;assembly=PresentationFramework"
        Title="SysAdmin Toolkit" Height="720" Width="1100"
        WindowStartupLocation="CenterScreen"
        Background="{DynamicResource Bg}" Foreground="{DynamicResource Fg}"
        FontFamily="Segoe UI" WindowStyle="None" ResizeMode="CanResize"
        ShowInTaskbar="False">
  <shell:WindowChrome.WindowChrome>
    <shell:WindowChrome CaptionHeight="36" ResizeBorderThickness="8" CornerRadius="12" GlassFrameThickness="0" UseAeroCaptionButtons="False"/>
  </shell:WindowChrome.WindowChrome>

  <Window.Resources>
    <!-- Earth defaults; overwritten by Set-Theme on load -->
    <SolidColorBrush x:Key="Bg"        Color="#F4EFE6"/>
    <SolidColorBrush x:Key="Fg"        Color="#2B2B2B"/>
    <SolidColorBrush x:Key="Panel"     Color="#2F3E34"/>
    <SolidColorBrush x:Key="PanelAlt"  Color="#F7F3EC"/>
    <SolidColorBrush x:Key="BorderCol" Color="#6C8A6E"/>
    <SolidColorBrush x:Key="Accent"    Color="#445C43"/>
    <SolidColorBrush x:Key="Accent2"   Color="#6C8A6E"/>
    <SolidColorBrush x:Key="ButtonBg"  Color="#3C4A3D"/>
    <SolidColorBrush x:Key="ButtonFg"  Color="#F4EFE6"/>
    <SolidColorBrush x:Key="Danger"    Color="#E74C3C"/>

    <Style TargetType="Button">
      <Setter Property="Background" Value="{DynamicResource ButtonBg}"/>
      <Setter Property="Foreground" Value="{DynamicResource ButtonFg}"/>
      <Setter Property="Padding"    Value="12,8"/>
      <Setter Property="Margin"     Value="0,6,8,0"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="BorderBrush" Value="{DynamicResource BorderCol}"/>
      <Setter Property="Cursor"     Value="Hand"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="10">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="6,2"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True"><Setter Property="Opacity" Value="0.92"/></Trigger>
        <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.55"/></Trigger>
      </Style.Triggers>
    </Style>

    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{DynamicResource Bg}"/>
      <Setter Property="Foreground" Value="{DynamicResource Fg}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource BorderCol}"/>
    </Style>

    <Style TargetType="DataGrid">
      <Setter Property="Background" Value="{DynamicResource Bg}"/>
      <Setter Property="Foreground" Value="{DynamicResource Fg}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource BorderCol}"/>
      <Setter Property="GridLinesVisibility" Value="None"/>
      <Setter Property="RowHeaderWidth" Value="0"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="RowHeight" Value="28"/>
      <Setter Property="AlternatingRowBackground" Value="{DynamicResource PanelAlt}"/>
    </Style>

    <Style TargetType="Separator">
      <Setter Property="Background" Value="{DynamicResource BorderCol}"/>
      <Setter Property="Margin" Value="0,10,0,6"/>
    </Style>
  </Window.Resources>

  <DockPanel Margin="12">
    <!-- Header (draggable) -->
    <Border DockPanel.Dock="Top" Background="{DynamicResource Panel}" CornerRadius="12" Padding="10">
      <Grid x:Name="HeaderBar">
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <StackPanel Orientation="Horizontal">
          <TextBlock Text="SysAdmin Toolkit" FontSize="20" FontWeight="Bold" Margin="0,0,12,0"/>
          <TextBlock Text="• cleanup • repair • updates" Opacity="0.75" VerticalAlignment="Bottom"/>
        </StackPanel>
        <TextBlock x:Name="TxtAdmin" Grid.Column="1" VerticalAlignment="Center" Margin="12,0,0,0"/>
      </Grid>
    </Border>

    <!-- Main content -->
    <TabControl DockPanel.Dock="Top" Margin="0,8,0,8">
      <TabItem Header="Maintenance">
        <Grid Margin="8">
          <Grid.ColumnDefinitions><ColumnDefinition Width="320"/><ColumnDefinition Width="12"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Border Grid.Column="0" Background="{DynamicResource Panel}" CornerRadius="12" Padding="12">
            <StackPanel>
              <CheckBox x:Name="ChkAutoClose" Content="Auto-close browsers for cache/cookie tasks" IsChecked="True" Margin="0,0,0,8"/>
              <Button x:Name="BtnClearCache" Content="Clear Browser Cache" Background="{DynamicResource Accent}" Foreground="White"/>
              <Button x:Name="BtnDelCookies" Content="Delete Browser Cookies" Background="{DynamicResource Accent}" Foreground="White"/>
              <Separator/>
              <Button x:Name="BtnTemp"    Content="Clear Temp Files"/>
              <Button x:Name="BtnRecycle" Content="Empty Recycle Bin"/>
              <Separator/>
              <Button x:Name="BtnFlushDNS" Content="Flush DNS"/>
              <Button x:Name="BtnWinsock"  Content="Reset Winsock (restart recommended)"/>
              <Separator/>
              <Button x:Name="BtnSpooler"  Content="Clear Print Spooler Queue"/>
              <Button x:Name="BtnWU"       Content="Clear Windows Update Cache"/>
              <Button x:Name="BtnCleanMgr" Content="Open Disk Cleanup"/>
            </StackPanel>
          </Border>
          <Border Grid.Column="2" Background="{DynamicResource Panel}" CornerRadius="12" Padding="12">
            <DockPanel>
              <TextBlock Text="Activity Log" DockPanel.Dock="Top" FontWeight="SemiBold" Margin="0,0,0,6"/>
              <ScrollViewer VerticalScrollBarVisibility="Auto">
                <TextBox x:Name="TxtLog" AcceptsReturn="True" IsReadOnly="True" TextWrapping="Wrap"
                         Background="{DynamicResource Bg}" BorderBrush="{DynamicResource BorderCol}" Foreground="{DynamicResource Fg}"
                         FontFamily="Consolas" FontSize="12" MinHeight="420"/>
              </ScrollViewer>
            </DockPanel>
          </Border>
        </Grid>
      </TabItem>

      <TabItem Header="Updates">
        <Grid Margin="8">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>

          <Border Grid.Row="0" Background="{DynamicResource Panel}" CornerRadius="12" Padding="10">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <StackPanel Orientation="Horizontal" Grid.Column="0" VerticalAlignment="Center">
                <TextBox x:Name="TxtWGSearch" Width="260" Margin="0,0,10,0" ToolTip="Search by name or id"/>
                <CheckBox x:Name="ChkWGSilent" Content="Silent when possible" IsChecked="True" VerticalAlignment="Center"/>
              </StackPanel>
              <Button x:Name="BtnWGRefresh"    Grid.Column="1" Content="Refresh" Margin="8,0,0,0" Background="{DynamicResource Accent}" Foreground="White"/>
              <Button x:Name="BtnWGUpgradeSel" Grid.Column="2" Content="Upgrade Selected" Margin="8,0,0,0" Background="{DynamicResource Accent}" Foreground="White"/>
              <Button x:Name="BtnWGUpgradeAll" Grid.Column="3" Content="Upgrade All" Margin="8,0,0,0" Background="{DynamicResource Accent}" Foreground="White"/>
            </Grid>
          </Border>

          <Border Grid.Row="1" Background="{DynamicResource Panel}" CornerRadius="12" Padding="10">
            <DataGrid x:Name="GridWinget" AutoGenerateColumns="False" CanUserAddRows="False" SelectionMode="Extended" SelectionUnit="FullRow" Margin="0,4,0,0">
              <DataGrid.Columns>
                <DataGridCheckBoxColumn Binding="{Binding Selected}" Header="Sel" Width="40"/>
                <DataGridTextColumn Binding="{Binding Name}" Header="Name" Width="2*"/>
                <DataGridTextColumn Binding="{Binding Id}" Header="Id" Width="2*"/>
                <DataGridTextColumn Binding="{Binding Version}" Header="Installed" Width="*"/>
                <DataGridTextColumn Binding="{Binding Available}" Header="Available" Width="*"/>
                <DataGridTextColumn Binding="{Binding Source}" Header="Source" Width="*"/>
                <DataGridTextColumn Binding="{Binding Status}" Header="Status" Width="*"/>
                <DataGridTemplateColumn Header="Progress" Width="160">
                  <DataGridTemplateColumn.CellTemplate>
                    <DataTemplate><ProgressBar Minimum="0" Maximum="100" IsIndeterminate="{Binding IsIndeterminate}" Value="{Binding Progress}" Height="16"/></DataTemplate>
                  </DataGridTemplateColumn.CellTemplate>
                </DataGridTemplateColumn>
              </DataGrid.Columns>
            </DataGrid>
          </Border>

          <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Stretch" Margin="0,6,0,0">
            <ProgressBar x:Name="ProgWGOverall" Minimum="0" Maximum="1" Value="0" Height="16" Margin="0,0,8,0"/>
            <TextBlock x:Name="TxtWGOverall" VerticalAlignment="Center" Text="—"/>
          </StackPanel>
        </Grid>
      </TabItem>
    </TabControl>

    <!-- Bottom: 1" x 1" buttons (96x96 DIU). Settings left, Exit right -->
    <DockPanel DockPanel.Dock="Bottom" Margin="0,4,0,0">
      <!-- Left / Settings -->
      <StackPanel Orientation="Horizontal" DockPanel.Dock="Left" HorizontalAlignment="Left">
        <Button x:Name="BtnSettings" Width="96" Height="96" Margin="0,0,12,0">
          <StackPanel HorizontalAlignment="Center" VerticalAlignment="Center">
            <TextBlock Text="&#xE713;" FontFamily="Segoe MDL2 Assets" FontSize="28" HorizontalAlignment="Center"/>
            <TextBlock Text="Settings" Margin="0,4,0,0" />
          </StackPanel>
        </Button>
      </StackPanel>

      <!-- Right / Exit -->
      <StackPanel Orientation="Horizontal" DockPanel.Dock="Right" HorizontalAlignment="Right">
        <Button x:Name="BtnExit" Width="96" Height="96" Background="{DynamicResource Danger}" Foreground="White">
          <StackPanel HorizontalAlignment="Center" VerticalAlignment="Center">
            <TextBlock Text="&#xE7E8;" FontFamily="Segoe MDL2 Assets" FontSize="28" HorizontalAlignment="Center"/>
            <TextBlock Text=" " Margin="0,4,0,0" />
          </StackPanel>
        </Button>
      </StackPanel>
    </DockPanel>
  </DockPanel>
</Window>
'@
#endregion

#region Build & wire
$Global:Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$Global:HeaderBar       = $Global:Window.FindName('HeaderBar')
$Global:TxtLog          = $Global:Window.FindName('TxtLog')
$txtAdmin               = $Global:Window.FindName('TxtAdmin')
$btnClearCache          = $Global:Window.FindName('BtnClearCache')
$btnDelCookies          = $Global:Window.FindName('BtnDelCookies')
$btnTemp                = $Global:Window.FindName('BtnTemp')
$btnRecycle             = $Global:Window.FindName('BtnRecycle')
$btnFlushDNS            = $Global:Window.FindName('BtnFlushDNS')
$btnWinsock             = $Global:Window.FindName('BtnWinsock')
$btnSpooler             = $Global:Window.FindName('BtnSpooler')
$btnWU                  = $Global:Window.FindName('BtnWU')
$btnCleanMgr            = $Global:Window.FindName('BtnCleanMgr')
$chkAutoClose           = $Global:Window.FindName('ChkAutoClose')
$Global:GridWinget      = $Global:Window.FindName('GridWinget')
$Global:BtnWGRefresh    = $Global:Window.FindName('BtnWGRefresh')
$Global:BtnWGUpgradeSel = $Global:Window.FindName('BtnWGUpgradeSel')
$Global:BtnWGUpgradeAll = $Global:Window.FindName('BtnWGUpgradeAll')
$Global:ChkWGSilent     = $Global:Window.FindName('ChkWGSilent')
$Global:TxtWGSearch     = $Global:Window.FindName('TxtWGSearch')
$Global:ProgWGOverall   = $Global:Window.FindName('ProgWGOverall')
$Global:TxtWGOverall    = $Global:Window.FindName('TxtWGOverall')
$Global:BtnSettings     = $Global:Window.FindName('BtnSettings')
$Global:BtnExit         = $Global:Window.FindName('BtnExit')

# Admin indicator & drag
if (Test-IsAdmin) { $txtAdmin.Text="Running as Administrator"; $txtAdmin.Foreground='LightGreen' }
else { $txtAdmin.Text="Running as Standard User (upgrades may require elevation)"; $txtAdmin.Foreground='Orange' }
$Global:HeaderBar.Add_MouseLeftButtonDown({ try { $Global:Window.DragMove() } catch {} })

# Winget grid + filter
$Global:GridWinget.ItemsSource = $Global:WingetItems
$Global:WGView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($Global:WingetItems)
$Global:WGView.Filter = {
    if (-not $Global:TxtWGSearch -or [string]::IsNullOrWhiteSpace($Global:TxtWGSearch.Text)) { return $true }
    $q=$Global:TxtWGSearch.Text.Trim().ToLowerInvariant(); $it=$_
    ($it.Name -and $it.Name.ToLowerInvariant().Contains($q)) -or ($it.Id -and $it.Id.ToLowerInvariant().Contains($q))
}
$Global:TxtWGSearch.Add_TextChanged({ $Global:WGView.Refresh() })

# Maintenance buttons
$btnTemp.Add_Click({ if (Confirm-Action "Clear temporary files for user (and system if elevated)?") { Task-ClearTempFiles } })
$btnRecycle.Add_Click({ if (Confirm-Action "Empty the Recycle Bin for the current user? This cannot be undone.") { Task-EmptyRecycleBin } })
$btnFlushDNS.Add_Click({ Task-FlushDNS })
$btnWinsock.Add_Click({ if (Confirm-Action "Reset Winsock? A restart is recommended.") { Task-ResetWinsock } })
$btnSpooler.Add_Click({ if (Confirm-Action "Clear the print spooler queue for all printers on this machine?") { Task-ClearPrintSpooler } })
$btnWU.Add_Click({ if (Confirm-Action "Stop Windows Update services and clear the download cache?") { Task-ClearWUCache } })
$btnCleanMgr.Add_Click({ Task-OpenDiskCleanup })
$btnClearCache.Add_Click({ $auto=[bool]$chkAutoClose.IsChecked; Task-ClearBrowserCache -AutoCloseBrowsers:$auto })
$btnDelCookies.Add_Click({ $auto=[bool]$chkAutoClose.IsChecked; if (Confirm-Action "Delete browser cookies (you'll be signed out). Continue?") { Task-DeleteBrowserCookies -AutoCloseBrowsers:$auto } })

# Updates toolbar
$Global:BtnWGRefresh.Add_Click({ Load-WingetGrid })
$Global:BtnWGUpgradeSel.Add_Click({ $sel=$Global:WingetItems|?{ $_.Selected }; Start-WingetUpgrades -Packages $sel -Silent:([bool]$Global:ChkWGSilent.IsChecked) })
$Global:BtnWGUpgradeAll.Add_Click({ Start-WingetUpgrades -Packages $Global:WingetItems -Silent:([bool]$Global:ChkWGSilent.IsChecked) })

# Exit
$Global:BtnExit.Add_Click({ $Global:Window.Close() })

# Settings dialog — auto-apply on selection
function Show-SettingsDialog {
[xml]$sxaml=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Settings" SizeToContent="WidthAndHeight" WindowStartupLocation="CenterOwner"
        ShowInTaskbar="False" ResizeMode="NoResize" WindowStyle="None" Background="#1A1A1A">
  <Border CornerRadius="12" BorderThickness="1" BorderBrush="#444" Padding="12">
    <DockPanel>
      <Border x:Name="Hdr" DockPanel.Dock="Top" Background="#222" Padding="6" CornerRadius="8">
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <TextBlock Text="Settings" FontWeight="Bold"/>
          <Button x:Name="BtnClose" Grid.Column="1" Content="✕" Background="#555" Foreground="White" Padding="4,1" Margin="6,0,0,0"/>
        </Grid>
      </Border>
      <StackPanel Margin="4,10,4,0" Width="360">
        <TextBlock Text="Theme" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <ComboBox x:Name="CmbTheme" Margin="0,0,0,8" />
      </StackPanel>
    </DockPanel>
  </Border>
</Window>
'@
    $dlg=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $sxaml))
    $hdr=$dlg.FindName('Hdr'); $cmb=$dlg.FindName('CmbTheme'); $btnClose=$dlg.FindName('BtnClose')
    $dlg.Owner=$Global:Window
    if ($Global:Window.Resources['Bg'])    { $dlg.Background=$Global:Window.Resources['Bg'] }
    if ($Global:Window.Resources['Fg'])    { $dlg.Foreground=$Global:Window.Resources['Fg'] }
    if ($Global:Window.Resources['Panel']) { $hdr.Background=$Global:Window.Resources['Panel'] }

    'Earth','Air','Fire','Water' | % { [void]$cmb.Items.Add($_) }
    $cmb.SelectedItem = $Global:CurrentTheme

    $hdr.Add_MouseLeftButtonDown({ try { $dlg.DragMove() } catch {} })
    $btnClose.Add_Click({ $dlg.Close() })

    # Auto-apply on selection change
    $cmb.Add_SelectionChanged({
        $chosen = $cmb.SelectedItem
        if ($chosen) {
            Set-Theme $chosen
            # Keep dialog styled with the new theme as well
            if ($Global:Window.Resources['Bg'])    { $dlg.Background=$Global:Window.Resources['Bg'] }
            if ($Global:Window.Resources['Fg'])    { $dlg.Foreground=$Global:Window.Resources['Fg'] }
            if ($Global:Window.Resources['Panel']) { $hdr.Background=$Global:Window.Resources['Panel'] }
        }
    })

    [void]$dlg.ShowDialog()
}
$Global:BtnSettings.Add_Click({ Show-SettingsDialog })

# On load
$Global:Window.Add_SourceInitialized({
    Set-Theme $Global:CurrentTheme   # Earth by default
    if (Test-IsAdmin) { $txtAdmin.Text="Running as Administrator"; $txtAdmin.Foreground='LightGreen' }
    else { $txtAdmin.Text="Running as Standard User (upgrades may require elevation)"; $txtAdmin.Foreground='Orange' }
    Write-Log "Welcome to SysAdmin Toolkit."; Write-Log "Tip: Auto-close browsers to unlock caches/cookies."
    if (Test-WingetAvailable) { Load-WingetGrid } else { Write-Log "winget.exe not detected; install 'App Installer' from Microsoft Store." 'warn' }
})

[void]$Global:Window.ShowDialog()
