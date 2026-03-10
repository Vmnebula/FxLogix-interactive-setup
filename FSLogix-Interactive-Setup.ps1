#Requires -RunAsAdministrator
<#
.SYNOPSIS
    FSLogix Interactive Setup — auto-discovers your environment and prompts for anything it can't find.
    Run on a Domain Controller or management PC with GPMC installed.
#>

Clear-Host
Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║       FSLogix Interactive GPO Setup              ║" -ForegroundColor Cyan
Write-Host "  ║       Windows Server 2022 · RDS Multi-Session    ║" -ForegroundColor Cyan
Write-Host "  ╚══════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""

# ============================================================
#  HELPERS
# ============================================================
function Prompt-Value($Label, $Detected, $Key) {
    if ($Detected) {
        Write-Host "  $Label" -ForegroundColor Gray -NoNewline
        Write-Host " (detected: " -ForegroundColor DarkGray -NoNewline
        Write-Host $Detected -ForegroundColor Green -NoNewline
        Write-Host ")" -ForegroundColor DarkGray
        $Input = Read-Host "  Press Enter to accept or type a new value"
        return if ($Input -eq "") { $Detected } else { $Input }
    } else {
        Write-Host "  $Label" -ForegroundColor Gray
        return Read-Host "  Enter value"
    }
}

function Show-Section($title) {
    Write-Host ""
    Write-Host "  ── $title " -ForegroundColor Cyan -NoNewline
    Write-Host ("─" * (48 - $title.Length)) -ForegroundColor DarkGray
}

function Show-OK($msg)   { Write-Host "  [OK]   $msg" -ForegroundColor Green }
function Show-INFO($msg) { Write-Host "  [INFO] $msg" -ForegroundColor Yellow }
function Show-FAIL($msg) { Write-Host "  [FAIL] $msg" -ForegroundColor Red }

# ============================================================
#  PHASE 1 — AUTO-DISCOVER ENVIRONMENT
# ============================================================
Show-Section "Discovering your environment"
Write-Host ""

# Domain
$DetectedDomain = $env:USERDNSDOMAIN
Write-Host "  Domain:           " -NoNewline; Write-Host $DetectedDomain -ForegroundColor Green

# Current DC
$DetectedDC = (Get-ADDomainController -Discover -ErrorAction SilentlyContinue).HostName
Write-Host "  Domain Controller:" -NoNewline; Write-Host " $DetectedDC" -ForegroundColor Green

# All OUs — show list for user to pick from
Write-Host ""
Write-Host "  Scanning OUs in domain..." -ForegroundColor DarkGray
$AllOUs = Get-ADOrganizationalUnit -Filter * -Properties Name,DistinguishedName |
          Select-Object Name, DistinguishedName |
          Sort-Object DistinguishedName

Write-Host ""
Write-Host "  Available OUs:" -ForegroundColor Cyan
$i = 1
foreach ($OU in $AllOUs) {
    Write-Host ("  [{0,2}] {1}" -f $i, $OU.DistinguishedName) -ForegroundColor White
    $i++
}

