#Requires -RunAsAdministrator
<#
.SYNOPSIS
    FSLogix GPO Setup — corp.example.com
    Pre-filled for this environment. Just run it — no editing needed.
    Run on the DC (DC01) or any machine with GPMC installed.

    Environment:
      Domain       : corp.example.com
      DC           : DC01
      OU           : OU=RDS Servers,DC=corp,DC=example,DC=com
      Session Hosts: RDS1, RDS2, RDS3, RDS4
      UNC Share    : \\fileserver\FSLogixProfiles
#>

Clear-Host
Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║   FSLogix GPO Setup — corp.example.com          ║" -ForegroundColor Cyan
Write-Host "  ║   RDS Servers OU — 4 Session Hosts               ║" -ForegroundColor Cyan
Write-Host "  ╚══════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""

# ============================================================
#  ALL VALUES PRE-FILLED — DO NOT EDIT
# ============================================================
$GPOName      = "FSLogix - Profile Containers"
$TargetOU     = "OU=RDS Servers,DC=corp,DC=example,DC=com"
$VHDLocation  = "\\fileserver\FSLogixProfiles"
$Domain       = "corp.example.com"
$SessionHosts = @("RDS1", "RDS2", "RDS3", "RDS4")
$VHDSizeMB    = 30720    # 30GB
$RegBase      = "HKLM\SOFTWARE\FSLogix\Profiles"

Write-Host "  Domain       : $Domain" -ForegroundColor White
Write-Host "  OU           : $TargetOU" -ForegroundColor White
Write-Host "  VHD Share    : $VHDLocation" -ForegroundColor White
Write-Host "  Session Hosts: $($SessionHosts -join ', ')" -ForegroundColor White
Write-Host ""

$Confirm = Read-Host "  Confirm and apply? (Y/N)"
if ($Confirm -ne "Y") { Write-Host "  Cancelled." -ForegroundColor Yellow; exit }

# ============================================================
#  STEP 1 — Copy ADMX Templates to SYSVOL Central Store
# ============================================================
Write-Host ""
Write-Host "  [1/5] Copying FSLogix ADMX templates..." -ForegroundColor Yellow

$CentralStore = "\\$Domain\SYSVOL\$Domain\Policies\PolicyDefinitions"

# Try to pull ADMX from each session host until one works
$Copied = $false
foreach ($VM in $SessionHosts) {
    $Source = "\\$VM\C$\Program Files\FSLogix\Apps\PolicyDefinitions"
    if (Test-Path "$Source\fslogix.admx") {
        try {
            New-Item -ItemType Directory -Path "$CentralStore\en-US" -Force | Out-Null
            Copy-Item "$Source\fslogix.admx"        "$CentralStore\fslogix.admx" -Force
            Copy-Item "$Source\en-US\fslogix.adml"  "$CentralStore\en-US\fslogix.adml" -Force
            Write-Host "  [OK] Templates copied from $VM" -ForegroundColor Green
            $Copied = $true
            break
        } catch {
            Write-Host "  [WARN] Couldn't copy from $VM — trying next..." -ForegroundColor Yellow
        }
    }
}

if (-not $Copied) {
    if (Test-Path "$CentralStore\fslogix.admx") {
        Write-Host "  [OK] Templates already in Central Store" -ForegroundColor Green
    } else {
        Write-Host "  [WARN] Could not copy ADMX automatically." -ForegroundColor Yellow
        Write-Host "         Manually copy from any session host:" -ForegroundColor Gray
        Write-Host "         C:\Program Files\FSLogix\Apps\PolicyDefinitions\fslogix.admx" -ForegroundColor Gray
        Write-Host "         to: $CentralStore\" -ForegroundColor Gray
    }
}

# ============================================================
#  STEP 2 — Create GPO
# ============================================================
Write-Host ""
Write-Host "  [2/5] Creating GPO..." -ForegroundColor Yellow

