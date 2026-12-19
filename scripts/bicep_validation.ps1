function Get-BicepParameter {
    param([hashtable] $Parameters, [string] $Name, $Default = $null)
    if (-not $Parameters.ContainsKey($Name)) {
        return $Default
    }
    if (-not $Parameters[$Name].ContainsKey('value')) {
        throw "Parameter '$Name' must have a resolved value; external references are not supported by this deployment helper."
    }
    return $Parameters[$Name].value
}

function Assert-RealGuid {
    param([string] $Value, [string] $Description)
    $parsed = [guid]::Empty
    if (-not [guid]::TryParse($Value, [ref] $parsed) -or $parsed -eq [guid]::Empty) {
        throw "$Description must be a nonzero GUID."
    }
}

function Assert-TargetName {
    param([string] $Value, [string] $Description)
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -match '[/\\]' -or $Value -match '^(?i:replace-me|replace-with)') {
        throw "$Description must be a real resource name without path separators."
    }
}

function Assert-SafeResourceSegment {
    param([string] $Value, [string] $Description)
    Assert-TargetName $Value $Description
    if ($Value -in @('.', '..') -or $Value -match '[\\%?#\x00-\x1f\x7f]') {
        throw "$Description cannot contain path traversal, URI delimiters, backslashes, or control characters."
    }
}

