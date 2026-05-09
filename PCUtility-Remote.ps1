#Requires -RunAsAdministrator
<#
.SYNOPSIS
    PC Utility Remote Script - Run from any computer via IEX
.DESCRIPTION
    A comprehensive PowerShell utility script that can be executed remotely
    Usage: iex (Invoke-WebRequest -Uri "https://your-domain.com/PCUtility-Remote.ps1").Content
.NOTES
    Author: System Admin
    Version: 1.0
    Requires: PowerShell 5.0+, Administrator privileges
#>

# Check if running as administrator
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]'Administrator')) {
    Write-Host "⚠️  This script requires Administrator privileges!" -ForegroundColor Red
    Write-Host "Requesting elevation..." -ForegroundColor Yellow
    Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ============================================================================
# GLOBAL VARIABLES & CONFIGURATION
# ============================================================================
$script:Version = "1.0"
$script:Title = "PC Utility Dashboard"
$script:SelectedOption = $null

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

function Write-ColorOutput {
    param(
        [string]$Message,
        [System.ConsoleColor]$Color = "White"
    )
    Write-Host $Message -ForegroundColor $Color
}

function Get-SystemInfo {
    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $memory = Get-CimInstance Win32_ComputerSystem
    $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
    
    return @{
        ComputerName = $env:COMPUTERNAME
        OS = $os.Caption
        Version = $os.Version
        Build = $os.BuildNumber
        CPUName = $cpu.Name
        CPUCores = $cpu.NumberOfCores
        CPUThreads = $cpu.NumberOfLogicalProcessors
        TotalMemory = [math]::Round($memory.TotalPhysicalMemory / 1GB, 2)
        FreeMemory = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB, 2)
        TotalDisk = [math]::Round($disk.Size / 1GB, 2)
        FreeDisk = [math]::Round($disk.FreeSpace / 1GB, 2)
        DiskUsagePercent = [math]::Round(((($disk.Size - $disk.FreeSpace) / $disk.Size) * 100), 2)
        LastBootTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
        SystemUptime = ((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).Days
    }
}

function Get-NetworkInfo {
    $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -eq 'Up'
    
    $info = @()
    foreach ($adapter in $adapters) {
        $ipConfig = Get-NetIPAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
        $gateway = Get-NetRoute -InterfaceIndex $adapter.InterfaceIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Select-Object -First 1
        
        $info += @{
            Adapter = $adapter.Name
            Status = $adapter.Status
            IP = $ipConfig.IPAddress
            Gateway = $gateway.NextHop
            MAC = $adapter.MacAddress
            Speed = $adapter.LinkSpeed
        }
    }
    return $info
}

function Get-DiskInfo {
    $drives = Get-CimInstance Win32_LogicalDisk | Where-Object DriveType -eq 3
    $diskInfo = @()
    
    foreach ($drive in $drives) {
        $used = [math]::Round(($drive.Size - $drive.FreeSpace) / 1GB, 2)
        $total = [math]::Round($drive.Size / 1GB, 2)
        $free = [math]::Round($drive.FreeSpace / 1GB, 2)
        $percent = [math]::Round(((($drive.Size - $drive.FreeSpace) / $drive.Size) * 100), 2)
        
        $diskInfo += @{
            Drive = $drive.Name
            Total = "$total GB"
            Used = "$used GB"
            Free = "$free GB"
            Usage = "$percent%"
        }
    }
    return $diskInfo
}

function Get-ProcessInfo {
    return Get-Process | Sort-Object WorkingSet -Descending | 
           Select-Object @{N='Name';E={$_.ProcessName}}, @{N='Memory(MB)';E={[math]::Round($_.WorkingSet/1MB, 2)}}, @{N='CPU(%)';E={$_.CPU}} -First 15
}

function Get-InstalledSoftware {
    $software = @()
    $paths = @(
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    
    foreach ($path in $paths) {
        $software += Get-ItemProperty $path -ErrorAction SilentlyContinue | 
            Where-Object DisplayName | 
            Select-Object @{N='Name';E={$_.DisplayName}}, @{N='Version';E={$_.DisplayVersion}} -ErrorAction SilentlyContinue
    }
    
    return $software | Sort-Object Name -Unique | Select-Object -First 50
}

function Get-WindowsUpdateStatus {
    try {
        $updates = Get-HotFix -ErrorAction SilentlyContinue | Sort-Object InstalledOn -Descending | Select-Object @{N='KB';E={$_.HotFixID}}, @{N='Installed';E={$_.InstalledOn}}, @{N='Description';E={$_.Description}} -First 10
        return $updates
    } catch {
        return @{Error = "Unable to retrieve updates"}
    }
}

function Get-FirewallStatus {
    try {
        $profiles = Get-NetFirewallProfile -ErrorAction SilentlyContinue
        $fw = @()
        foreach ($profile in $profiles) {
            $fw += @{
                Profile = $profile.Name
                Status = if ($profile.Enabled) { "Enabled ✓" } else { "Disabled ✗" }
            }
        }
        return $fw
    } catch {
        return @{Error = "Unable to retrieve firewall status"}
    }
}

function Get-AntivirusStatus {
    try {
        $av = Get-CimInstance -Namespace "root\SecurityCenter2" -ClassName AntivirusProduct -ErrorAction SilentlyContinue
        if ($av) {
            return @{
                Name = $av.displayName
                State = if ($av.productState -eq 266256) { "Active ✓" } else { "Inactive ✗" }
            }
        } else {
            return @{Status = "No antivirus detected"}
        }
    } catch {
        return @{Error = "Unable to check antivirus"}
    }
}

function Invoke-DiskCleanup {
    Write-ColorOutput "`n🧹 Cleaning temporary files..." "Yellow"
    
    $tempPaths = @(
        "$env:TEMP\*",
        "$env:SystemRoot\Temp\*",
        "$env:LOCALAPPDATA\Temp\*"
    )
    
    $cleanedSize = 0
    $cleanedCount = 0
    
    foreach ($path in $tempPaths) {
        try {
            $items = Get-ChildItem -Path $path -ErrorAction SilentlyContinue -Force -Recurse | 
                     Where-Object LastWriteTime -lt (Get-Date).AddDays(-7)
            
            foreach ($item in $items) {
                try {
                    if ($item.PSIsContainer) {
                        Remove-Item -Path $item.FullName -Force -Recurse -ErrorAction SilentlyContinue
                    } else {
                        $cleanedSize += $item.Length
                        Remove-Item -Path $item.FullName -Force -ErrorAction SilentlyContinue
                    }
                    $cleanedCount++
                } catch { }
            }
        } catch { }
    }
    
    Write-ColorOutput "✓ Cleaned $cleanedCount files (~$([math]::Round($cleanedSize/1MB, 2)) MB)" "Green"
}

function Clear-BrowserCache {
    Write-ColorOutput "`n🌐 Clearing browser caches..." "Yellow"
    
    $browsers = @(
        @{Name = "Chrome"; Path = "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Cache*"},
        @{Name = "Edge"; Path = "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Cache*"},
        @{Name = "Firefox"; Path = "$env:LOCALAPPDATA\Mozilla\Firefox\Profiles\*\cache2*"}
    )
    
    foreach ($browser in $browsers) {
        try {
            $paths = Get-ChildItem -Path $browser.Path -ErrorAction SilentlyContinue -Force
            Remove-Item -Path $paths.FullName -Force -Recurse -ErrorAction SilentlyContinue
            Write-ColorOutput "✓ $($browser.Name) cache cleared" "Green"
        } catch {
            Write-ColorOutput "⚠️  Could not clear $($browser.Name) cache" "Yellow"
        }
    }
}

function Restart-ExplorerService {
    Write-ColorOutput "`n🔄 Restarting Windows Explorer..." "Yellow"
    try {
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        Start-Process explorer.exe
        Write-ColorOutput "✓ Windows Explorer restarted" "Green"
    } catch {
        Write-ColorOutput "✗ Failed to restart Explorer" "Red"
    }
}

function Disable-StartupPrograms {
    Write-ColorOutput "`n🚀 Disabling unnecessary startup programs..." "Yellow"
    
    $bloatware = @(
        "OneDrive",
        "CCleaner",
        "Skype"
    )
    
    $startup = Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue
    $disabled = 0
    
    foreach ($program in $bloatware) {
        $item = $startup | Where-Object Name -like "*$program*"
        if ($item) {
            try {
                Remove-Item -Path $item.Location -ErrorAction SilentlyContinue
                Write-ColorOutput "✓ Disabled $($item.Name)" "Green"
                $disabled++
            } catch { }
        }
    }
    
    Write-ColorOutput "✓ Disabled $disabled startup programs" "Green"
}

function Optimize-Services {
    Write-ColorOutput "`n⚙️  Optimizing Windows services..." "Yellow"
    
    $servicesToDisable = @(
        "DiagTrack",
        "dmwappushservice",
        "MapsBroker",
        "lfsvc"
    )
    
    $disabled = 0
    foreach ($service in $servicesToDisable) {
        try {
            Set-Service -Name $service -StartupType Disabled -ErrorAction SilentlyContinue
            Write-ColorOutput "✓ Disabled $service" "Green"
            $disabled++
        } catch { }
    }
    
    Write-ColorOutput "✓ Optimized $disabled services" "Green"
}

function Get-SystemHealth {
    $sysInfo = Get-SystemInfo
    
    Write-ColorOutput "`n╔════════════════════════════════════════════════════════════╗" "Cyan"
    Write-ColorOutput "║          SYSTEM HEALTH REPORT                               ║" "Cyan"
    Write-ColorOutput "╚════════════════════════════════════════════════════════════╝" "Cyan"
    
    Write-ColorOutput "`n📊 SYSTEM INFORMATION:"
    Write-Host "   Computer: " -NoNewline; Write-ColorOutput $sysInfo.ComputerName "Green"
    Write-Host "   OS: " -NoNewline; Write-ColorOutput "$($sysInfo.OS) (Build $($sysInfo.Build))" "Green"
    Write-Host "   Uptime: " -NoNewline; Write-ColorOutput "$($sysInfo.SystemUptime) days" "Green"
    Write-Host "   Last Boot: " -NoNewline; Write-ColorOutput $sysInfo.LastBootTime "Green"
    
    Write-ColorOutput "`n💻 HARDWARE:"
    Write-Host "   CPU: " -NoNewline; Write-ColorOutput "$($sysInfo.CPUName) ($($sysInfo.CPUCores) cores, $($sysInfo.CPUThreads) threads)" "Green"
    Write-Host "   RAM: " -NoNewline; Write-ColorOutput "$($sysInfo.TotalMemory) GB (Free: $([math]::Round($sysInfo.FreeMemory/1024, 2)) GB)" "Green"
    
    Write-ColorOutput "`n💾 STORAGE:"
    $diskInfo = Get-DiskInfo
    foreach ($disk in $diskInfo) {
        $color = if ([int]$disk.Usage.TrimEnd('%') -gt 80) { "Red" } else { "Green" }
        Write-Host "   $($disk.Drive): " -NoNewline; Write-ColorOutput "$($disk.Used)/$($disk.Total) ($($disk.Usage) used)" $color
    }
    
    Write-ColorOutput "`n🌐 NETWORK:"
    $networkInfo = Get-NetworkInfo
    foreach ($nic in $networkInfo) {
        Write-Host "   $($nic.Adapter): " -NoNewline; Write-ColorOutput "$($nic.IP) ($($nic.Speed))" "Green"
    }
    
    Write-ColorOutput "`n🛡️  SECURITY:"
    $firewall = Get-FirewallStatus
    foreach ($fw in $firewall) {
        $color = if ($fw.Status -like "*Enabled*") { "Green" } else { "Red" }
        Write-Host "   $($fw.Profile): " -NoNewline; Write-ColorOutput $fw.Status $color
    }
    
    $av = Get-AntivirusStatus
    if ($av.State) {
        $color = if ($av.State -like "*Active*") { "Green" } else { "Red" }
        Write-Host "   Antivirus: " -NoNewline; Write-ColorOutput "$($av.Name) - $($av.State)" $color
    }
    
    Write-ColorOutput "`n📈 TOP PROCESSES (by memory):"
    $processes = Get-ProcessInfo
    foreach ($proc in $processes | Select-Object -First 5) {
        Write-Host "   $($proc.Name): " -NoNewline; Write-ColorOutput "$($proc.'Memory(MB)') MB" "Yellow"
    }
}

# ============================================================================
# MAIN MENU
# ============================================================================

function Show-Menu {
    Clear-Host
    Write-ColorOutput "`n╔════════════════════════════════════════════════════════════╗" "Cyan"
    Write-ColorOutput "║          🔧 PC UTILITY DASHBOARD v$script:Version" -NoNewline "Cyan"
    Write-ColorOutput "                              ║" "Cyan"
    Write-ColorOutput "║          Remote PowerShell Utility Script                  ║" "Cyan"
    Write-ColorOutput "╚════════════════════════════════════════════════════════════╝" "Cyan"
    
    Write-ColorOutput "`n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Yellow"
    Write-ColorOutput "📋 MAIN MENU" "Yellow"
    Write-ColorOutput "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Yellow"
    
    Write-Host "`n 1. " -NoNewline; Write-ColorOutput "System Health Report" "Green"
    Write-Host " 2. " -NoNewline; Write-ColorOutput "View Installed Software" "Green"
    Write-Host " 3. " -NoNewline; Write-ColorOutput "View Processes" "Green"
    Write-Host " 4. " -NoNewline; Write-ColorOutput "View Network Info" "Green"
    Write-Host " 5. " -NoNewline; Write-ColorOutput "View Disk Info" "Green"
    
    Write-ColorOutput "`n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Yellow"
    Write-ColorOutput "🔧 SYSTEM OPTIMIZATION" "Yellow"
    Write-ColorOutput "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Yellow"
    
    Write-Host "`n 6. " -NoNewline; Write-ColorOutput "Clean Temporary Files" "Magenta"
    Write-Host " 7. " -NoNewline; Write-ColorOutput "Clear Browser Cache" "Magenta"
    Write-Host " 8. " -NoNewline; Write-ColorOutput "Restart Windows Explorer" "Magenta"
    Write-Host " 9. " -NoNewline; Write-ColorOutput "Disable Startup Programs" "Magenta"
    Write-Host "10. " -NoNewline; Write-ColorOutput "Optimize Services" "Magenta"
    
    Write-ColorOutput "`n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Yellow"
    Write-ColorOutput "🛡️  SECURITY & UPDATES" "Yellow"
    Write-ColorOutput "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Yellow"
    
    Write-Host "`n11. " -NoNewline; Write-ColorOutput "Check Windows Updates" "Cyan"
    Write-Host "12. " -NoNewline; Write-ColorOutput "View Firewall Status" "Cyan"
    Write-Host "13. " -NoNewline; Write-ColorOutput "View Antivirus Status" "Cyan"
    
    Write-ColorOutput "`n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Red"
    Write-Host "`n14. " -NoNewline; Write-ColorOutput "Run All Optimizations" "Red"
    Write-Host "15. " -NoNewline; Write-ColorOutput "Exit" "Red"
    
    Write-ColorOutput "`n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "Yellow"
}

function Process-MenuChoice {
    param([string]$Choice)
    
    switch ($Choice) {
        "1" { Get-SystemHealth; Read-Host "`nPress Enter to continue" }
        
        "2" {
            Write-ColorOutput "`n📦 INSTALLED SOFTWARE:`n" "Yellow"
            $software = Get-InstalledSoftware | Format-Table -AutoSize
            Write-Host $software
            Read-Host "`nPress Enter to continue"
        }
        
        "3" {
            Write-ColorOutput "`n⚙️  TOP PROCESSES:`n" "Yellow"
            Get-ProcessInfo | Format-Table -AutoSize
            Read-Host "`nPress Enter to continue"
        }
        
        "4" {
            Write-ColorOutput "`n🌐 NETWORK INFORMATION:`n" "Yellow"
            Get-NetworkInfo | Format-Table -AutoSize
            Read-Host "`nPress Enter to continue"
        }
        
        "5" {
            Write-ColorOutput "`n💾 DISK INFORMATION:`n" "Yellow"
            Get-DiskInfo | Format-Table -AutoSize
            Read-Host "`nPress Enter to continue"
        }
        
        "6" { Invoke-DiskCleanup; Read-Host "`nPress Enter to continue" }
        "7" { Clear-BrowserCache; Read-Host "`nPress Enter to continue" }
        "8" { Restart-ExplorerService; Read-Host "`nPress Enter to continue" }
        "9" { Disable-StartupPrograms; Read-Host "`nPress Enter to continue" }
        "10" { Optimize-Services; Read-Host "`nPress Enter to continue" }
        
        "11" {
            Write-ColorOutput "`n📥 WINDOWS UPDATES:`n" "Yellow"
            Get-WindowsUpdateStatus | Format-Table -AutoSize
            Read-Host "`nPress Enter to continue"
        }
        
        "12" {
            Write-ColorOutput "`n🔥 FIREWALL STATUS:`n" "Yellow"
            Get-FirewallStatus | Format-Table -AutoSize
            Read-Host "`nPress Enter to continue"
        }
        
        "13" {
            Write-ColorOutput "`n🛡️  ANTIVIRUS STATUS:`n" "Yellow"
            Get-AntivirusStatus | Format-Table -AutoSize
            Read-Host "`nPress Enter to continue"
        }
        
        "14" {
            Write-ColorOutput "`n🚀 RUNNING ALL OPTIMIZATIONS..." "Red"
            Invoke-DiskCleanup
            Clear-BrowserCache
            Disable-StartupPrograms
            Optimize-Services
            Restart-ExplorerService
            Write-ColorOutput "`n✓ All optimizations complete!" "Green"
            Read-Host "`nPress Enter to continue"
        }
        
        "15" {
            Write-ColorOutput "`nThank you for using PC Utility Dashboard!" "Green"
            exit
        }
        
        default {
            Write-ColorOutput "`n✗ Invalid option. Please try again." "Red"
            Read-Host "Press Enter to continue"
        }
    }
}

# ============================================================================
# MAIN EXECUTION LOOP
# ============================================================================

while ($true) {
    Show-Menu
    Write-Host "`nEnter your choice (1-15): " -NoNewline
    $choice = Read-Host
    Process-MenuChoice $choice
}