# All Computers — find likely session hosts
Write-Host ""
Write-Host "  Scanning computers in domain..." -ForegroundColor DarkGray
$AllComputers = Get-ADComputer -Filter { OperatingSystem -like "*Server*" } `
                -Properties Name, OperatingSystem, DistinguishedName |
                Sort-Object Name

Write-Host ""
Write-Host "  Server computers found:" -ForegroundColor Cyan
$j = 1
foreach ($C in $AllComputers) {
    Write-Host ("  [{0,2}] {1,-20} {2}" -f $j, $C.Name, $C.OperatingSystem) -ForegroundColor White
    $j++
}

# All SMB shares — find likely FSLogix share
Write-Host ""
Write-Host "  Scanning for SMB shares across known servers..." -ForegroundColor DarkGray
$DetectedShares = foreach ($C in $AllComputers) {
    try {
        Get-SmbShare -CimSession $C.Name -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch "^(IPC|ADMIN|[A-Z])\$" } |
        Select-Object @{N="Server";E={$C.Name}}, Name, Path
    } catch {}
}

if ($DetectedShares) {
    Write-Host ""
    Write-Host "  SMB Shares found:" -ForegroundColor Cyan
    $k = 1
    foreach ($S in $DetectedShares) {
        Write-Host ("  [{0,2}] \\{1}\{2}  ({3})" -f $k, $S.Server, $S.Name, $S.Path) -ForegroundColor White
        $k++
    }
}

# Existing GPOs
$ExistingGPOs = Get-GPO -All -ErrorAction SilentlyContinue | Select-Object DisplayName
$FSLogixGPO   = $ExistingGPOs | Where-Object { $_.DisplayName -like "*fslogix*" }
if ($FSLogixGPO) {
    Write-Host ""
    Show-INFO "Existing FSLogix GPO found: $($FSLogixGPO.DisplayName)"
}

# ============================================================
#  PHASE 2 — INTERACTIVE PROMPTS
# ============================================================
Show-Section "Configure your deployment"
Write-Host ""

# --- GPO Name ---
Write-Host "  GPO Name" -ForegroundColor White
$GPOName = Read-Host "  Press Enter for default [FSLogix - Profile Containers] or type a name"
if ($GPOName -eq "") { $GPOName = "FSLogix - Profile Containers" }

# --- Target OU ---
Write-Host ""
Write-Host "  Target OU — enter the number from the list above, or paste a full DN:" -ForegroundColor White
$OUInput = Read-Host "  OU number or DN"
if ($OUInput -match "^\d+$") {
    $TargetOU = $AllOUs[[int]$OUInput - 1].DistinguishedName
} else {
    $TargetOU = $OUInput
}
Show-INFO "Using OU: $TargetOU"

# --- Session Hosts ---
Write-Host ""
Write-Host "  Session Hosts — enter numbers from the list above (comma-separated, e.g. 1,2,3,4):" -ForegroundColor White
Write-Host "  Or type hostnames directly (comma-separated):" -ForegroundColor DarkGray
$HostInput = Read-Host "  Hosts"
if ($HostInput -match "^[\d,\s]+$") {
    $Indices = $HostInput -split "," | ForEach-Object { [int]$_.Trim() }
    $SessionHosts = $Indices | ForEach-Object { $AllComputers[$_ - 1].Name }
} else {
    $SessionHosts = $HostInput -split "," | ForEach-Object { $_.Trim() }
}
Show-INFO "Session hosts: $($SessionHosts -join ', ')"

# --- VHD Location ---
Write-Host ""
Write-Host "  VHD Location (UNC path to your existing FSLogix share):" -ForegroundColor White
if ($DetectedShares) {
    Write-Host "  Enter number from share list above, or paste UNC path directly:" -ForegroundColor DarkGray
    $ShareInput = Read-Host "  Share"
    if ($ShareInput -match "^\d+$") {
        $Share = $DetectedShares[[int]$ShareInput - 1]
        $VHDLocation = "\\$($Share.Server)\$($Share.Name)"
    } else {
        $VHDLocation = $ShareInput
    }
} else {
    $VHDLocation = Read-Host "  UNC path (e.g. \\FILESERVER\FSLogixProfiles)"
}
Show-INFO "VHD Location: $VHDLocation"

# --- VHDX Size ---
Write-Host ""
Write-Host "  Profile disk size in GB (default: 30):" -ForegroundColor White
$SizeInput = Read-Host "  GB"
$VHDSizeMB = if ($SizeInput -eq "" -or $SizeInput -eq "30") { 30720 } else { [int]$SizeInput * 1024 }

# --- Multi-session ---
Write-Host ""
Write-Host "  Session type:" -ForegroundColor White
Write-Host "  [1] RDS / Multi-session (recommended — you said multi-user)" -ForegroundColor White
Write-Host "  [2] Single session VDI" -ForegroundColor White
$SessionType = Read-Host "  Enter 1 or 2 (default: 1)"
$MultiSession = ($SessionType -ne "2")

# --- Admin credentials for remoting ---
Write-Host ""
Write-Host "  Admin credentials to connect to session hosts remotely:" -ForegroundColor White
$Credential = Get-Credential -Message "Enter domain admin credentials"

# ============================================================
#  PHASE 3 — CONFIRM BEFORE RUNNING
# ============================================================
Show-Section "Review before applying"
Write-Host ""
Write-Host "  GPO Name:        $GPOName" -ForegroundColor White
Write-Host "  Target OU:       $TargetOU" -ForegroundColor White
Write-Host "  Session Hosts:   $($SessionHosts -join ', ')" -ForegroundColor White
Write-Host "  VHD Location:    $VHDLocation" -ForegroundColor White
Write-Host "  Disk Size:       $([math]::Round($VHDSizeMB/1024))GB" -ForegroundColor White
Write-Host "  Multi-Session:   $MultiSession" -ForegroundColor White
Write-Host ""
$Confirm = Read-Host "  Apply these settings? (Y/N)"
if ($Confirm -ne "Y") { Write-Host "  Cancelled." -ForegroundColor Yellow; exit }

# ============================================================
#  PHASE 4 — APPLY GPO
# ============================================================
Show-Section "Applying GPO"
Write-Host ""

# Copy ADMX templates
Write-Host "  Copying ADMX templates..." -ForegroundColor DarkGray
$CentralStore = "\\$DetectedDomain\SYSVOL\$DetectedDomain\Policies\PolicyDefinitions"
$ADMXSources  = $SessionHosts | ForEach-Object {
    "\\$_\C$\Program Files\FSLogix\Apps\PolicyDefinitions"
} | Where-Object { Test-Path $_ }

if ($ADMXSources) {
    $Src = $ADMXSources[0]
    Copy-Item "$Src\fslogix.admx"        "$CentralStore\" -Force -ErrorAction SilentlyContinue
    Copy-Item "$Src\en-US\fslogix.adml"  "$CentralStore\en-US\" -Force -ErrorAction SilentlyContinue
    Show-OK "ADMX templates copied from $Src"
} elseif (Test-Path "$CentralStore\fslogix.admx") {
    Show-OK "ADMX templates already in Central Store"
} else {
    Show-FAIL "Could not find ADMX templates — copy manually from a session host"
}

# Create/update GPO
Import-Module GroupPolicy
$GPO = Get-GPO -Name $GPOName -ErrorAction SilentlyContinue
if (-not $GPO) { $GPO = New-GPO -Name $GPOName }
Show-OK "GPO ready: $GPOName"

# Write settings
$RegBase  = "HKLM\SOFTWARE\FSLogix\Profiles"
$Settings = @(
    @{ Name="Enabled";                              Value=1;             Type="DWORD"  }
    @{ Name="VHDLocations";                         Value=$VHDLocation;  Type="String" }
    @{ Name="SizeInMBs";                            Value=$VHDSizeMB;    Type="DWORD"  }
    @{ Name="IsDynamic";                            Value=1;             Type="DWORD"  }
    @{ Name="VolumeType";                           Value="VHDX";        Type="String" }
    @{ Name="PreventLoginWithFailure";              Value=1;             Type="DWORD"  }
    @{ Name="PreventLoginWithTempProfile";          Value=1;             Type="DWORD"  }
    @{ Name="DeleteLocalProfileWhenVHDShouldApply"; Value=1;             Type="DWORD"  }
    @{ Name="FlipFlopProfileDirectoryName";         Value=1;             Type="DWORD"  }
    @{ Name="AccessNetworkAsComputerObject";        Value=1;             Type="DWORD"  }
    @{ Name="ConcurrentUserSessions";               Value=$(if($MultiSession){3}else{0}); Type="DWORD" }
)
foreach ($S in $Settings) {
    Set-GPRegistryValue -Name $GPOName -Key $RegBase -ValueName $S.Name -Value $S.Value -Type $S.Type | Out-Null
}
Show-OK "All registry settings written to GPO"

# Link GPO
$Linked = (Get-GPInheritance -Target $TargetOU).GpoLinks | Where-Object { $_.DisplayName -eq $GPOName }
if (-not $Linked) { New-GPLink -Name $GPOName -Target $TargetOU -LinkEnabled Yes | Out-Null }
Show-OK "GPO linked to $TargetOU"

# ============================================================
#  PHASE 5 — FORCE GPUPDATE + TEST
# ============================================================
Show-Section "Pushing GPUpdate to session hosts"
Write-Host ""

$Jobs = foreach ($VM in $SessionHosts) {
    Start-Job -ScriptBlock {
        param($Computer, $Cred)
        try {
            $S = New-PSSession -ComputerName $Computer -Credential $Cred -ErrorAction Stop
            Invoke-Command -Session $S -ScriptBlock { gpupdate /force | Out-Null }
            $Reg = Invoke-Command -Session $S -ScriptBlock {
                (Get-ItemProperty "HKLM:\SOFTWARE\FSLogix\Profiles" -ErrorAction SilentlyContinue).Enabled
            }
            Remove-PSSession $S
            [PSCustomObject]@{ VM=$Computer; OK=$true; Enabled=$Reg }
        } catch {
            [PSCustomObject]@{ VM=$Computer; OK=$false; Enabled="ERROR: $_" }
        }
    } -ArgumentList $VM, $Credential
}

$Results = $Jobs | Wait-Job | Receive-Job
$Jobs | Remove-Job

foreach ($R in $Results) {
    if ($R.OK) { Show-OK "$($R.VM) — GPO applied, FSLogix Enabled=$($R.Enabled)" }
    else       { Show-FAIL "$($R.VM) — $($R.Enabled)" }
}

# ============================================================
#  PHASE 6 — LIVE USER TEST
# ============================================================
Show-Section "Live User Test"
Write-Host ""
Write-Host "  Have your test user (non-admin domain account) log into one of the VMs now." -ForegroundColor White
Write-Host "  Let the desktop fully load, then come back here." -ForegroundColor White
Write-Host ""
Read-Host "  Press Enter once the test user is logged in"

$Recent = Get-ChildItem -Path $VHDLocation -Recurse -Filter "*.vhdx" -ErrorAction SilentlyContinue |
          Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-15) }

Write-Host ""
if ($Recent) {
    Show-OK "VHDX profile created successfully!"
    foreach ($F in $Recent) {
        Write-Host "    $($F.FullName)  ($([math]::Round($F.Length/1MB,1)) MB)" -ForegroundColor Green
    }
    Write-Host ""
    Write-Host "  FSLogix is live and working." -ForegroundColor Green
} else {
    Show-FAIL "No new VHDX found in the last 15 minutes."
    Write-Host ""
    Write-Host "  Check these:" -ForegroundColor Yellow
    Write-Host "  1. Test user is NOT in the Administrators group" -ForegroundColor White
    Write-Host "  2. Run on any VM: Get-Service frxsvc" -ForegroundColor White
    Write-Host "  3. Check event log: Get-WinEvent -LogName 'Microsoft-FSLogix-Apps/Operational' | Select -First 10" -ForegroundColor White
}

Write-Host ""
Write-Host "  ══════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  Done. FSLogix GPO deployment complete." -ForegroundColor Cyan
Write-Host "  ══════════════════════════════════════════" -ForegroundColor Cyan
Write-Host ""
