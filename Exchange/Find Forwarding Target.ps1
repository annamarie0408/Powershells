# FindForwardingTarget.ps1
# Finds any internal mailbox, inbox rule or transport rule that forwards to a given external address.
# Supports GCC (commercial endpoint) and GCC High.

#################### EDIT THESE ####################
$Target      = "Target Email"          # Email address to look up
$Environment = "GCC"                  # "GCC" or "GCCH"
####################################################

# Make sure the module is present
if (-not (Get-Module ExchangeOnlineManagement -ListAvailable)) {
    Write-Host "ExchangeOnlineManagement module not found. Installing for current user..." -ForegroundColor Yellow
    Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force
}
Import-Module ExchangeOnlineManagement

# Connect. GCC uses the commercial endpoint; GCC High needs its own environment name.
Write-Host "Connecting to Exchange Online ($Environment)..." -ForegroundColor Cyan
try {
    if ($Environment -eq "GCCH") {
        Connect-ExchangeOnline -ExchangeEnvironmentName O365USGovGCCHigh -ShowBanner:$false -ErrorAction Stop
    } else {
        Connect-ExchangeOnline -ShowBanner:$false -ErrorAction Stop
    }
} catch {
    Write-Host "Connection failed: $($_.Exception.Message)" -ForegroundColor Red
    return
}

$esc = [regex]::Escape($Target)
$results = [System.Collections.Generic.List[object]]::new()

# Any contact, mail user or guest in the tenant with that address (forwarding can point at these objects)
Write-Host "`nDirectory objects using $Target :" -ForegroundColor Cyan
$objects = Get-Recipient -ResultSize Unlimited -Filter "EmailAddresses -eq 'smtp:$Target'"
if ($objects) {
    $objects | Format-List DisplayName,RecipientTypeDetails,PrimarySmtpAddress
} else {
    Write-Host "  None found."
}

# Pull mailboxes once and reuse
Write-Host "Loading mailboxes..." -ForegroundColor Cyan
$mailboxes = Get-Mailbox -ResultSize Unlimited

# 1. Mailbox forwarding (OWA/admin forwarding setting)
Write-Host "Checking mailbox forwarding..." -ForegroundColor Cyan
foreach ($m in $mailboxes | Where-Object { $_.ForwardingSmtpAddress -or $_.ForwardingAddress }) {
    $fwd = if ($m.ForwardingAddress) { (Get-Recipient $m.ForwardingAddress).PrimarySmtpAddress } else { $m.ForwardingSmtpAddress }
    if ("$fwd" -match $esc) {
        $results.Add([pscustomobject]@{ Source = "Mailbox forwarding"; Mailbox = $m.UserPrincipalName; Detail = "$fwd" })
    }
}

# 2. Inbox rules
$i = 0
foreach ($m in $mailboxes) {
    $i++
    Write-Progress -Activity "Checking inbox rules" -Status $m.UserPrincipalName -PercentComplete (($i / $mailboxes.Count) * 100)
    Get-InboxRule -Mailbox $m.UserPrincipalName -ErrorAction SilentlyContinue | Where-Object {
        (@($_.ForwardTo) + @($_.RedirectTo) + @($_.ForwardAsAttachmentTo)) -match $esc
    } | ForEach-Object {
        $results.Add([pscustomobject]@{ Source = "Inbox rule"; Mailbox = $m.UserPrincipalName; Detail = $_.Name })
    }
}
Write-Progress -Activity "Checking inbox rules" -Completed

# 3. Transport rules
Write-Host "Checking transport rules..." -ForegroundColor Cyan
Get-TransportRule | Where-Object { "$($_.RedirectMessageTo) $($_.BlindCopyTo) $($_.CopyTo) $($_.AddToRecipients)" -match $esc } |
ForEach-Object { $results.Add([pscustomobject]@{ Source = "Transport rule"; Mailbox = "N/A"; Detail = $_.Name }) }

# Output
Write-Host ""
if ($results.Count) {
    $results | Format-Table -AutoSize
    $csv = Join-Path ([Environment]::GetFolderPath("Desktop")) ("Forwarding_" + ($Target -replace '[@\.]','_') + ".csv")
    $results | Export-Csv $csv -NoTypeInformation -Encoding UTF8
    Write-Host "Results saved to $csv" -ForegroundColor Green
} else {
    Write-Host "No server side forwarding to $Target found." -ForegroundColor Green
}

Disconnect-ExchangeOnline -Confirm:$false
