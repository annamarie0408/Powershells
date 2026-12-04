# ================= SETTINGS =================
$UserEmail  = ''        # Leave blank to be prompted
$WhatIf     = $true     # $true = preview only, $false = make changes
$ReportPath = "C:\Temp\GroupCleanup_$((Get-Date).ToString('yyyyMMdd_HHmm')).csv"
# ============================================

if ([string]::IsNullOrWhiteSpace($UserEmail)) {
    $UserEmail = Read-Host 'Enter the user email address'
}

# Make sure the report folder exists
$reportFolder = Split-Path $ReportPath
if (-not (Test-Path $reportFolder)) { New-Item -Path $reportFolder -ItemType Directory | Out-Null }

# Connect to GCC High Exchange Online if not already connected
#Remove the O365USGovGCCHigh if connecting to GCC or Commerical
if (-not (Get-ConnectionInformation | Where-Object State -eq 'Connected')) {
    Connect-ExchangeOnline -ExchangeEnvironmentName O365USGovGCCHigh -ShowBanner:$false
}

$user    = Get-Recipient -Identity $UserEmail -ErrorAction Stop
$dn      = $user.DistinguishedName.Replace("'", "''")
$results = [System.Collections.Generic.List[object]]::new()
$mode    = if ($WhatIf) { 'WhatIf' } else { 'Removed' }

if ($WhatIf) {
    Write-Host "WHATIF MODE: no changes will be made." -ForegroundColor Yellow
} else {
    Write-Host "LIVE MODE: user will be removed from groups." -ForegroundColor Red
}

function Add-Result($Group, $Type, $Action, $Note) {
    $results.Add([pscustomobject]@{
        Group   = $Group.DisplayName
        Address = $Group.PrimarySmtpAddress
        Type    = $Type
        Action  = $Action
        Note    = $Note
    })
}

# 1. Static membership: DLs, mail enabled security groups, M365 groups
Write-Host "Checking static group membership for $($user.PrimarySmtpAddress)..." -ForegroundColor Cyan
$groups = Get-Recipient -Filter "Members -eq '$dn'" -ResultSize Unlimited

foreach ($g in $groups) {
    try {
        if ($g.IsDirSynced) {
            Add-Result $g $g.RecipientTypeDetails 'Skipped' 'Synced from on prem AD. Remove the user in AD.'
            continue
        }

        if ($g.RecipientTypeDetails -eq 'GroupMailbox') {
            $ug = Get-UnifiedGroup -Identity $g.ExternalDirectoryObjectId
            if ($ug.IsMembershipDynamic) {
                Add-Result $g 'M365 Group (Dynamic)' 'Flagged' 'Dynamic membership. Change the rule or the user attributes.'
                continue
            }

            $isOwner = Get-UnifiedGroupLinks -Identity $ug.ExternalDirectoryObjectId -LinkType Owners |
                       Where-Object { $_.ExternalDirectoryObjectId -eq $user.ExternalDirectoryObjectId }

            if ($isOwner) {
                Remove-UnifiedGroupLinks -Identity $ug.ExternalDirectoryObjectId -LinkType Owners -Links $user.PrimarySmtpAddress -Confirm:$false -WhatIf:$WhatIf -ErrorAction Stop
            }
            Remove-UnifiedGroupLinks -Identity $ug.ExternalDirectoryObjectId -LinkType Members -Links $user.PrimarySmtpAddress -Confirm:$false -WhatIf:$WhatIf -ErrorAction Stop

            $note = if ($isOwner) { 'User is also an owner (owner link removed first)' } else { '' }
            Add-Result $g 'M365 Group' $mode $note
        }
        else {
            Remove-DistributionGroupMember -Identity $g.ExternalDirectoryObjectId -Member $user.PrimarySmtpAddress -BypassSecurityGroupManagerCheck -Confirm:$false -WhatIf:$WhatIf -ErrorAction Stop
            Add-Result $g $g.RecipientTypeDetails $mode ''
        }
    }
    catch {
        Add-Result $g $g.RecipientTypeDetails 'Error' $_.Exception.Message
    }
}

# 2. Dynamic distribution groups (report only, never modified)
Write-Host "Checking dynamic distribution groups..." -ForegroundColor Cyan
$ddgs = Get-DynamicDistributionGroup -ResultSize Unlimited
foreach ($d in $ddgs) {
    $hit = Get-DynamicDistributionGroupMember -Identity $d.Guid.ToString() -ResultSize Unlimited |
           Where-Object { $_.Guid -eq $user.Guid }
    if ($hit) {
        Add-Result $d 'Dynamic Distribution Group' 'Flagged' "Filter: $($d.RecipientFilter)"
    }
}

# Output
$results | Sort-Object Action, Type, Group | Format-Table -AutoSize
$results | Export-Csv -Path $ReportPath -NoTypeInformation
Write-Host "Report saved to $ReportPath" -ForegroundColor Green
if ($WhatIf) { Write-Host "Set `$WhatIf = `$false at the top and rerun to apply changes." -ForegroundColor Yellow }