try {
    Import-Module GroupPolicy -ErrorAction Stop
} catch {
    Write-Host "  [FAIL] GroupPolicy module not found." -ForegroundColor Red
    Write-Host "         Install GPMC: Install-WindowsFeature GPMC" -ForegroundColor Gray
    exit 1
}

$GPO = Get-GPO -Name $GPOName -ErrorAction SilentlyContinue
if ($GPO) {
    Write-Host "  [INFO] GPO already exists — updating settings" -ForegroundColor Gray
} else {
    $GPO = New-GPO -Name $GPOName -Comment "FSLogix Profile Containers for RDS Servers OU"
    Write-Host "  [OK] GPO created: $GPOName" -ForegroundColor Green
}

# ============================================================
#  STEP 3 — Write All FSLogix Registry Settings
# ============================================================
Write-Host ""
Write-Host "  [3/5] Writing FSLogix settings to GPO..." -ForegroundColor Yellow

$Settings = @(
    @{ Name="Enabled";                               Value=1;             Type="DWORD"  }
    @{ Name="VHDLocations";                          Value=$VHDLocation;  Type="String" }
    @{ Name="SizeInMBs";                             Value=$VHDSizeMB;    Type="DWORD"  }
    @{ Name="IsDynamic";                             Value=1;             Type="DWORD"  }
    @{ Name="VolumeType";                            Value="VHDX";        Type="String" }
    @{ Name="ConcurrentUserSessions";                Value=3;             Type="DWORD"  }
    @{ Name="PreventLoginWithFailure";               Value=1;             Type="DWORD"  }
    @{ Name="PreventLoginWithTempProfile";           Value=1;             Type="DWORD"  }
    @{ Name="DeleteLocalProfileWhenVHDShouldApply";  Value=1;             Type="DWORD"  }
    @{ Name="FlipFlopProfileDirectoryName";          Value=1;             Type="DWORD"  }
    @{ Name="AccessNetworkAsComputerObject";         Value=1;             Type="DWORD"  }
    @{ Name="LockedRetryCount";                      Value=3;             Type="DWORD"  }
    @{ Name="LockedRetryInterval";                   Value=15;            Type="DWORD"  }
    @{ Name="ReAttachIntervalSeconds";               Value=15;            Type="DWORD"  }
    @{ Name="ReAttachRetryCount";                    Value=3;             Type="DWORD"  }
)

foreach ($S in $Settings) {
    Set-GPRegistryValue -Name $GPOName `
                        -Key $RegBase `
                        -ValueName $S.Name `
                        -Value $S.Value `
                        -Type $S.Type | Out-Null
    Write-Host ("    {0,-45} = {1}" -f $S.Name, $S.Value) -ForegroundColor Green
}

# Exclude local admins — they keep local profiles
Set-GPRegistryValue -Name $GPOName `
    -Key "HKLM\SOFTWARE\FSLogix\Profiles" `
    -ValueName "ExcludeList" `
    -Value "BUILTIN\Administrators" `
    -Type String | Out-Null
Write-Host "    ExcludeList = BUILTIN\Administrators" -ForegroundColor Green

# ============================================================
#  STEP 4 — Link GPO to RDS Servers OU
# ============================================================
Write-Host ""
Write-Host "  [4/5] Linking GPO to OU..." -ForegroundColor Yellow

$Linked = (Get-GPInheritance -Target $TargetOU -ErrorAction SilentlyContinue).GpoLinks |
          Where-Object { $_.DisplayName -eq $GPOName }

if ($Linked) {
    Write-Host "  [OK] GPO already linked to OU" -ForegroundColor Green
} else {
    New-GPLink -Name $GPOName -Target $TargetOU -LinkEnabled Yes | Out-Null
    Write-Host "  [OK] GPO linked to: $TargetOU" -ForegroundColor Green
}

# ============================================================
#  STEP 5 — Force GPUpdate on all 4 Session Hosts
# ============================================================
Write-Host ""
Write-Host "  [5/5] Pushing GPUpdate to all session hosts..." -ForegroundColor Yellow
Write-Host "        (enter admin credentials when prompted)" -ForegroundColor Gray
Write-Host ""

