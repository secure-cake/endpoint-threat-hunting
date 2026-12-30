#NOTE: You'll need to use an account with adequate permissions for remote PowerShell access on the remote hosts
$timestamp = Get-Date -Format "yyyyMMdd_HHmm"

#Change to match your desired output path
$dns_input_filename  = "C:\cases\threathunt-case-1\servers-dns-$timestamp.csv"
$dns_output_filename = "C:\cases\threathunt-case-1\servers-dns-sorted-lfo-$timestamp.csv"

#Change the "-SearchBase" parameter to match your environment, e.g. "ou=servers,dc=yourdomain,dc=local"
$servers = (Get-ADComputer -Filter {Enabled -eq $true} -SearchBase "ou=servers,dc=test,dc=local").Name

#To manually target a single server, comment out the line above, uncomment the line below and set a HOSTNAME
#$servers = "RTW-W2K22-1"

# Private IP ranges to exclude
function IsPrivateIP {
    param([string]$ip)

    # DNS data can also be a hostname (CNAME, PTR, SRV...). Only test values that are IP addresses,
    # so names such as "0.pool.ntp.org" or "fd-example.cdn.net" are not excluded by mistake.
    if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -and $ip -notmatch ':') { return $false }

    $private = @(
        '^10\.',                          # 10.0.0.0/8
        '^172\.(1[6-9]|2[0-9]|3[0-1])\.', # 172.16.0.0/12
        '^192\.168\.',                    # 192.168.0.0/16
        '^169\.254\.',                    # IPv4 link-local
        '^127\.',                         # IPv4 loopback
        '^0\.',                           # IPv4 unspecified
        '^::1$',                          # IPv6 loopback
        '^::$',                           # IPv6 unspecified
        '^fe80:',                         # IPv6 link-local
        '^f[cd]'                          # IPv6 unique local
    )
    foreach ($pattern in $private) {
        if ($ip -match $pattern) { return $true }
    }
    return $false
}

# Collect the DNS client cache from all servers in parallel
$results = Invoke-Command -ComputerName $servers -ScriptBlock {
    $types = @{ 1='A'; 2='NS'; 5='CNAME'; 6='SOA'; 12='PTR'; 15='MX'; 28='AAAA'; 33='SRV' }

    Get-DnsClientCache | ForEach-Object {
        $type = [int]$_.Type
        [pscustomobject]@{
            Entry      = $_.Entry
            RecordName = $_.Name
            RecordType = if ($types.ContainsKey($type)) { $types[$type] } else { $type }
            Data       = $_.Data
            TTL        = $_.TimeToLive
            DataLength = $_.DataLength
        }
    }
}

# Remove empty and private/internal records and export the raw results
$results |
    Where-Object { $_.Data -and !(IsPrivateIP $_.Data) } |
    Select-Object @{N='ComputerName'; E={$_.PSComputerName}},
                  Entry, RecordName, RecordType, Data, TTL, DataLength |
    Export-Csv $dns_input_filename -NoTypeInformation

# Import CSV
$all_dns = Import-Csv $dns_input_filename

# Least-Frequency-of-Occurrence: Stack - Entry + Data combo
# RecordName, RecordType and TTL are samples taken from the first record in each group
$lfo = $all_dns |
    Group-Object { "$($_.Entry.ToLower())|$($_.Data.ToLower())" } |
    Select-Object @{N='Entry';          E={$_.Group[0].Entry}},
                  @{N='RecordName';     E={$_.Group[0].RecordName}},
                  @{N='RecordType';     E={$_.Group[0].RecordType}},
                  @{N='Data';           E={$_.Group[0].Data}},
                  @{N='TTL';            E={$_.Group[0].TTL}},
                  @{N='MachineCount';   E={@($_.Group.ComputerName | Sort-Object -Unique).Count}},
                  @{N='TotalInstances'; E={$_.Count}},
                  @{N='Computers';      E={($_.Group.ComputerName | Sort-Object -Unique) -join ", "}} |
    Sort-Object MachineCount, TotalInstances

# Uncomment to display results on-screen
#$lfo | Format-Table -AutoSize

# Export, rarest first
$lfo | Export-Csv $dns_output_filename -NoTypeInformation