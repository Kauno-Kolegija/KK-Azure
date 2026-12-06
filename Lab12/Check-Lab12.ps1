# ============================================================
# LAB 12 CHECKER - AKS / ACR / HELM (compact edition 1.2)
# Azure Cloud Shell PowerShell 7. Read-only cloud checks.
# ============================================================
& {
    Set-StrictMode -Off
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    $base = 'https://raw.githubusercontent.com/Kauno-Kolegija/KK-Azure/main'
    $language = if ($Lang -in @('LT','EN')) { $Lang } else { 'LT' }
    function T([string]$Lt, [string]$En) { if ($language -eq 'EN') { $En } else { $Lt } }

    # Same common functions and result format as LAB11; local JSON supports testing.
    if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot '../configs/common.ps1'))) {
        . (Join-Path $PSScriptRoot '../configs/common.ps1')
    } else { Invoke-Expression (Invoke-RestMethod "$base/configs/common.ps1" -ErrorAction Stop) }
    $localPath = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'Check-Lab12-config.json' } else { '' }
    $cfg = if ($localPath -and (Test-Path -LiteralPath $localPath)) {
        Get-Content -LiteralPath $localPath -Raw | ConvertFrom-Json
    } else { Invoke-RestMethod "$base/Lab12/Check-Lab12-config.json" }
    $globalCfg = Invoke-RestMethod "$base/configs/global.json"
    $localized = [ordered]@{}
    foreach ($p in $globalCfg.Messages.PSObject.Properties) {
        $localized[$p.Name] = if ($p.Value.PSObject.Properties.Name -contains $language) { $p.Value.$language } else { $p.Value }
    }
    $messages = [pscustomobject]$localized
    $results = [System.Collections.Generic.List[object]]::new()
    function Report([string]$Key, [string]$Status, [string]$Message) {
        $row = @()
        Add-LabResult -Results ([ref]$row) -Name $cfg.Checks.$Key.$language -Status $Status -Message $Message -Messages $messages
        foreach ($r in $row) { $results.Add($r) }
    }
    function Verdict([bool]$Pass) { if ($Pass) { 'OK' } else { 'ERROR' } }
    function Unavailable([string]$Key, [string]$Detail) {
        Report $Key 'WARNING' ((T 'Patikra nepavyko' 'Check unavailable') + ': ' + $Detail)
    }
    function NativeJson([string]$Command, [string[]]$Arguments) {
        $output = @(& $Command @Arguments 2>$null)
        $code = $LASTEXITCODE
        if ($code -ne 0) { throw "$Command $($Arguments -join ' ') (exit $code)" }
        $raw = $output -join "`n"
        if ([string]::IsNullOrWhiteSpace($raw)) { throw "$Command returned no JSON" }
        $raw | ConvertFrom-Json -ErrorAction Stop
    }
    function AzJson([string[]]$Arguments) { NativeJson 'az' ($Arguments + @('--only-show-errors','-o','json')) }
    function KubeJson([string[]]$Arguments) { NativeJson 'kubectl' (@('--kubeconfig',$kubeFile,'--request-timeout=25s') + $Arguments + @('-o','json')) }
    function HelmJson([string[]]$Arguments) { NativeJson 'helm' (@('--kubeconfig',$kubeFile) + $Arguments + @('-o','json')) }
    function SelectItem([object[]]$Items, [string]$Prompt) {
        if ($Items.Count -eq 0) { return $null }
        if ($Items.Count -eq 1) { return $Items[0] }
        Write-Host $Prompt -ForegroundColor Yellow
        for ($i=0; $i -lt $Items.Count; $i++) { Write-Host ('  {0}. {1}' -f ($i+1),$Items[$i].name) }
        $n = 0
        if (-not [int]::TryParse((Read-Host "1-$($Items.Count)"),[ref]$n) -or $n -lt 1 -or $n -gt $Items.Count) {
            throw (T 'Neteisingas pasirinkimas.' 'Invalid selection.')
        }
        $Items[$n-1]
    }
    function ToVersion([string]$Value) {
        if ($Value -match '^v?(\d+\.\d+)(?:\.(\d+))?') {
            $patch = if ($Matches[2]) { $Matches[2] } else { '0' }
            return [version]("$($Matches[1]).$patch")
        }
        return $null
    }
    function EnvValue($Container,[string]$Name) {
        [string]($Container.env | Where-Object name -eq $Name | Select-Object -First 1).value
    }
    function ValidOwner([string]$Owner) {
        -not [string]::IsNullOrWhiteSpace($Owner) -and $Owner -notmatch '(?i)(VARDAS|PAVARD[EĖ]|STUDENT[AO]S?|YOUR[_ -]?NAME|PLACEHOLDER)'
    }
    function SameValues($A,$B) {
        # Compare lab parameters only; do not display full Helm values.
        ($A.image.repository -ceq $B.image.repository) -and ($A.image.tag -ceq $B.image.tag) -and
        ($A.app.owner -ceq $B.app.owner) -and ($A.app.title -ceq $B.app.title) -and
        ($A.app.color -ceq $B.app.color) -and
        ($A.hpa.minReplicas -eq $B.hpa.minReplicas) -and ($A.hpa.maxReplicas -eq $B.hpa.maxReplicas) -and
        ($A.hpa.targetCpu -eq $B.hpa.targetCpu) -and ($A.service.type -ceq $B.service.type)
    }
    foreach ($tool in @('az','kubectl','helm')) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw (T "Nerastas įrankis: $tool" "Missing tool: $tool") }
    }
    $account = AzJson @('account','show')
    $setup = [pscustomobject]@{
        Messages = $messages; StudentEmail = [string]$account.user.name
        HeaderTitle = "$($globalCfg.KaunoKolegija) | $($globalCfg.ModuleName.$language)"
        ScriptVersion = "LAB12 1.2 / $(Get-ScriptVersion)"
    }
    Write-Host (T 'Vykdomos LAB12 patikros...' 'Running LAB12 checks...') -ForegroundColor Yellow
    $kubeFile = $null; $deployment = $null; $aks = $null; $acr = $null; $expectedImage = ''
    try {
        # 1. Resource group (never silently select a different lab).
        $groups = @(AzJson @('group','list') | Where-Object { $_.name -match $cfg.ResourceGroupPattern })
        if ($Lab12ResourceGroup) { $groups = @($groups | Where-Object name -eq $Lab12ResourceGroup) }
        $rg = SelectItem $groups (T 'Pasirinkite LAB12 resursų grupę:' 'Select the LAB12 resource group:')
        if (-not $rg) { Report 'ResourceGroup' 'ERROR' (T 'Nerasta LAB12 resursų grupė' 'LAB12 resource group not found'); return }
        Report 'ResourceGroup' 'OK' "$($rg.name) / $($rg.location)"

        # 2. Bicep deployment.
        try {
            $deployment = AzJson @('deployment','group','show','-g',$rg.name,'-n',$cfg.DeploymentName)
            Report 'Bicep' (Verdict ($deployment.properties.provisioningState -eq 'Succeeded')) "$($cfg.DeploymentName): $($deployment.properties.provisioningState)"
        } catch { Unavailable 'Bicep' (T 'Nerasta diegimo istorija' 'Deployment history unavailable') }

        # 3. AKS infrastructure. Do not separately grade network settings or client skew.
        try {
            $aksName = [string]$deployment.properties.outputs.aksName.value
            if (-not $aksName) {
                $items = @(AzJson @('aks','list','-g',$rg.name) | Where-Object { $_.name -like 'aks-lab12-*' })
                $aksName = [string](SelectItem $items (T 'Pasirinkite AKS:' 'Select AKS:')).name
            }
            if ($aksName) {
                $aks = AzJson @('aks','show','-g',$rg.name,'-n',$aksName)
                $status = if ($aks.provisioningState -ne 'Succeeded') {'ERROR'} elseif ($aks.sku.tier -ne 'Free') {'WARNING'} else {'OK'}
                Report 'AKS' $status "$($aks.name); $($aks.provisioningState); $($aks.sku.tier)"
            } else { Report 'AKS' 'ERROR' (T 'AKS nerastas' 'AKS not found') }
        } catch { Unavailable 'AKS' (T 'Nepavyko nuskaityti AKS' 'Could not read AKS') }

        # 4. ACR and both required image tags, in one result.
        try {
            $acrName = [string]$deployment.properties.outputs.acrName.value
            if (-not $acrName) {
                $items = @(AzJson @('acr','list','-g',$rg.name) | Where-Object { $_.name -like 'acrlab12*' })
                $acrName = [string](SelectItem $items (T 'Pasirinkite ACR:' 'Select ACR:')).name
            }
            if (-not $acrName) { Report 'ACR' 'ERROR' (T 'ACR nerastas' 'ACR not found') }
            else {
                $acr = AzJson @('acr','show','-g',$rg.name,'-n',$acrName)
                $expectedImage = "$($acr.loginServer)/$($cfg.Repository):$($cfg.ExpectedTag)"
                $tags = @(AzJson @('acr','repository','show-tags','-n',$acr.name,'--repository',$cfg.Repository))
                $missing = @($cfg.RequiredTags | Where-Object { $_ -cnotin $tags })
                $status = if ($missing.Count -gt 0 -or $acr.provisioningState -ne 'Succeeded') {'ERROR'} elseif ($acr.sku.name -ne 'Basic' -or $acr.adminUserEnabled -ne $false) {'WARNING'} else {'OK'}
                $detail = "$($acr.name); $($acr.sku.name); tags=$($tags -join ', ')"
                if ($missing.Count) { $detail += '; ' + (T 'trūksta' 'missing') + ": $($missing -join ', ')" }
                if ($acr.adminUserEnabled) { $detail += '; admin=True' }
                Report 'ACR' $status $detail
            }
        } catch { Unavailable 'ACR' (T 'Nepavyko nuskaityti ACR arba atvaizdų žymų' 'Could not read ACR or image tags') }

        if (-not $aks) { return }
        # Isolated temporary kubeconfig: do not switch the user's current cluster.
        $kubeFile = Join-Path ([IO.Path]::GetTempPath()) ('lab12-' + [guid]::NewGuid().ToString('N') + '.yaml')
        & az aks get-credentials -g $rg.name -n $aks.name --file $kubeFile --only-show-errors -o none 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $kubeFile)) { throw 'AKS credentials unavailable' }

        # 5. Node readiness and Kubernetes upgrade, no fixed version numbers.
        try {
            $versionInfo = KubeJson @('version')
            $nodeList = KubeJson @('get','nodes')
            $nodes = @($nodeList.items | Where-Object { $_ })
            $notReady = @($nodes | Where-Object { -not @($_.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' }).Count })
            $initial = [string]$deployment.properties.parameters.kubernetesVersion.value
            $server = [string]$versionInfo.serverVersion.gitVersion
            $initialV = ToVersion $initial; $serverV = ToVersion $server
            $nodeVersions = @($nodes | ForEach-Object { $_.status.nodeInfo.kubeletVersion } | Sort-Object -Unique)
            $aligned = $null -ne $serverV -and $nodes.Count -gt 0
            foreach ($node in $nodes) { if ((ToVersion $node.status.nodeInfo.kubeletVersion) -ne $serverV) { $aligned = $false } }
            $upgraded = $null -ne $initialV -and $null -ne $serverV -and $serverV -gt $initialV
            $status = if ($nodes.Count -eq 0 -or $notReady.Count -gt 0) {'ERROR'} elseif (-not $upgraded -or -not $aligned) {'WARNING'} else {'OK'}
            $initialText = if ($initial) { $initial } else { '?' }
            Report 'Upgrade' $status "$initialText -> $server; Node=$($nodeVersions -join ','); Ready=$($nodes.Count-$notReady.Count)/$($nodes.Count)"
        } catch { Unavailable 'Upgrade' (T 'Nepavyko nuskaityti Kubernetes versijų' 'Could not read Kubernetes versions') }

        # 6-7. One result per environment. Check Release, live Pods, image, Service and HPA together.
        function CheckEnvironment($EnvCfg) {
            $ns = [string]$EnvCfg.Namespace; $release = [string]$EnvCfg.Release; $key = [string]$EnvCfg.Key
            try {
                $history = @(HelmJson @('history',$release,'-n',$ns))
                $latest = $history | Sort-Object { [int]$_.revision } | Select-Object -Last 1
                $d = KubeJson @('get','deployment',$cfg.ApplicationName,'-n',$ns)
                $podList = KubeJson @('get','pods','-n',$ns,'-l',"app=$($cfg.ApplicationName)")
                $pods = @($podList.items | Where-Object { $_ -and -not $_.metadata.deletionTimestamp })
                $svc = KubeJson @('get','service',$cfg.ApplicationName,'-n',$ns)
                $hpa = KubeJson @('get','hpa',$cfg.ApplicationName,'-n',$ns)
                $container = $d.spec.template.spec.containers | Where-Object name -eq $cfg.ApplicationName | Select-Object -First 1
                $owner = EnvValue $container 'APP_OWNER'; $title = EnvValue $container 'APP_TITLE'; $color = EnvValue $container 'APP_COLOR'
                $readyPods = @($pods | Where-Object { $_.status.phase -eq 'Running' -and @($_.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' }).Count })
                $desired = [int]$d.spec.replicas
                $imageOK = $expectedImage -and $container.image -ceq $expectedImage -and $pods.Count -gt 0
                foreach ($pod in $pods) {
                    $pc = $pod.spec.containers | Where-Object name -eq $cfg.ApplicationName | Select-Object -First 1
                    $cs = $pod.status.containerStatuses | Where-Object name -eq $cfg.ApplicationName | Select-Object -First 1
                    if ($pc.image -cne $expectedImage -or -not $cs.ready -or -not $cs.imageID) { $imageOK = $false }
                }
                $ips = @($svc.status.loadBalancer.ingress | ForEach-Object { $_.ip } | Where-Object { $_ })
                $publicOK = if ($EnvCfg.ServiceType -eq 'LoadBalancer') { $ips.Count -gt 0 } else { $ips.Count -eq 0 -and @($svc.spec.externalIPs | Where-Object { $_ }).Count -eq 0 }
                $metric = $hpa.spec.metrics | Where-Object { $_.type -eq 'Resource' -and $_.resource.name -eq 'cpu' } | Select-Object -First 1
                $issues = @()
                if ($latest.status -ne 'deployed' -or $d.metadata.annotations.'meta.helm.sh/release-name' -ne $release -or $d.metadata.annotations.'meta.helm.sh/release-namespace' -ne $ns) { $issues += 'Helm Release' }
                if ($desired -lt $EnvCfg.Min -or $desired -gt $EnvCfg.Max -or $readyPods.Count -ne $desired -or [int]$d.status.availableReplicas -ne $desired) { $issues += 'Deployment/Pod' }
                if ($expectedImage -and -not $imageOK) { $issues += 'Image' }
                if ($title -ne $EnvCfg.Title -or $color -ne $EnvCfg.Color) { $issues += 'App config' }
                if ($svc.spec.type -ne $EnvCfg.ServiceType -or -not $publicOK) { $issues += 'Service' }
                if ($hpa.spec.minReplicas -ne $EnvCfg.Min -or $hpa.spec.maxReplicas -ne $EnvCfg.Max -or $metric.resource.target.type -ne 'Utilization' -or $metric.resource.target.averageUtilization -ne $cfg.TargetCpu -or $hpa.spec.scaleTargetRef.kind -ne 'Deployment' -or $hpa.spec.scaleTargetRef.name -ne $cfg.ApplicationName) { $issues += 'HPA' }
                $tag = if ($container.image) { ([string]$container.image -split ':')[-1] } else { '?' }
                $detail = "rev=$($latest.revision); Pod=$($readyPods.Count)/$desired; $tag; $($svc.spec.type); HPA=$($hpa.spec.minReplicas)-$($hpa.spec.maxReplicas)"
                if ($issues.Count) { $detail += '; ' + (T 'tikrinti' 'check') + ': ' + ($issues -join ', ') }
                $status = if ($issues.Count) {'ERROR'} elseif (-not $expectedImage) {'WARNING'} else {'OK'}
                if (-not $expectedImage) { $detail += '; ' + (T 'ACR nepatvirtintas' 'ACR not verified') }
                Report $key $status $detail
                return [pscustomobject]@{ Namespace=$ns; Release=$release; History=$history; Latest=$latest; Owner=$owner; Pods=$pods; PublicIP=($ips | Select-Object -First 1) }
            } catch { Unavailable $key (T "Nepavyko patikrinti $ns; helm history / kubectl get" "Could not check $ns; helm history / kubectl get") }
        }
        $dev = CheckEnvironment $cfg.Dev
        $prod = CheckEnvironment $cfg.Prod

        # 8. DEV upgrade and rollback. HPA changes during upgrade are optional.
        if ($dev) {
            try {
                $firstEntry = $dev.History | Where-Object { [int]$_.revision -eq 1 } | Select-Object -First 1
                $upgrades = @($dev.History | Where-Object { [int]$_.revision -gt 1 -and [int]$_.revision -lt [int]$dev.Latest.revision -and $_.description -match '(?i)upgrad' -and $_.status -in @('deployed','superseded') })
                $rollback = $dev.Latest.status -eq 'deployed' -and $dev.Latest.description -match '(?i)\b(?:rollback|rolled\s+back)\s+to\s+1\b'
                $restored = $false; $changed = $false
                if ($firstEntry) {
                    $first = HelmJson @('get','values',$dev.Release,'-n',$dev.Namespace,'--revision','1','--all')
                    $current = HelmJson @('get','values',$dev.Release,'-n',$dev.Namespace,'--all')
                    $restored = SameValues $first $current
                    foreach ($u in ($upgrades | Sort-Object { [int]$_.revision } -Descending)) {
                        $previous = HelmJson @('get','values',$dev.Release,'-n',$dev.Namespace,'--revision',([string]$u.revision),'--all')
                        if ($previous.image.repository -ceq $first.image.repository -and $previous.image.tag -ceq $first.image.tag -and $previous.app.color -cne $first.app.color) { $changed = $true; break }
                    }
                }
                $pass = $rollback -and $restored -and $changed
                $detail = "rev=$($dev.Latest.revision); $($dev.Latest.description)"
                if (-not $changed) { $detail += '; ' + (T 'DEV spalvos pakeitimas nepatvirtintas' 'DEV color change not verified') }
                if (-not $restored) { $detail += '; ' + (T 'pradinė konfigūracija nepatvirtinta' 'initial configuration not verified') }
                Report 'HelmHistory' (Verdict $pass) $detail
            } catch { Unavailable 'HelmHistory' (T 'Nepavyko nuskaityti Helm istorijos' 'Could not read Helm history') }
        } else { Report 'HelmHistory' 'WARNING' (T 'DEV patikra nepasiekiama' 'DEV check unavailable') }

        # 9. Personalization is one warning, not one warning per environment.
        if ($dev -and $prod) {
            $ownerOK = (ValidOwner $dev.Owner) -and (ValidOwner $prod.Owner) -and $dev.Owner -ceq $prod.Owner
            Report 'Owner' $(if ($ownerOK) {'OK'} else {'WARNING'}) $(if ($ownerOK) { $dev.Owner } else { T 'Patikrinkite APP_OWNER abiejose aplinkose' 'Check APP_OWNER in both environments' })
        } else { Report 'Owner' 'WARNING' (T 'Nepavyko patikrinti abiejų aplinkų' 'Both environments could not be checked') }

        # 10. Live production endpoint; no load test and no temporary workloads.
        if ($prod -and $prod.PublicIP) {
            try {
                $ip = [string]$prod.PublicIP
                [Net.IPAddress]$parsedIP = $null
                if (-not [Net.IPAddress]::TryParse($ip,[ref]$parsedIP)) { throw 'Invalid service IP' }
                $hostAddress = if ($parsedIP.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6) { "[$ip]" } else { $ip }
                $url = "http://${hostAddress}"
                $health = Invoke-RestMethod "$url/healthz" -TimeoutSec 10 -ErrorAction Stop -MaximumRedirection 0
                $info = Invoke-RestMethod "$url/api/info" -TimeoutSec 10 -ErrorAction Stop -MaximumRedirection 0
                $names = @($prod.Pods | ForEach-Object { $_.metadata.name })
                $liveOK = [string]$health -eq 'ok' -and $info.imageTag -ceq $cfg.ExpectedTag -and $info.namespace -ceq $cfg.Prod.Namespace -and $info.title -ceq $cfg.Prod.Title -and $info.color -ceq $cfg.Prod.Color -and $info.podName -cin $names
                Report 'ProdHttp' (Verdict $liveOK) "HTTP; $ip; image=$($info.imageTag); $($info.namespace)"
            } catch { Unavailable 'ProdHttp' (T 'Nepavyko pasiekti PROD svetainės' 'PROD website unavailable') }
        } else { Report 'ProdHttp' 'WARNING' (T 'Nėra patvirtinto PROD viešojo IP' 'No verified PROD public IP') }
    } catch { Report 'General' 'WARNING' $_.Exception.Message }
    finally {
        if ($kubeFile -and (Test-Path -LiteralPath $kubeFile)) { Remove-Item -LiteralPath $kubeFile -Force -ErrorAction SilentlyContinue }
        Show-LabResults -Setup $setup -LabName $cfg.LabName.$language -Results ($results.ToArray()) -LabelWidth 34
    }
}