function Test-BicepDeploymentParameters {
    param([hashtable] $Parameters, [string] $SubscriptionId)

    Assert-RealGuid $SubscriptionId 'Monitoring subscription ID'
    $adminId = Get-BicepParameter $Parameters 'grafanaAdminObjectId'
    Assert-RealGuid $adminId 'Grafana administrator object ID'
    $namePrefix = [string](Get-BicepParameter $Parameters 'namePrefix' 'ai-observe')
    if ($namePrefix -cnotmatch '^[a-z][a-z0-9-]{0,18}[a-z0-9]$') {
        throw 'namePrefix must be 2-20 lowercase letters, digits or hyphens, beginning with a letter and ending with a letter or digit.'
    }
    $email = [string](Get-BicepParameter $Parameters 'notificationEmail')
    if ($email -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$' -or $email -match '(?i)\.invalid$') {
        throw 'notificationEmail must be a real alert recipient.'
    }

    $secureWebhook = Get-BicepParameter $Parameters 'notificationSecureWebhook'
    if ($null -ne $secureWebhook) {
        $serviceUri = [string]$secureWebhook.serviceUri
        $uri = $null
        if (-not [uri]::TryCreate($serviceUri, [UriKind]::Absolute, [ref] $uri) -or $uri.Scheme -ine 'https' -or
            -not $uri.Host -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or $serviceUri -match '\s' -or
            $serviceUri -match '[?#\\]') {
            throw 'notificationSecureWebhook.serviceUri must be HTTPS with a host and no credentials, query, fragment, or whitespace.'
        }
        Assert-RealGuid $secureWebhook.objectId 'notificationSecureWebhook.objectId'
        Assert-RealGuid $secureWebhook.tenantId 'notificationSecureWebhook.tenantId'
        if ([string]::IsNullOrWhiteSpace([string]$secureWebhook.identifierUri)) {
            throw 'notificationSecureWebhook.identifierUri must identify the receiver Entra application.'
        }
    }

    $accounts = @(Get-BicepParameter $Parameters 'monitoredAccounts' @())
    $workspaces = @(Get-BicepParameter $Parameters 'existingTelemetryWorkspaces' @())
    $accountIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $workspaceIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($target in $accounts) {
        Assert-RealGuid $target.subscriptionId 'Account subscription ID'
        Assert-TargetName $target.resourceGroup 'Account resource group'
        if ($target.resourceGroup -in @('.', '..') -or $target.resourceGroup -match '[\\%?#\x00-\x1f\x7f]') {
            throw 'Account resource group cannot contain path traversal, URI delimiters, backslashes, or control characters.'
        }
        Assert-TargetName $target.name 'Account name'
        $id = "/subscriptions/$($target.subscriptionId)/resourceGroups/$($target.resourceGroup)/providers/Microsoft.CognitiveServices/accounts/$($target.name)"
        if (-not $accountIds.Add($id)) {
            throw "Monitored account is listed more than once: $id"
        }
        foreach ($deployment in @($target.ptuDeployments)) {
            Assert-TargetName $deployment 'PTU deployment name'
        }
    }
    foreach ($target in $workspaces) {
        Assert-RealGuid $target.subscriptionId 'Telemetry workspace subscription ID'
        Assert-TargetName $target.resourceGroup 'Telemetry workspace resource group'
        Assert-TargetName $target.name 'Telemetry workspace name'
        $id = "/subscriptions/$($target.subscriptionId)/resourceGroups/$($target.resourceGroup)/providers/Microsoft.OperationalInsights/workspaces/$($target.name)"
        if (-not $workspaceIds.Add($id)) {
            throw "Telemetry workspace is listed more than once: $id"
        }
    }

    foreach ($parameterName in @('grafanaViewerPrincipals', 'telemetryPublisherPrincipals')) {
        $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($principal in @(Get-BicepParameter $Parameters $parameterName @())) {
            Assert-RealGuid $principal.principalId "$parameterName principal ID"
            if ($principal.principalType -cnotin @('User', 'Group', 'ServicePrincipal')) {
                throw "$parameterName principalType must be User, Group, or ServicePrincipal."
            }
            if (-not $seen.Add($principal.principalId)) {
                throw "$parameterName contains a duplicate principal."
            }
        }
    }

    foreach ($parameterName in @('foundryDashboardAccount', 'ptuDashboardAccount')) {
        $target = Get-BicepParameter $Parameters $parameterName
        if ($null -eq $target) {
            continue
        }
        Assert-RealGuid $target.subscriptionId "$parameterName subscription ID"
        Assert-TargetName $target.resourceGroup "$parameterName resource group"
        Assert-TargetName $target.name "$parameterName account"
        if ($target.region -notmatch '^[A-Za-z0-9-]+$' -or $target.deployment -notmatch '^([A-Za-z0-9_.-]+|\*)$' -or $target.deployment -match '^(?i:replace-me|replace-with)') {
            throw "$parameterName needs a real Azure region and a deployment name or *."
        }
        $id = "/subscriptions/$($target.subscriptionId)/resourceGroups/$($target.resourceGroup)/providers/Microsoft.CognitiveServices/accounts/$($target.name)"
        if (-not $accountIds.Contains($id)) {
            throw "$parameterName must reference an account in monitoredAccounts."
        }
    }

    $telemetryWorkspace = [string](Get-BicepParameter $Parameters 'dashboardTelemetryWorkspaceResourceId' '')
    if ($telemetryWorkspace -and -not $workspaceIds.Contains($telemetryWorkspace)) {
        throw 'dashboardTelemetryWorkspaceResourceId must identify an entry in existingTelemetryWorkspaces; leave it empty to use the new workspace.'
    }

    $createMonitoringWorkspace = [bool](Get-BicepParameter $Parameters 'createMonitoringWorkspace' $true)
    $telemetryPublishers = @(Get-BicepParameter $Parameters 'telemetryPublisherPrincipals' @())
    if (-not $createMonitoringWorkspace) {
        if (-not $telemetryWorkspace) {
            throw 'dashboardTelemetryWorkspaceResourceId is required when createMonitoringWorkspace is false.'
        }
        if ($telemetryPublishers.Count -gt 0) {
            throw 'telemetryPublisherPrincipals requires createMonitoringWorkspace = true because no Application Insights resource is created when reusing an existing workspace.'
        }
    }

    $grafanaPublicAccess = [string](Get-BicepParameter $Parameters 'grafanaPublicNetworkAccess' 'Enabled')
    if ($grafanaPublicAccess -cnotin @('Enabled', 'Disabled')) {
        throw 'grafanaPublicNetworkAccess must be Enabled or Disabled.'
    }

    $peSubnetId = [string](Get-BicepParameter $Parameters 'grafanaPrivateEndpointSubnetId' '')
    if ($grafanaPublicAccess -ceq 'Disabled' -and -not $peSubnetId) {
        throw 'grafanaPrivateEndpointSubnetId is required when grafanaPublicNetworkAccess is Disabled.'
    }
    if ($peSubnetId) {
        if ($peSubnetId -notmatch '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/virtualNetworks/([^/]+)/subnets/([^/]+)$') {
            throw 'grafanaPrivateEndpointSubnetId must be a valid Azure subnet ARM resource ID.'
        }
        Assert-RealGuid $Matches[1] 'grafanaPrivateEndpointSubnetId subscription ID'
        if ($Matches[1] -ine $SubscriptionId) {
            throw 'grafanaPrivateEndpointSubnetId must be in the monitoring subscription.'
        }
        Assert-SafeResourceSegment $Matches[2] 'grafanaPrivateEndpointSubnetId resource group'
        Assert-SafeResourceSegment $Matches[3] 'grafanaPrivateEndpointSubnetId virtual network'
        Assert-SafeResourceSegment $Matches[4] 'grafanaPrivateEndpointSubnetId subnet'
    }

    $peLocation = [string](Get-BicepParameter $Parameters 'grafanaPrivateEndpointLocation' '')
    if ($peLocation) {
        if (-not $peSubnetId) {
            throw 'grafanaPrivateEndpointLocation requires grafanaPrivateEndpointSubnetId.'
        }
        if ($peLocation -notmatch '^[A-Za-z0-9-]+$') {
            throw 'grafanaPrivateEndpointLocation must be a valid Azure region name.'
        }
    }

    $createDnsZone = [bool](Get-BicepParameter $Parameters 'createGrafanaPrivateDnsZone' $false)
    $dnsZoneId = [string](Get-BicepParameter $Parameters 'grafanaPrivateDnsZoneId' '')
    $dnsVnetIds = @(Get-BicepParameter $Parameters 'grafanaPrivateDnsZoneVnetIds' @())
    if ($createDnsZone -and $dnsZoneId) {
        throw 'Set either grafanaPrivateDnsZoneId or createGrafanaPrivateDnsZone, not both.'
    }
    if ($createDnsZone -and -not $peSubnetId) {
        throw 'createGrafanaPrivateDnsZone requires grafanaPrivateEndpointSubnetId.'
    }
    if ($dnsZoneId) {
        if (-not $peSubnetId) {
            throw 'grafanaPrivateDnsZoneId requires grafanaPrivateEndpointSubnetId.'
        }
        if ($dnsZoneId -notmatch '(?i)^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/privateDnsZones/privatelink\.grafana\.azure\.com$') {
            throw 'grafanaPrivateDnsZoneId must be a valid ARM resource ID for the privatelink.grafana.azure.com Private DNS zone.'
        }
        Assert-RealGuid $Matches[1] 'grafanaPrivateDnsZoneId subscription ID'
        Assert-SafeResourceSegment $Matches[2] 'grafanaPrivateDnsZoneId resource group'
    }
    if ($dnsVnetIds.Count -gt 0) {
        if (-not $createDnsZone) {
            throw 'grafanaPrivateDnsZoneVnetIds requires createGrafanaPrivateDnsZone = true.'
        }
        $seenVnets = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($vnetId in $dnsVnetIds) {
            $vnetText = [string]$vnetId
            if ($vnetText -notmatch '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/virtualNetworks/([^/]+)$') {
                throw 'grafanaPrivateDnsZoneVnetIds must contain valid Azure virtual network ARM resource IDs.'
            }
            Assert-RealGuid $Matches[1] 'grafanaPrivateDnsZoneVnetIds subscription ID'
            Assert-SafeResourceSegment $Matches[2] 'grafanaPrivateDnsZoneVnetIds resource group'
            Assert-SafeResourceSegment $Matches[3] 'grafanaPrivateDnsZoneVnetIds virtual network'
            if (-not $seenVnets.Add($vnetText)) {
                throw "Virtual network in grafanaPrivateDnsZoneVnetIds is listed more than once: $vnetText"
            }
        }
    }

    $amplsId = [string](Get-BicepParameter $Parameters 'monitorPrivateLinkScopeId' '')
    if ($amplsId) {
        if ($amplsId -notmatch '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Insights/privateLinkScopes/([^/]+)$') {
            throw 'monitorPrivateLinkScopeId must be a valid Azure Monitor Private Link Scope (Microsoft.Insights/privateLinkScopes) ARM resource ID.'
        }
        Assert-RealGuid $Matches[1] 'monitorPrivateLinkScopeId subscription ID'
        Assert-SafeResourceSegment $Matches[2] 'monitorPrivateLinkScopeId resource group'
        Assert-SafeResourceSegment $Matches[3] 'monitorPrivateLinkScopeId scope name'
    }

    if ([bool](Get-BicepParameter $Parameters 'enableCostInfinity' $false)) {
        $infinityScope = [string](Get-BicepParameter $Parameters 'costInfinityScope' 'subscription')
        if ($infinityScope -cnotin @('subscription', 'resourceGroupManaged')) {
            throw 'costInfinityScope must be subscription or resourceGroupManaged.'
        }
        if ($infinityScope -ceq 'resourceGroupManaged') {
            if ($accounts.Count -eq 0) {
                throw 'costInfinityScope resourceGroupManaged needs at least one monitored account.'
            }
            foreach ($target in $accounts) {
                if ($target.subscriptionId -ine $SubscriptionId) {
                    throw 'costInfinityScope resourceGroupManaged requires all monitored accounts to be in the monitoring subscription.'
                }
            }
        }
    }

    $budget = [int](Get-BicepParameter $Parameters 'monthlyAiCostBudgetAmount' 0)
    if ($budget -lt 0) {
        throw 'monthlyAiCostBudgetAmount cannot be negative.'
    }
    if ($budget -gt 0) {
        if ($accounts.Count -eq 0) {
            throw 'Configure at least one monitored account before enabling the budget.'
        }
        foreach ($target in $accounts) {
            if ($target.subscriptionId -ine $SubscriptionId) {
                throw 'The account budget requires all monitored accounts to be in the monitoring subscription. Deploy separate stacks for other subscriptions.'
            }
        }
        $startText = [string](Get-BicepParameter $Parameters 'costBudgetStartDate' '')
        $endText = [string](Get-BicepParameter $Parameters 'costBudgetEndDate' '')
        $start = [datetime]::MinValue
        $end = [datetime]::MinValue
        $format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $style = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
        if (-not [datetime]::TryParseExact($startText, $format, $culture, $style, [ref] $start) -or
            -not [datetime]::TryParseExact($endText, $format, $culture, $style, [ref] $end) -or
            $start.Day -ne 1 -or $start.TimeOfDay -ne [timespan]::Zero -or
            $end.TimeOfDay -ne [timespan]::Zero -or $end -le $start) {
            throw 'The monthly budget requires UTC start/end dates in YYYY-MM-DDT00:00:00Z format, starting on the first of a month and ending later.'
        }
    }
}
