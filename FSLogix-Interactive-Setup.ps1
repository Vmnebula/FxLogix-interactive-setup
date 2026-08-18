#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Creates and links a Group Policy Object that configures FSLogix Profile
    Containers for a set of Remote Desktop Session Hosts.

.DESCRIPTION
    Runs five steps, each idempotent, so the script is safe to re-run:

      1. Copy the FSLogix ADMX and ADML templates into the SYSVOL Central Store,
         sourcing them from whichever session host has them installed.
      2. Create the GPO, or reuse it if it already exists.
      3. Write the FSLogix profile registry settings into the GPO.
      4. Link the GPO to the target OU.
      5. Force a Group Policy refresh on each session host and report whether the
         settings landed.

    It then waits for you to sign a test user in and checks the profile share for a
    newly created VHDX, so you find out immediately whether the deployment works.

    Run it on a domain controller, or on any machine with the Group Policy
    Management Console installed.

.PARAMETER Domain
    Active Directory DNS domain name, for example corp.example.com.

.PARAMETER TargetOU
    Distinguished name of the OU holding the session hosts, for example
    "OU=RDS Servers,DC=corp,DC=example,DC=com".

.PARAMETER VHDLocation
    UNC path of the share that will hold the profile containers, for example
    \\fileserver\FSLogixProfiles. The share needs Modify for the computer accounts
    or users that will own profiles.

.PARAMETER SessionHosts
    Host names of the session hosts to refresh policy on.

.PARAMETER GPOName
    Name of the GPO to create or update.

.PARAMETER VHDSizeMB
    Maximum size of each dynamically expanding profile container, in megabytes.

.PARAMETER ConcurrentUserSessions
    Number of simultaneous sessions permitted per user.

.EXAMPLE
    .\FSLogix-Interactive-Setup.ps1 `
        -Domain corp.example.com `
        -TargetOU "OU=RDS Servers,DC=corp,DC=example,DC=com" `
        -VHDLocation \\fileserver\FSLogixProfiles `
        -SessionHosts RDS1, RDS2

.NOTES
    Test on a non-production OU first. Step 3 sets PreventLoginWithFailure and
    PreventLoginWithTempProfile, which block sign-in when a container cannot be
    attached. That is the correct behaviour for profile integrity, but it means a
    misconfigured share will stop users logging in rather than silently giving them
    a temporary profile.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Domain,

    [Parameter(Mandatory)]
    [string]$TargetOU,

    [Parameter(Mandatory)]
    [string]$VHDLocation,

    [Parameter(Mandatory)]
    [string[]]$SessionHosts,

    [string]$GPOName = "FSLogix - Profile Containers",

    [int]$VHDSizeMB = 30720,

    [int]$ConcurrentUserSessions = 3
)

$RegBase = "HKLM\SOFTWARE\FSLogix\Profiles"

Clear-Host
Write-Host ""
Write-Host "  FSLogix Profile Container GPO Setup" -ForegroundColor Cyan
Write-Host "  ===================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Domain        : $Domain" -ForegroundColor White
Write-Host "  Target OU     : $TargetOU" -ForegroundColor White
Write-Host "  Profile share : $VHDLocation" -ForegroundColor White
Write-Host "  Session hosts : $($SessionHosts -join ', ')" -ForegroundColor White
Write-Host "  GPO name      : $GPOName" -ForegroundColor White
Write-Host "  Container size: $VHDSizeMB MB" -ForegroundColor White
Write-Host ""

$Confirm = Read-Host "  Confirm and apply? (Y/N)"
if ($Confirm -ne "Y") {
    Write-Host "  Cancelled." -ForegroundColor Yellow
    exit
}

# ============================================================
#  STEP 1 - Copy ADMX templates to the SYSVOL Central Store
# ============================================================
Write-Host ""
Write-Host "  [1/5] Copying FSLogix ADMX templates..." -ForegroundColor Yellow

$CentralStore = "\\$Domain\SYSVOL\$Domain\Policies\PolicyDefinitions"