$Cred = Get-Credential -Message "Domain admin credentials for session hosts (EXAMPLE\Administrator)"

foreach ($VM in $SessionHosts) {
    Write-Host "  --> $VM" -ForegroundColor Cyan -NoNewline
    try {
        $Session = New-PSSession -ComputerName $VM -Credential $Cred -ErrorAction Stop
        
        $Result = Invoke-Command -Session $Session -ScriptBlock {
            gpupdate /force | Out-Null
            $reg = Get-ItemProperty "HKLM:\SOFTWARE\FSLogix\Profiles" -ErrorAction SilentlyContinue
            [PSCustomObject]@{
                Enabled      = $reg.Enabled
                VHDLocations = $reg.VHDLocations
                frxsvc       = (Get-Service frxsvc -ErrorAction SilentlyContinue).Status
            }
        }
        Remove-PSSession $Session

        if ($Result.Enabled -eq 1) {
            Write-Host " DONE" -ForegroundColor Green
            Write-Host "         Enabled=$($Result.Enabled) | VHD=$($Result.VHDLocations) | frxsvc=$($Result.frxsvc)" -ForegroundColor DarkGray
        } else {
            Write-Host " GPO NOT YET APPLIED" -ForegroundColor Yellow
            Write-Host "         Run 'gpupdate /force' manually on $VM and recheck" -ForegroundColor Gray
        }
    } catch {
        Write-Host " FAILED — $_" -ForegroundColor Red
        Write-Host "         Try manually: Enter-PSSession -ComputerName $VM" -ForegroundColor Gray
        Write-Host "         Then run: gpupdate /force" -ForegroundColor Gray
    }
}

# ============================================================
#  LIVE TEST
# ============================================================
Write-Host ""
Write-Host "  ══════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  LIVE TEST" -ForegroundColor Cyan
Write-Host "  ══════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Now log a standard domain user (non-admin) into" -ForegroundColor White
Write-Host "  any of the 4 VMs, let the desktop fully load," -ForegroundColor White
Write-Host "  then press Enter here." -ForegroundColor White
Write-Host ""
Read-Host "  Press Enter once test user is logged in"

Write-Host ""
Write-Host "  Checking $VHDLocation for new VHDX..." -ForegroundColor Yellow

$NewVHDX = Get-ChildItem -Path $VHDLocation -Recurse -Filter "*.vhdx" -ErrorAction SilentlyContinue |
           Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-15) }

if ($NewVHDX) {
    Write-Host ""
    Write-Host "  [PASS] FSLogix is working!" -ForegroundColor Green
    foreach ($F in $NewVHDX) {
        Write-Host "    $($F.FullName)  ($([math]::Round($F.Length/1MB,1)) MB)" -ForegroundColor Green
    }
} else {
    $AllVHDX = Get-ChildItem -Path $VHDLocation -Recurse -Filter "*.vhdx" -ErrorAction SilentlyContinue
    if ($AllVHDX) {
        Write-Host "  [INFO] Found existing VHDX files (not new — may be from earlier test):" -ForegroundColor Yellow
        $AllVHDX | ForEach-Object { Write-Host "    $($_.Name) — $($_.LastWriteTime)" -ForegroundColor Gray }
    } else {
        Write-Host "  [FAIL] No VHDX file created. Check:" -ForegroundColor Red
        Write-Host "    1. Test user is NOT a local or domain admin" -ForegroundColor White
        Write-Host "    2. User has write access to \\fileserver\FSLogixProfiles" -ForegroundColor White
        Write-Host "    3. Run on the VM: Get-Service frxsvc" -ForegroundColor White
        Write-Host "    4. Check event log on the VM:" -ForegroundColor White
        Write-Host "       Get-WinEvent -LogName 'Microsoft-FSLogix-Apps/Operational' | Select -First 10" -ForegroundColor Gray
    }
}

Write-Host ""
Write-Host "  ══════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  FSLogix GPO deployment complete — corp.example.com" -ForegroundColor Cyan
Write-Host "  ══════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host ""
