#NOTE: You'll need to use an account with adequate permissions for remote PowerShell and Security log access on your domain controllers
$timestamp = Get-Date -Format "yyyyMMdd_HHmm"

#Change this to match your desired output path (the folder must already exist)
$output_filename = "c:\path-to-your-output\dc-authevents-$timestamp.csv"

# --- Tunable Parameters ---
#Authentication source(s) to hunt for: IP address and/or short hostname (not FQDN)
#Kerberos events (4768, 4769, 4771) only record the IP. NTLM event 4776 only records the hostname.
$sources = @('10.30.1.217', 'TEST01')

#To get ALL of the event IDs below from any source, comment out the line above and uncomment the line below
#$sources = @()

#Adjust the "lookback" window as needed, default is one half-hour
$lookback_window_hours = .5

$eventIDs = @(
    4768   # Kerberos TGT requested
    4769   # Kerberos service ticket requested
    4771   # Kerberos pre-authentication failed
    4776   # NTLM credential validation
    4624   # Successful logon to the DC itself
    4625   # Failed logon to the DC itself
)
# --------------------------

#All domain controllers in the current domain
$dcs = (Get-ADDomainController -Filter *).HostName
#$dcs = "DC01"

$getAll = -not $sources
if ($getAll) { Write-Host "Collecting events from ALL sources, last $lookback_window_hours hours..." }
else         { Write-Host "Collecting events from $($sources -join ', '), last $lookback_window_hours hours..." }

$results = Invoke-Command -ComputerName $dcs -ScriptBlock {
    # Matches the source with or without a "\\" or "::ffff:" prefix or a domain suffix
    $names   = ($using:sources | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $pattern = "^(\\\\)?(::ffff:)?($names)(\..*)?$"

    Get-WinEvent -FilterHashtable @{
        LogName   = 'Security'
        Id        = [int[]]$using:eventIDs   # the cast is required: remoting turns arrays into ArrayLists
        StartTime = (Get-Date).AddHours(-$using:lookback_window_hours)
    } | ForEach-Object {
        # Read the event's named fields
        $d = @{}
        ([xml]$_.ToXml()).Event.EventData.Data | ForEach-Object { $d[$_.Name] = $_.'#text' }

        if ($using:getAll -or $d['IpAddress'] -match $pattern -or $d['WorkstationName'] -match $pattern -or $d['Workstation'] -match $pattern) {
            [pscustomobject]@{
                TimeCreated    = $_.TimeCreated
                Id             = $_.Id
                Result         = $_.KeywordsDisplayNames -join ', '
                SourceIP       = $d['IpAddress']
                SourceHost     = "$($d['WorkstationName'])$($d['Workstation'])"
                User           = $d['TargetUserName']
                Domain         = $d['TargetDomainName']
                ServiceName    = $d['ServiceName']
                LogonType      = $d['LogonType']
                EncryptionType = $d['TicketEncryptionType']
                Status         = if ($d['SubStatus']) { $d['SubStatus'] } else { $d['Status'] }
                Message        = $_.Message -replace '\r?\n', ' '
            }
        }
    }
}

$results |
    Sort-Object TimeCreated |
    Select-Object @{N='DomainController'; E={$_.PSComputerName}}, TimeCreated, Id, Result, SourceIP, SourceHost,
                  User, Domain, ServiceName, LogonType, EncryptionType, Status, Message |
    Export-Csv $output_filename -NoTypeInformation

Write-Host "$(@($results).Count) matching event(s) exported to $output_filename"