# Pull the templates from whichever session host has FSLogix installed.
$Copied = $false
foreach ($VM in $SessionHosts) {
    $Source = "\\$VM\C$\Program Files\FSLogix\Apps\PolicyDefinitions"
    if (Test-Path "$Source\fslogix.admx") {
        try {
            New-Item -ItemType Directory -Path "$CentralStore\en-US" -Force | Out-Null
            Copy-Item "$Source\fslogix.admx"       "$CentralStore\fslogix.admx" -Force
            Copy-Item "$Source\en-US\fslogix.adml" "$CentralStore\en-US\fslogix.adml" -Force
            Write-Host "  [OK] Templates copied from $VM" -ForegroundColor Green
            $Copied = $true
            break
        } catch {
            Write-Host "  [WARN] Could not copy from $VM, trying the next host..." -ForegroundColor Yellow
        }
    }
}

if (-not $Copied) {
    if (Test-Path "$CentralStore\fslogix.admx") {
        Write-Host "  [OK] Templates are already in the Central Store" -ForegroundColor Green
    } else {
        Write-Host "  [WARN] Could not copy the ADMX templates automatically." -ForegroundColor Yellow
        Write-Host "         Copy them manually from any session host:" -ForegroundColor Gray
        Write-Host "         C:\Program Files\FSLogix\Apps\PolicyDefinitions\fslogix.admx" -ForegroundColor Gray
        Write-Host "         to: $CentralStore\" -ForegroundColor Gray
    }
}

# ============================================================
#  STEP 2 - Create the GPO
# ============================================================
Write-Host ""
Write-Host "  [2/5] Creating the GPO..." -ForegroundColor Yellow

try {
    Import-Module GroupPolicy -ErrorAction Stop
} catch {
    Write-Host "  [FAIL] The GroupPolicy module is not available." -ForegroundColor Red
    Write-Host "         Install the management console: Install-WindowsFeature GPMC" -ForegroundColor Gray
    exit 1
}

$GPO = Get-GPO -Name $GPOName -ErrorAction SilentlyContinue
if ($GPO) {
    Write-Host "  [INFO] GPO already exists, updating its settings" -ForegroundColor Gray
} else {
    $GPO = New-GPO -Name $GPOName -Comment "FSLogix Profile Containers for $TargetOU"
    Write-Host "  [OK] GPO created: $GPOName" -ForegroundColor Green
}

# ============================================================
#  STEP 3 - Write the FSLogix registry settings into the GPO
# ============================================================
Write-Host ""
Write-Host "  [3/5] Writing FSLogix settings to the GPO..." -ForegroundColor Yellow

$Settings = @(
    @{ Name="Enabled";                              Value=1;                       Type="DWORD"  }
    @{ Name="VHDLocations";                         Value=$VHDLocation;            Type="String" }
    @{ Name="SizeInMBs";                            Value=$VHDSizeMB;              Type="DWORD"  }
    @{ Name="IsDynamic";                            Value=1;                       Type="DWORD"  }
    @{ Name="VolumeType";                           Value="VHDX";                  Type="String" }
    @{ Name="ConcurrentUserSessions";               Value=$ConcurrentUserSessions; Type="DWORD"  }
    @{ Name="PreventLoginWithFailure";              Value=1;                       Type="DWORD"  }
    @{ Name="PreventLoginWithTempProfile";          Value=1;                       Type="DWORD"  }
    @{ Name="DeleteLocalProfileWhenVHDShouldApply"; Value=1;                       Type="DWORD"  }
    @{ Name="FlipFlopProfileDirectoryName";         Value=1;                       Type="DWORD"  }
    @{ Name="AccessNetworkAsComputerObject";        Value=1;                       Type="DWORD"  }
    @{ Name="LockedRetryCount";                     Value=3;                       Type="DWORD"  }
    @{ Name="LockedRetryInterval";                  Value=15;                      Type="DWORD"  }
    @{ Name="ReAttachIntervalSeconds";              Value=15;                      Type="DWORD"  }
    @{ Name="ReAttachRetryCount";                   Value=3;                       Type="DWORD"  }
)

foreach ($S in $Settings) {
    Set-GPRegistryValue -Name $GPOName `
                        -Key $RegBase `
                        -ValueName $S.Name `
                        -Value $S.Value `
                        -Type $S.Type | Out-Null
    Write-Host ("    {0,-45} = {1}" -f $S.Name, $S.Value) -ForegroundColor Green
}

