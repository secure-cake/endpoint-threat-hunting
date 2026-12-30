#NOTE: You'll need to use an account with adequate permissions for remote PowerShell access on the remote hosts
$timestamp = Get-Date -Format "yyyyMMdd_HHmm"

#Change these variables to match your desired output directory path
$socket_input_filename  = "C:\path-to-your-output\servers-sockets-$timestamp.csv"
$socket_output_filename = "C:\path-to-your-output\servers-sockets-sorted-lfo-$timestamp.csv"

#Change the "-SearchBase" parameter to match your environment, e.g. "ou=servers,dc=yourdomain,dc=local"
$servers = (Get-ADComputer -Filter {Enabled -eq $true} -SearchBase "ou=servers,dc=test,dc=local").Name

#To manually target a single server, comment out the line above, uncomment the line below and set a HOSTNAME
#$servers = "RTW-W2K22-1"

#This script ignores private/internal IP ranges, so it will not show lateral movement
function IsPrivateIP {
    param([string]$ip)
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

# Collect sockets from all servers in parallel. Process names are resolved on the remote host.
$results = Invoke-Command -ComputerName $servers -ScriptBlock {
    # For established sockets only, change this to: $states = 'Established'
    $states = 'Established', 'SynSent', 'CloseWait', 'TimeWait'

    $procs = @{}
    Get-Process | ForEach-Object { $procs[[int]$_.Id] = $_.ProcessName }

    Get-NetTCPConnection |
        Where-Object { $states -contains [string]$_.State } |
        ForEach-Object {
            [pscustomobject]@{
                LocalAddress  = $_.LocalAddress
                LocalPort     = $_.LocalPort
                RemoteAddress = $_.RemoteAddress
                RemotePort    = $_.RemotePort
                State         = [string]$_.State
                OwningProcess = $_.OwningProcess
                ProcessName   = $procs[[int]$_.OwningProcess]
            }
        }
}

# Remove private/internal remote addresses and export the raw results
$results |
    Where-Object { $_.RemoteAddress -and !(IsPrivateIP $_.RemoteAddress) } |
    Select-Object @{N='ComputerName'; E={$_.PSComputerName}},
                  LocalAddress, LocalPort, RemoteAddress, RemotePort, State, OwningProcess, ProcessName |
    Export-Csv $socket_input_filename -NoTypeInformation

# Import CSV
$all_sockets = Import-Csv $socket_input_filename

# Least-Frequency-of-Occurrence: Stack - RemoteAddress + RemotePort + ProcessName combo
# LocalPort and OwningProcess are samples taken from the first socket in each group
$lfo = $all_sockets |
    Group-Object { "$($_.RemoteAddress.ToLower())|$($_.RemotePort)|$($_.ProcessName.ToLower())" } |
    Select-Object @{N='RemoteAddress';  E={$_.Group[0].RemoteAddress}},
                  @{N='RemotePort';     E={$_.Group[0].RemotePort}},
                  @{N='LocalPort';      E={$_.Group[0].LocalPort}},
                  @{N='ProcessName';    E={$_.Group[0].ProcessName}},
                  @{N='OwningProcess';  E={$_.Group[0].OwningProcess}},
                  @{N='States';         E={($_.Group.State | Sort-Object -Unique) -join ", "}},
                  @{N='MachineCount';   E={@($_.Group.ComputerName | Sort-Object -Unique).Count}},
                  @{N='TotalInstances'; E={$_.Count}},
                  @{N='Computers';      E={($_.Group.ComputerName | Sort-Object -Unique) -join ", "}} |
    Sort-Object MachineCount, TotalInstances

# Uncomment to display results on-screen
#$lfo | Format-Table -AutoSize

# Export, rarest first
$lfo | Export-Csv $socket_output_filename -NoTypeInformation