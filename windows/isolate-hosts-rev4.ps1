#IMPORTANT: Consider blocking inbound ports on your Analyst Systems, e.g. 445, 3389, if not needed for investigation!
#IMPORTANT: You must add your Analyst System IP after "-AnalystIPs" or you will block yourself
# Run this from a machine whose IP is in -AnalystIPs, or you will lose the session.

# EXAMPLE - Default allowed port (5985)
#.\Isolate-Hosts.ps1 -ComputerName "PC01","PC02" -AnalystIPs "10.10.5.20"

# EXAMPLE - Add RDP to the allowed list
#.\Isolate-Hosts.ps1 -ComputerName "PC01","PC02" -AnalystIPs "10.10.5.20","10.10.5.21" -AllowedPorts 5985,3389

# EXAMPLE - Just allow port 445
#.\Isolate-Hosts.ps1 -ComputerName "PC01" -AnalystIPs "10.10.5.20" -AllowedPorts 445

# EXAMPLE - Undo the endpoint isolation, restoring original firewall state/rules
#.\Isolate-Hosts.ps1 -ComputerName "PC01" -Undo

param(
    [Parameter(Mandatory = $true)]
    [string[]]$ComputerName,
    [string[]]$AnalystIPs,
    [int[]]$AllowedPorts = @(5985),
    [switch]$Undo
)

if (-not $Undo -and -not $AnalystIPs) {
    throw "-AnalystIPs is required when isolating. Without it the host would be fully locked out."
}

Invoke-Command -ComputerName $ComputerName -ScriptBlock {
    param([string[]]$AnalystIPs, [int[]]$AllowedPorts, [bool]$Undo)

    $ErrorActionPreference = 'Stop'
    $group        = 'Endpoint-Isolation'
    $stateDir     = 'C:\ir-data'
    $ruleState    = Join-Path $stateDir 'disabled-rules.txt'
    $profileState = Join-Path $stateDir 'firewall-profiles.xml'

    if ($Undo) {
        Get-NetFirewallRule -Group $group -ErrorAction SilentlyContinue | Remove-NetFirewallRule

        if (Test-Path $ruleState) {
            $names = Get-Content $ruleState
            if ($names) { Enable-NetFirewallRule -Name $names -ErrorAction SilentlyContinue }
            Remove-Item $ruleState -Force
        }

        # Restore the ORIGINAL profile settings instead of forcing Allow/Allow
        if (Test-Path $profileState) {
            foreach ($p in Import-Clixml $profileState) {
                Set-NetFirewallProfile -Name $p.Name -Enabled $p.Enabled `
                    -DefaultInboundAction $p.DefaultInboundAction `
                    -DefaultOutboundAction $p.DefaultOutboundAction
            }
            Remove-Item $profileState -Force
        }
        else {
            Write-Warning "$env:COMPUTERNAME : no saved profile state found; profile defaults left as they are."
        }

        Write-Host "$env:COMPUTERNAME : isolation removed, original rules and profile settings restored."
        return
    }

    New-Item -Path $stateDir -ItemType Directory -Force | Out-Null

    # Save original state ONLY on the first run, so re-running doesn't overwrite it with the isolated state
    if (-not (Test-Path $ruleState)) {
        Get-NetFirewallRule -Enabled True |
            Where-Object { $_.Group -ne $group } |
            Select-Object -ExpandProperty Name |
            Set-Content $ruleState

        Get-NetFirewallProfile | ForEach-Object {
            [pscustomobject]@{
                Name                  = $_.Name
                Enabled               = "$($_.Enabled)"
                DefaultInboundAction  = "$($_.DefaultInboundAction)"
                DefaultOutboundAction = "$($_.DefaultOutboundAction)"
            }
        } | Export-Clixml $profileState
    }

    # Remove any previous isolation rules (safe to re-run)
    Get-NetFirewallRule -Group $group -ErrorAction SilentlyContinue | Remove-NetFirewallRule

    # 1) Create the allow rules FIRST, so the WinRM session running this script isn't cut off
    foreach ($ip in $AnalystIPs) {
        New-NetFirewallRule -DisplayName "IR-Allow-$ip-In"  -Group $group -Direction Inbound  -Action Allow `
            -RemoteAddress $ip -Protocol TCP -LocalPort  $AllowedPorts | Out-Null
        New-NetFirewallRule -DisplayName "IR-Allow-$ip-Out" -Group $group -Direction Outbound -Action Allow `
            -RemoteAddress $ip -Protocol TCP -RemotePort $AllowedPorts | Out-Null
    }

    # Keep DHCP working so the host doesn't lose its IP lease while isolated
    New-NetFirewallRule -DisplayName 'IR-Allow-DHCP-Out' -Group $group -Direction Outbound -Action Allow `
        -Protocol UDP -LocalPort 68 -RemotePort 67 | Out-Null
    New-NetFirewallRule -DisplayName 'IR-Allow-DHCP-In'  -Group $group -Direction Inbound  -Action Allow `
        -Protocol UDP -LocalPort 68 -RemotePort 67 | Out-Null

    # 2) Disable every other enabled local rule
    Get-NetFirewallRule -Enabled True |
        Where-Object { $_.Group -ne $group } |
        Disable-NetFirewallRule

    # 3) Make sure the firewall is ON and blocks by default
    Set-NetFirewallProfile -Profile Domain, Public, Private -Enabled True `
        -DefaultInboundAction Block -DefaultOutboundAction Block

    # 4) Verify the EFFECTIVE policy; Group Policy can override everything above
    foreach ($p in Get-NetFirewallProfile -PolicyStore ActiveStore) {
        if ("$($p.Enabled)" -eq 'False') {
            Write-Warning "$env:COMPUTERNAME : $($p.Name) profile is DISABLED in effective policy (GPO?)."
        }
        if ("$($p.DefaultOutboundAction)" -ne 'Block' -or "$($p.DefaultInboundAction)" -ne 'Block') {
            Write-Warning "$env:COMPUTERNAME : $($p.Name) effective defaults are In=$($p.DefaultInboundAction) Out=$($p.DefaultOutboundAction) (GPO override?)."
        }
        if ("$($p.AllowLocalFirewallRules)" -eq 'False') {
            Write-Warning "$env:COMPUTERNAME : $($p.Name) profile ignores local rules (GPO). The IR allow rules will NOT apply."
        }
    }

    $gpoRules = Get-NetFirewallRule -PolicyStore RSOP -ErrorAction SilentlyContinue |
        Where-Object { $_.Enabled -eq 'True' -and $_.Action -eq 'Allow' }
    if ($gpoRules) {
        Write-Warning "$env:COMPUTERNAME : $(@($gpoRules).Count) GPO allow rule(s) are still active and cannot be disabled locally."
    }

    Write-Host "$env:COMPUTERNAME : isolated, allowing only TCP $($AllowedPorts -join ',') to/from $($AnalystIPs -join ', ')"

} -ArgumentList $AnalystIPs, $AllowedPorts, $Undo.IsPresent