# Local administrators keep their local profiles.
Set-GPRegistryValue -Name $GPOName `
                    -Key $RegBase `
                    -ValueName "ExcludeList" `
                    -Value "BUILTIN\Administrators" `
                    -Type String | Out-Null
Write-Host "    ExcludeList = BUILTIN\Administrators" -ForegroundColor Green

# ============================================================
#  STEP 4 - Link the GPO to the target OU
# ============================================================
Write-Host ""
Write-Host "  [4/5] Linking the GPO to the OU..." -ForegroundColor Yellow

$Linked = (Get-GPInheritance -Target $TargetOU -ErrorAction SilentlyContinue).GpoLinks |
          Where-Object { $_.DisplayName -eq $GPOName }

if ($Linked) {
    Write-Host "  [OK] GPO is already linked to the OU" -ForegroundColor Green
} else {
    New-GPLink -Name $GPOName -Target $TargetOU -LinkEnabled Yes | Out-Null
    Write-Host "  [OK] GPO linked to: $TargetOU" -ForegroundColor Green
}

# ============================================================
#  STEP 5 - Refresh policy on each session host
# ============================================================
Write-Host ""
Write-Host "  [5/5] Refreshing Group Policy on the session hosts..." -ForegroundColor Yellow
Write-Host ""

$Cred = Get-Credential -Message "Domain administrator credentials for the session hosts"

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
            Write-Host " POLICY NOT APPLIED YET" -ForegroundColor Yellow
            Write-Host "         Run 'gpupdate /force' on $VM and check again" -ForegroundColor Gray
        }
    } catch {
        Write-Host " FAILED - $_" -ForegroundColor Red
        Write-Host "         Try manually: Enter-PSSession -ComputerName $VM" -ForegroundColor Gray
        Write-Host "         then run: gpupdate /force" -ForegroundColor Gray
    }
}

# ============================================================
#  Verification
# ============================================================
Write-Host ""
Write-Host "  Verification" -ForegroundColor Cyan
Write-Host "  ============" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Sign a standard domain user, not an administrator, into any" -ForegroundColor White
Write-Host "  session host and let the desktop finish loading." -ForegroundColor White
Write-Host ""
Read-Host "  Press Enter once the test user has signed in"

Write-Host ""
Write-Host "  Checking $VHDLocation for a new container..." -ForegroundColor Yellow

$NewVHDX = Get-ChildItem -Path $VHDLocation -Recurse -Filter "*.vhdx" -ErrorAction SilentlyContinue |
           Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-15) }

if ($NewVHDX) {
    Write-Host ""
    Write-Host "  [PASS] FSLogix is creating profile containers." -ForegroundColor Green
    foreach ($F in $NewVHDX) {
        Write-Host "    $($F.FullName)  ($([math]::Round($F.Length/1MB,1)) MB)" -ForegroundColor Green
    }
} else {
    $AllVHDX = Get-ChildItem -Path $VHDLocation -Recurse -Filter "*.vhdx" -ErrorAction SilentlyContinue
    if ($AllVHDX) {
        Write-Host "  [INFO] Existing containers found, but none created in the last 15 minutes:" -ForegroundColor Yellow
        $AllVHDX | ForEach-Object { Write-Host "    $($_.Name) - $($_.LastWriteTime)" -ForegroundColor Gray }
    } else {
        Write-Host "  [FAIL] No container was created. Check the following:" -ForegroundColor Red
        Write-Host "    1. The test user is neither a local nor a domain administrator" -ForegroundColor White
        Write-Host "    2. The user has write access to $VHDLocation" -ForegroundColor White
        Write-Host "    3. The FSLogix service is running: Get-Service frxsvc" -ForegroundColor White
        Write-Host "    4. The event log on the session host:" -ForegroundColor White
        Write-Host "       Get-WinEvent -LogName 'Microsoft-FSLogix-Apps/Operational' | Select -First 10" -ForegroundColor Gray
    }
}

Write-Host ""
Write-Host "  FSLogix GPO deployment complete for $Domain" -ForegroundColor Cyan
Write-Host ""
