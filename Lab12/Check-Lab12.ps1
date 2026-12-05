# ============================================================
# LAB 12 CHECKER - AZURE KUBERNETES SERVICE / ACR / HELM
# Azure Cloud Shell PowerShell 7. Read-only Azure/Kubernetes checks.
# Temporary kubeconfig is isolated and removed in finally.
# ============================================================
& {
    Set-StrictMode -Off
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    $base = 'https://raw.githubusercontent.com/Kauno-Kolegija/KK-Azure/main'
    $language = if ($Lang -in @('LT','EN')) { $Lang } else { 'LT' }
    function T([string]$Lt, [string]$En) { if ($language -eq 'EN') { $En } else { $Lt } }

    # Compatible with the shared LAB11 result format. Local JSON works before publication.
    if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot '../configs/common.ps1'))) {
        . (Join-Path $PSScriptRoot '../configs/common.ps1')
    } else {
        Invoke-Expression (Invoke-RestMethod "$base/configs/common.ps1" -ErrorAction Stop)
    }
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
        # Shared Add-LabResult returns an array via ref; keep local scope isolated.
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
        $exitCode = $LASTEXITCODE
        if ($exitCode -ne 0) { throw "$Command $($Arguments[0]) (exit $exitCode)" }
        $raw = $output -join "`n"
        if ([string]::IsNullOrWhiteSpace($raw)) { throw "$Command returned no JSON" }
        $raw | ConvertFrom-Json -ErrorAction Stop
    }
    function AzJson([string[]]$Arguments) {
        NativeJson 'az' ($Arguments + @('--only-show-errors','-o','json'))
    }
    function KubeJson([string[]]$Arguments) {
        NativeJson 'kubectl' (@('--kubeconfig',$kubeFile,'--request-timeout=25s') + $Arguments + @('-o','json'))
    }
    function HelmJson([string[]]$Arguments) {
        NativeJson 'helm' (@('--kubeconfig',$kubeFile) + $Arguments + @('-o','json'))
    }
    function SelectItem([object[]]$Items, [string]$Prompt) {
        if ($Items.Count -eq 0) { return $null }
        if ($Items.Count -eq 1) { return $Items[0] }
        Write-Host $Prompt -ForegroundColor Yellow
        for ($i=0; $i -lt $Items.Count; $i++) { Write-Host ('  {0}. {1}' -f ($i+1),$Items[$i].name) }
        $n = 0
        if (-not [int]::TryParse((Read-Host "1-$($Items.Count)"),[ref]$n) -or $n -lt 1 -or $n -gt $Items.Count) { throw (T 'Neteisingas pasirinkimas.' 'Invalid selection.') }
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
        # Compare lab fields only; do not print arbitrary Helm values or secrets.
        ($A.image.repository -ceq $B.image.repository) -and ($A.image.tag -ceq $B.image.tag) -and
        ($A.app.owner -ceq $B.app.owner) -and ($A.app.title -ceq $B.app.title) -and
        ($A.app.version -ceq $B.app.version) -and ($A.app.color -ceq $B.app.color) -and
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
        ScriptVersion = "LAB12 1.0 / $(Get-ScriptVersion)"
    }
    Write-Host "`n$($cfg.LabName.$language)" -ForegroundColor Cyan
    Write-Host "Subscription: $($account.name)"
    Write-Host (T 'Tik skaitomos patikros; resursai nekeičiami.' 'Read-only checks; resources are not modified.') -ForegroundColor Yellow
    $kubeFile = $null
    $rg = $null; $deployment = $null; $aks = $null; $acr = $null; $nodes = @(); $clusterOK = $false
    $expectedImage = ''; $dev = $null; $prod = $null

    try {
        # 1. Resource group and Bicep deployment. Never choose a different cluster silently.
        $groups = @(AzJson @('group','list') | Where-Object { $_.name -match $cfg.ResourceGroupPattern })
        if ($Lab12ResourceGroup) { $groups = @($groups | Where-Object name -eq $Lab12ResourceGroup) }
        $rg = SelectItem $groups (T 'Pasirinkite LAB12 resursų grupę:' 'Select the LAB12 resource group:')
        if (-not $rg) { Report 'ResourceGroup' 'ERROR' (T 'Nerasta LAB12 resursų grupė' 'LAB12 resource group not found'); return }
        Report 'ResourceGroup' 'OK' "$($rg.name) / $($rg.location)"
        try {
            $deployment = AzJson @('deployment','group','show','-g',$rg.name,'-n',$cfg.DeploymentName)
            Report 'Bicep' (Verdict ($deployment.properties.provisioningState -eq 'Succeeded')) "$($cfg.DeploymentName): $($deployment.properties.provisioningState)"
        } catch { Unavailable 'Bicep' (T 'Nerasta Bicep diegimo istorija' 'Deployment history unavailable') }

        # 2. Prefer Bicep output names; discover only if the history is missing.
        try {
            $aksName = [string]$deployment.properties.outputs.aksName.value
            if ($aksName) { $aks = AzJson @('aks','show','-g',$rg.name,'-n',$aksName) }
            else {
                $items = @(AzJson @('aks','list','-g',$rg.name) | Where-Object { $_.name -like 'aks-lab12-*' })
                $aks = SelectItem $items (T 'Pasirinkite AKS:' 'Select AKS:')
                if ($aks) { $aks = AzJson @('aks','show','-g',$rg.name,'-n',$aks.name) }
            }
            if ($aks) {
                $status = if ($aks.provisioningState -ne 'Succeeded') {'ERROR'} elseif ($aks.sku.tier -ne 'Free') {'WARNING'} else {'OK'}
                Report 'AKS' $status "$($aks.name); $($aks.provisioningState); tier=$($aks.sku.tier)"
            }
            else { Report 'AKS' 'ERROR' (T 'AKS nerastas' 'AKS not found') }
        } catch { Unavailable 'AKS' $_.Exception.Message }
        try {
            $acrName = [string]$deployment.properties.outputs.acrName.value
            if ($acrName) { $acr = AzJson @('acr','show','-g',$rg.name,'-n',$acrName) }
            else {
                $items = @(AzJson @('acr','list','-g',$rg.name) | Where-Object { $_.name -like 'acrlab12*' })
                $acr = SelectItem $items (T 'Pasirinkite ACR:' 'Select ACR:')
                if ($acr) { $acr = AzJson @('acr','show','-g',$rg.name,'-n',$acr.name) }
            }
            if ($acr) {
                $expectedImage = "$($acr.loginServer)/$($cfg.Repository):$($cfg.ExpectedTag)"
                $status = if ($acr.provisioningState -ne 'Succeeded' -or $acr.adminUserEnabled -ne $false) {'ERROR'} elseif ($acr.sku.name -ne 'Basic') {'WARNING'} else {'OK'}
                Report 'ACR' $status "$($acr.name); SKU=$($acr.sku.name); admin=$($acr.adminUserEnabled)"
                try {
                    $tags = @(AzJson @('acr','repository','show-tags','-n',$acr.name,'--repository',$cfg.Repository))
                    $missing = @($cfg.RequiredTags | Where-Object { $_ -cnotin $tags })
                    Report 'Images' (Verdict ($missing.Count -eq 0)) ((T 'Žymos' 'Tags') + ': ' + ($tags -join ', ') + $(if ($missing.Count) { '; missing: ' + ($missing -join ', ') } else { '' }))
                } catch { Unavailable 'Images' $_.Exception.Message }
            } else { Report 'ACR' 'ERROR' (T 'ACR nerastas' 'ACR not found') }
        } catch { Unavailable 'ACR' $_.Exception.Message }

        if (-not $aks) { return }
        # ACR authorization: use kubelet identity, not cluster control-plane identity.
        if ($acr) {
            try {
                $oid = [string]$aks.identityProfile.kubeletidentity.objectId
                if (-not $oid) { throw 'kubelet identity not found' }
                $roles = @(AzJson @('role','assignment','list','--assignee-object-id',$oid,'--scope',$acr.id,'--include-inherited','--fill-principal-name','false','--all'))
                $pull = @($roles | Where-Object { $_.roleDefinitionName -eq 'AcrPull' -or $_.roleDefinitionId -match '/7f951dda-4ed3-4680-a7ca-43fe172d538d$' })
                if ($pull.Count) { Report 'AcrPull' 'OK' (T 'Kubelet turi AcrPull' 'Kubelet has AcrPull') }
                else { Report 'AcrPull' 'WARNING' (T 'AcrPull nerastas; patikrinkite teises' 'AcrPull not found; verify permissions') }
            } catch { Unavailable 'AcrPull' $_.Exception.Message }
        }
        $net = $aks.networkProfile
        $netOK = $net.networkPlugin -eq 'azure' -and $net.networkPluginMode -eq 'overlay' -and $net.loadBalancerSku -eq 'standard' -and $net.outboundType -eq 'loadBalancer'
        Report 'Network' (Verdict $netOK) "$($net.networkPlugin)/$($net.networkPluginMode); LB=$($net.loadBalancerSku); outbound=$($net.outboundType); PodCIDR=$($net.podCidr); ServiceCIDR=$($net.serviceCidr)"

        # 3. Acquire credentials only into an isolated temporary file.
        $kubeFile = Join-Path ([IO.Path]::GetTempPath()) ('lab12-' + [guid]::NewGuid().ToString('N') + '.yaml')
        & az aks get-credentials -g $rg.name -n $aks.name --file $kubeFile --only-show-errors -o none 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $kubeFile)) { throw 'AKS credentials unavailable' }
        try {
            $versionInfo = KubeJson @('version')
            $nodeList = KubeJson @('get','nodes')
            $nodes = @($nodeList.items | Where-Object { $_ })
            $clusterOK = $true
            $server = [string]$versionInfo.serverVersion.gitVersion
            $nodeVersions = @($nodes | ForEach-Object { $_.status.nodeInfo.kubeletVersion } | Sort-Object -Unique)
            $notReady = @($nodes | Where-Object { -not @($_.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' }).Count })
            Report 'Nodes' (Verdict ($nodes.Count -gt 0 -and $notReady.Count -eq 0)) "$($nodes.Count) Node; Ready=$($nodes.Count-$notReady.Count); kubelet=$($nodeVersions -join ', ')"
            $initial = [string]$deployment.properties.parameters.kubernetesVersion.value
            $initialV = ToVersion $initial; $serverV = ToVersion $server
            $upgradeOK = $initialV -and $serverV -and $serverV -gt $initialV -and $nodes.Count -gt 0
            foreach ($node in $nodes) { if ((ToVersion $node.status.nodeInfo.kubeletVersion) -ne $serverV) { $upgradeOK = $false } }
            Report 'Upgrade' $(if ($upgradeOK) {'OK'} else {'WARNING'}) "Bicep=$initial; API=$server; kubelet=$($nodeVersions -join ', '); $(T 'Vertinama būsena, ne operacijų seka' 'State only, not operation sequence')"
            $clientV = ToVersion ([string]$versionInfo.clientVersion.gitVersion)
            if ($clientV -and $serverV -and ($clientV.Major -ne $serverV.Major -or [math]::Abs($clientV.Minor-$serverV.Minor) -gt 1)) {
                Report 'ClientSkew' 'WARNING' "kubectl=$($versionInfo.clientVersion.gitVersion); API=$server; $(T 'versijų skirtumas viršija +/-1 minor' 'minor version skew exceeds +/-1')"
            }
        } catch { Unavailable 'Nodes' $_.Exception.Message }
        if (-not $clusterOK) { return }
        $namespaceNames = $null
        try {
            $namespaceList = KubeJson @('get','namespaces')
            $namespaceNames = @($namespaceList.items | ForEach-Object { $_.metadata.name })
        } catch { } # Namespace list access is not mandatory for the named checks.
        $releases = $null; $releaseListKnown = $false
        try {
            $releases = @(HelmJson @('list','-A'))
            $releaseListKnown = $true
        } catch { } # Try release history directly if list access is restricted.

        # 4. Check each release independently; all queries are read-only.
        function CheckEnvironment($EnvCfg) {
            $ns = [string]$EnvCfg.Namespace; $release = [string]$EnvCfg.Release
            $key = [string]$EnvCfg.Key
            $d = $null; $svc = $null; $hpa = $null; $pods = @(); $latest = $null; $history = @(); $values = $null
            if ($null -ne $namespaceNames -and $ns -notin $namespaceNames) {
                Report "${key}Release" 'ERROR' (T "Nėra namespace $ns" "Missing namespace $ns")
                return [pscustomobject]@{ Namespace=$ns; Release=$release; History=@(); Latest=$null; Values=$null; Deployment=$null; Service=$null; Pods=@(); HPA=$null }
            }
            try {
                $history = @(HelmJson @('history',$release,'-n',$ns))
                $latest = $history | Sort-Object { [int]$_.revision } | Select-Object -Last 1
                Report "${key}Release" (Verdict ($latest.status -eq 'deployed')) "$release; revision=$($latest.revision); $($latest.status)"
                $values = HelmJson @('get','values',$release,'-n',$ns,'--all')
            } catch {
                if ($releaseListKnown -and -not @($releases | Where-Object { $_.name -eq $release -and $_.namespace -eq $ns }).Count) {
                    Report "${key}Release" 'ERROR' (T "Nerastas Helm Release $release" "Helm release $release not found")
                } else { Unavailable "${key}Release" $_.Exception.Message }
            }
            try {
                $d = KubeJson @('get','deployment',$cfg.ApplicationName,'-n',$ns)
                $podList = KubeJson @('get','pods','-n',$ns,'-l',"app=$($cfg.ApplicationName)")
                $pods = @($podList.items | Where-Object { $_ -and -not $_.metadata.deletionTimestamp })
                $readyPods = @($pods | Where-Object { $_.status.phase -eq 'Running' -and @($_.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' }).Count })
                $desired = [int]$d.spec.replicas
                $workOK = $desired -ge $EnvCfg.Min -and $desired -le $EnvCfg.Max -and $pods.Count -eq $desired -and $readyPods.Count -eq $desired -and [int]$d.status.availableReplicas -eq $desired -and [int]$d.status.updatedReplicas -eq $desired -and [long]$d.status.observedGeneration -ge [long]$d.metadata.generation -and $d.metadata.annotations.'meta.helm.sh/release-name' -eq $release -and $d.metadata.annotations.'meta.helm.sh/release-namespace' -eq $ns
                Report "${key}Pods" (Verdict $workOK) "desired=$desired; ready=$($readyPods.Count); active=$($pods.Count); available=$($d.status.availableReplicas)"
                $container = @($d.spec.template.spec.containers | Where-Object name -eq $cfg.ApplicationName)[0]
                $imageOK = $expectedImage -and $container.image -ceq $expectedImage -and $pods.Count -gt 0
                foreach ($pod in $pods) {
                    $pc = $pod.spec.containers | Where-Object name -eq $cfg.ApplicationName | Select-Object -First 1
                    $cs = $pod.status.containerStatuses | Where-Object name -eq $cfg.ApplicationName | Select-Object -First 1
                    if ($pc.image -cne $expectedImage -or -not $cs.ready -or -not $cs.imageID) { $imageOK = $false }
                }
                Report "${key}Image" $(if (-not $expectedImage) {'WARNING'} else { Verdict $imageOK }) "$($container.image); $(T 'tikėtasi' 'expected') $expectedImage"
                $owner = EnvValue $container 'APP_OWNER'; $appVersion = EnvValue $container 'APP_VERSION'; $title = EnvValue $container 'APP_TITLE'; $color = EnvValue $container 'APP_COLOR'
                $personal = ValidOwner $owner
                $configOK = $appVersion -eq $EnvCfg.AppVersion -and $color -eq $EnvCfg.Color -and -not [string]::IsNullOrWhiteSpace($title)
                if ($values) { $configOK = $configOK -and $owner -ceq $values.app.owner -and $title -ceq $values.app.title -and $color -ceq $values.app.color -and $appVersion -ceq $values.app.version }
                Report "${key}App" $(if (-not $configOK) {'ERROR'} elseif (-not $personal) {'WARNING'} else {'OK'}) "$appVersion; color=$color; $(T 'savininkas personalizuotas' 'owner personalized')=$personal"
            } catch { Unavailable "${key}Pods" $_.Exception.Message }
            try {
                $svc = KubeJson @('get','service',$cfg.ApplicationName,'-n',$ns)
                $ips = @($svc.status.loadBalancer.ingress | ForEach-Object { $_.ip } | Where-Object { $_ })
                $sliceList = KubeJson @('get','endpointslices','-n',$ns,'-l',"kubernetes.io/service-name=$($cfg.ApplicationName)")
                $readyEndpoints = @($sliceList.items | ForEach-Object { $_.endpoints } | Where-Object { $_.conditions.ready -eq $true })
                $port = $svc.spec.ports | Where-Object { $_.port -eq 80 -and [string]$_.targetPort -eq '8080' } | Select-Object -First 1
                $publicOK = if ($EnvCfg.ServiceType -eq 'LoadBalancer') { $ips.Count -gt 0 } else { $ips.Count -eq 0 -and @($svc.spec.externalIPs | Where-Object { $_ }).Count -eq 0 }
                $svcOK = $svc.spec.type -eq $EnvCfg.ServiceType -and $svc.spec.clusterIP -and $svc.spec.clusterIP -ne 'None' -and $publicOK -and $port -and $readyEndpoints.Count -gt 0 -and $svc.metadata.annotations.'meta.helm.sh/release-name' -eq $release
                Report "${key}Service" (Verdict $svcOK) "$($svc.spec.type); clusterIP=$($svc.spec.clusterIP); externalIP=$($ips -join ','); ready endpoints=$($readyEndpoints.Count)"
            } catch { Unavailable "${key}Service" $_.Exception.Message }
            try {
                $hpa = KubeJson @('get','hpa',$cfg.ApplicationName,'-n',$ns)
                $metric = $hpa.spec.metrics | Where-Object { $_.type -eq 'Resource' -and $_.resource.name -eq 'cpu' } | Select-Object -First 1
                $hpaOK = $hpa.spec.minReplicas -eq $EnvCfg.Min -and $hpa.spec.maxReplicas -eq $EnvCfg.Max -and $metric.resource.target.type -eq 'Utilization' -and $metric.resource.target.averageUtilization -eq $cfg.TargetCpu -and $hpa.spec.scaleTargetRef.kind -eq 'Deployment' -and $hpa.spec.scaleTargetRef.name -eq $cfg.ApplicationName -and $hpa.metadata.annotations.'meta.helm.sh/release-name' -eq $release
                $active = @($hpa.status.conditions | Where-Object { $_.type -eq 'ScalingActive' -and $_.status -eq 'True' }).Count -gt 0
                Report "${key}HPA" $(if (-not $hpaOK) {'ERROR'} elseif (-not $active) {'WARNING'} else {'OK'}) "min=$($hpa.spec.minReplicas); max=$($hpa.spec.maxReplicas); CPU=$($metric.resource.target.averageUtilization)%; ScalingActive=$active"
            } catch { Unavailable "${key}HPA" $_.Exception.Message }
            [pscustomobject]@{ Namespace=$ns; Release=$release; History=$history; Latest=$latest; Values=$values; Deployment=$d; Service=$svc; Pods=$pods; HPA=$hpa }
        }
        $dev = CheckEnvironment $cfg.Dev
        $prod = CheckEnvironment $cfg.Prod

        # 5. History evidence: accept additional upgrades; rollback creates a new revision.
        if ($dev.Latest -and $dev.Values) {
            try {
                $initialEntry = $dev.History | Where-Object { [int]$_.revision -eq 1 } | Select-Object -First 1
                $upgrades = @($dev.History | Where-Object { [int]$_.revision -gt 1 -and [int]$_.revision -lt [int]$dev.Latest.revision -and $_.description -match '(?i)upgrad' -and $_.status -in @('deployed','superseded') })
                $rollback = $dev.Latest.status -eq 'deployed' -and $dev.Latest.description -match '(?i)\b(?:rollback|rolled\s+back)\s+to\s+1\b'
                $restored = $false; $changed = $false
                if ($initialEntry) {
                    $first = HelmJson @('get','values',$dev.Release,'-n',$dev.Namespace,'--revision','1','--all')
                    $restored = SameValues $first $dev.Values
                    foreach ($u in ($upgrades | Sort-Object { [int]$_.revision } -Descending)) {
                        $previous = HelmJson @('get','values',$dev.Release,'-n',$dev.Namespace,'--revision',([string]$u.revision),'--all')
                        if ($previous.image.tag -ceq $first.image.tag -and $previous.app.color -cne $first.app.color -and $previous.hpa.minReplicas -eq $cfg.Upgrade.Min -and $previous.hpa.maxReplicas -eq $cfg.Upgrade.Max) { $changed = $true; break }
                    }
                }
                Report 'DevUpgrade' (Verdict ($upgrades.Count -gt 0 -and $changed)) "upgrade revisions=$($upgrades.Count); $(T 'spalvos ir HPA pakeitimas patvirtintas' 'color and HPA change confirmed')=$changed"
                Report 'DevRollback' (Verdict ($rollback -and $restored)) "revision=$($dev.Latest.revision); $($dev.Latest.description); $(T 'pradinė konfigūracija atkurta' 'initial values restored')=$restored"
            } catch { Unavailable 'DevRollback' $_.Exception.Message }
        } else { Report 'DevRollback' 'ERROR' (T 'Nerasta DEV Release istorija' 'DEV release history missing') }
        if ($prod.Latest) {
            $untouched = [int]$prod.Latest.revision -eq 1 -and $prod.Latest.status -eq 'deployed'
            Report 'ProdHistory' $(if ($untouched) {'OK'} else {'WARNING'}) "revision=$($prod.Latest.revision); $(T 'pradinė PROD revizija' 'initial PROD revision')=$untouched"
        }
        if ($dev.Values -and $prod.Values) {
            $same = $dev.Values.image.repository -ceq $prod.Values.image.repository -and $dev.Values.image.tag -ceq $prod.Values.image.tag -and $dev.Values.app.owner -ceq $prod.Values.app.owner
            Report 'SharedChart' (Verdict $same) (T "Bendras atvaizdas ir savininkas: $same" "Shared image and owner: $same")
        }

        # 6. Public PROD HTTP GET checks (no /api/load). DEV has no public IP.
        if ($prod.Service) {
            $ip = [string]($prod.Service.status.loadBalancer.ingress | Select-Object -First 1).ip
            [Net.IPAddress]$parsedIP = $null
            if ($ip -and [Net.IPAddress]::TryParse($ip,[ref]$parsedIP)) {
                try {
                    $hostAddress = if ($parsedIP.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6) { "[$ip]" } else { $ip }
                    $url = "http://${hostAddress}"
                    $health = Invoke-RestMethod "$url/healthz" -TimeoutSec 10 -ErrorAction Stop -MaximumRedirection 0
                    $info = Invoke-RestMethod "$url/api/info" -TimeoutSec 10 -ErrorAction Stop -MaximumRedirection 0
                    $names = @($prod.Pods | ForEach-Object { $_.metadata.name })
                    $liveOK = [string]$health -eq 'ok' -and $info.version -eq $cfg.Prod.AppVersion -and $info.podName -cin $names
                    Report 'ProdHttp' (Verdict $liveOK) "HTTP; version=$($info.version); pod=$($info.podName)"
                } catch { Unavailable 'ProdHttp' (T 'Nepavyko pasiekti PROD HTTP' 'PROD HTTP unavailable') }
            } else { Report 'ProdHttp' 'WARNING' (T 'Nėra viešojo IP' 'No public IP') }
        }
        # Original namespace is optional leftover, not a required final workload.
        try {
            $old = KubeJson @('get','pods','-A','-l',"app=$($cfg.ApplicationName)")
            $oldCount = @($old.items | Where-Object { $_.metadata.namespace -eq 'lab12' -and -not $_.metadata.deletionTimestamp }).Count
            Report 'Legacy' $(if ($oldCount) {'WARNING'} else {'OK'}) "lab12: $oldCount Pod; $(T 'pirminę aplikaciją galima pašalinti' 'original app may be removed')"
        } catch { Unavailable 'Legacy' $_.Exception.Message }
        Report 'Manual' 'INFO' (T 'GitHub Actions, what-if, savęs atkūrimas, HPA apkrovos bandymas, GUI/CLI upgrade ir DEV port-forward: vertinti pagal ataskaitą.' 'Assess GitHub Actions, what-if, self-healing, HPA load test, GUI/CLI upgrade and DEV port-forward from report evidence.')
    } catch {
        Report 'General' 'WARNING' $_.Exception.Message
    } finally {
        if ($kubeFile -and (Test-Path -LiteralPath $kubeFile)) { Remove-Item -LiteralPath $kubeFile -Force -ErrorAction SilentlyContinue }
        Show-LabResults -Setup $setup -LabName $cfg.LabName.$language -Results ($results.ToArray()) -LabelWidth 42
        $ok = @($results | Where-Object Status -eq 'OK').Count
        $warn = @($results | Where-Object Status -eq 'WARNING').Count
        $err = @($results | Where-Object Status -eq 'ERROR').Count
        Write-Host "OK: $ok | WARNING: $warn | ERROR: $err"
        Write-Host (T 'Tai techninės patikros, ne automatinis pažymys.' 'These are technical checks, not an automatic grade.')
    }
}
