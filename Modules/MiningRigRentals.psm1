function Get-MiningRigRentalConfigFields {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $False)]
        [String]$ConfigName = "MRR"
    )
    # the parameters of one section of mrr.config.txt (per worker) or mrralgorithms.config.txt (per algorithm), in file order, each with its value type
    if ($ConfigName -eq "MRRAlgorithms") {
        [ordered]@{
            Enable                          = "bool"
            PriceModifierPercent            = "float"
            PriceFactor                     = "float"
            PriceFactorMin                  = "float"
            PriceFactorDecayPercent         = "float"
            PriceFactorDecayTime            = "timespan"
            PriceRiseExtensionPercent       = "float"
            AllowExtensions                 = "bool"
            DiffMessageTolerancyPercent     = "float"
        }
    } else {
        [ordered]@{
            EnableAutoCreate                = "bool"
            AutoCreateMinProfitPercent      = "float"
            AutoCreateMinProfitBTC          = "float"
            AutoCreateMaxMinHours           = "float"
            AutoUpdateMinPriceChangePercent = "float"
            AutoCreateAlgorithm             = "algorithms"
            EnableAutoUpdate                = "bool"
            EnableAutoExtend                = "bool"
            EnableAutoExtendDifficultyCheck = "bool"
            AutoExtendTargetPercent         = "float"
            AutoExtendMaximumPercent        = "float"
            AutoBonusExtendForHours         = "float"
            AutoBonusExtendByHours          = "float"
            AutoBonusExtendTimes            = "float"
            EnableAutoPrice                 = "bool"
            EnableMinimumPrice              = "bool"
            EnableAutoAdjustMinHours        = "bool"
            EnableUpdateTitle               = "bool"
            EnableUpdateDescription         = "bool"
            EnableUpdatePriceModifier       = "bool"
            EnablePowerDrawAddOnly          = "bool"
            AutoPriceModifierPercent        = "float"
            PriceBTC                        = "float"
            PriceFactor                     = "float"
            PriceFactorMin                  = "float"
            PriceFactorDecayPercent         = "float"
            PriceFactorDecayTime            = "timespan"
            PriceRiseExtensionPercent       = "float"
            PowerDrawFactor                 = "float"
            MinHours                        = "float"
            MaxHours                        = "float"
            MaxMinHours                     = "float"
            AllowExtensions                 = "bool"
            AllowRentalDuringPause          = "bool"
            PriceCurrencies                 = "currencies"
            Title                           = "string"
            Description                     = "string"
            ProfitAverageTime               = "average"
            DiffMessageTolerancyPercent     = "float"
        }
    }
}

function ConvertTo-MiningRigRentalConfigValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $True)]
        [String]$Name,
        [Parameter(Mandatory = $False)]
        $Value = "",
        [Parameter(Mandatory = $False)]
        [String]$ConfigName = "MRR"
    )
    # normalizes one value for its config file; the empty string stands for "not set here, use the next level"
    $Value = "$Value".Trim()
    if ($ConfigName -eq "MRRAlgorithms" -and $Name -eq "Enable") {
        return "$([int]($Value -eq '' -or (Get-Yes $Value)))"
    }
    if ($Value -eq "") {return ""}
    Switch ((Get-MiningRigRentalConfigFields $ConfigName)[$Name]) {
        "bool" {
            "$([int](Get-Yes $Value))"
            Break
        }
        "float" {
            # kept as plain decimal text: an exponent (1E-06) would be misread by the pool module
            $Number = $Value -replace ",","." -replace "\s+"
            if ($Number -notmatch "^[\+\-]?(\d+\.?\d*|\.\d+)$") {throw "$($Name): `"$($Value)`" is not a number"}
            $Number -replace "^\+" -replace "^(\-?)\.",'${1}0.' -replace "\.$"
            Break
        }
        "timespan" {
            # a number with an optional unit; reduced to the first letter, because ConvertFrom-Time looks for m, h, d and w anywhere in the text
            if ($Value -notmatch "^(\d+(?:[\.,]\d+)?)\s*([a-z]*)$") {throw "$($Name): `"$($Value)`" is not a time span, use e.g. 30m, 4h or 1.5d"}
            $Number = $Matches[1] -replace ",","."
            $Unit   = "$($Matches[2])".ToLower()
            if ($Unit -ne "" -and $Unit[0] -notin @([char]"s",[char]"m",[char]"h",[char]"d",[char]"w")) {throw "$($Name): unknown time unit in `"$($Value)`", use s, m, h, d or w"}
            "$($Number)$(if ($Unit -ne '') {$Unit[0]})"
            Break
        }
        "currencies" {
            $Valid = @("BTC","LTC","ETH","BCH","DOGE")
            $List  = @($Value.ToUpper() -split "[,; ]+" | Where-Object {$_} | Select-Object -Unique)
            $Wrong = @($List | Where-Object {$_ -notin $Valid})
            if ($Wrong.Count) {throw "$($Name): unknown currency $($Wrong -join ', '), use $($Valid -join ', ')"}
            @(@("BTC") + $List | Select-Object -Unique) -join ","
            Break
        }
        "algorithms" {
            @($Value -split "[,; ]+" | Where-Object {$_} | Foreach-Object {Get-Algorithm $_} | Select-Object -Unique) -join ","
            Break
        }
        "average" {
            $Match = @(@("Minute","Minute_5","Minute_10","Hour","Day","ThreeDay","Week") | Where-Object {$_ -ieq $Value})
            if (-not $Match.Count) {throw "$($Name): use one of Minute, Minute_5, Minute_10, Hour, Day, ThreeDay, Week"}
            $Match[0]
            Break
        }
        default {$Value}
    }
}

function Get-MiningRigRentalConfigSections {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $False)]
        [String]$ConfigName = "MRR",
        [Parameter(Mandatory = $False)]
        [String[]]$Names = @()
    )
    # the raw sections of mrr.config.txt or mrralgorithms.config.txt, plus an empty one for every name in $Names that has no section yet; each with a change tag
    $Fields = Get-MiningRigRentalConfigFields $ConfigName
    $ConfigActual = if (Test-Config $ConfigName -Exists) {Get-ConfigContent $ConfigName} else {$null}
    if ($ConfigActual -eq $null -or $ConfigActual -is [string] -or $ConfigActual -is [array]) {$ConfigActual = [PSCustomObject]@{}}
    foreach ($SectionName in @(@($ConfigActual.PSObject.Properties.Name) + @($Names) | Where-Object {"$_" -ne ""} | Sort-Object -Unique)) {
        $Property = $ConfigActual.PSObject.Properties[$SectionName]
        $Section  = if ($Property -ne $null -and $Property.Value -ne $null -and $Property.Value -isnot [string] -and $Property.Value -isnot [array]) {$Property.Value} else {$null}
        $Values   = [ordered]@{}
        foreach ($Field in $Fields.Keys) {
            $Values[$Field] = if ($Section -ne $null -and $Section.$Field -ne $null) {"$(@($Section.$Field) -join ',')".Trim()} elseif ($ConfigName -eq "MRRAlgorithms" -and $Field -eq "Enable") {"1"} else {""}
        }
        [PSCustomObject]@{
            Name   = $(if ($Property -ne $null) {$Property.Name} else {$SectionName})
            Exists = ($Property -ne $null)
            Tag    = Get-ContentDataMD5hash($(if ($Section -ne $null) {$Section} else {''}))
            Values = $Values
        }
    }
}

function Set-MiningRigRentalConfigSection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $True)]
        [String]$Name,
        [Parameter(Mandatory = $False)]
        [String]$ConfigName = "MRR",
        [Parameter(Mandatory = $False)]
        [ValidateSet("update","delete")]
        [String]$Action = "update",
        [Parameter(Mandatory = $False)]
        $Data = $null,
        [Parameter(Mandatory = $False)]
        [String]$Tag = ""
    )
    # writes one section: update sets the fields contained in $Data, delete removes a worker section or resets an algorithm section
    $FileName = if ($ConfigName -eq "MRRAlgorithms") {"mrralgorithms.config.txt"} else {"mrr.config.txt"}
    $Name = "$Name".Trim()
    if ($Name -notmatch "^[A-Za-z0-9\-_]+$") {throw "Invalid name: use letters, digits, minus and underscore only"}
    if (-not (Test-Config $ConfigName)) {throw "$($FileName) is not available"}
    $PathToFile = $Session.ConfigFiles[$ConfigName].Path

    $ConfigActual = $null
    if (Test-Path $PathToFile) {
        $ConfigActual = Get-ConfigContent $ConfigName
        if (-not $Session.ConfigFiles[$ConfigName].Healthy) {throw "$($FileName) is not valid JSON, repair it first"}
    }
    if ($ConfigActual -eq $null -or $ConfigActual -is [string] -or $ConfigActual -is [array]) {$ConfigActual = [PSCustomObject]@{}}
    $ChangeTag = Get-ContentDataMD5hash($ConfigActual)

    $Fields   = Get-MiningRigRentalConfigFields $ConfigName
    $Property = $ConfigActual.PSObject.Properties[$Name]
    $Section  = if ($Property -ne $null -and $Property.Value -ne $null -and $Property.Value -isnot [string] -and $Property.Value -isnot [array]) {$Property.Value} else {$null}
    if ($Property -ne $null) {$Name = $Property.Name}

    if ($ConfigName -eq "MRRAlgorithms" -and $Section -eq $null) {throw "There is no algorithm $($Name) in $($FileName)"}
    if ($Tag -ne "" -and $Tag -ne (Get-ContentDataMD5hash($(if ($Section -ne $null) {$Section} else {''})))) {throw "$($Name) has been changed meanwhile, reload the page"}

    if ($Action -eq "delete" -and $ConfigName -ne "MRRAlgorithms") {
        if ($Property -ne $null) {[void]$ConfigActual.PSObject.Properties.Remove($Name)}
    } else {
        if ($Action -eq "update" -and ($Data -eq $null -or $Data -is [string] -or $Data -is [array])) {throw "No data received"}
        if ($Section -eq $null) {$Section = [PSCustomObject]@{}}
        foreach ($Field in $Fields.Keys) {
            if ($Action -eq "delete") {
                $Section | Add-Member $Field (ConvertTo-MiningRigRentalConfigValue -Name $Field -Value "" -ConfigName $ConfigName) -Force
            } elseif ($Data.PSObject.Properties[$Field]) {
                $Section | Add-Member $Field (ConvertTo-MiningRigRentalConfigValue -Name $Field -Value $Data.$Field -ConfigName $ConfigName) -Force
            } elseif ($Section.$Field -eq $null) {
                $Section | Add-Member $Field (ConvertTo-MiningRigRentalConfigValue -Name $Field -Value "" -ConfigName $ConfigName) -Force
            }
        }
        $ConfigActual | Add-Member $Name $Section -Force
    }

    $Sorted = [PSCustomObject]@{}
    $ConfigActual.PSObject.Properties.Name | Sort-Object | Foreach-Object {$Sorted | Add-Member $_ $ConfigActual.$_ -Force}
    if (-not (Set-ContentJson -PathToFile $PathToFile -Data $Sorted -MD5hash $ChangeTag)) {throw "Could not write $($FileName)"}
    $Name
}

function Set-MiningRigRentalConfigDefault {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $False)]
        $Workers = $null
    )
    $ConfigName = "MRR"
    if (-not (Test-Config $ConfigName)) {return}
    $PathToFile = $Session.ConfigFiles[$ConfigName].Path
    $ForceWrite = -not (Test-Path $PathToFile) -or (Get-ChildItem $PathToFile).LastWriteTimeUtc -lt (Get-ChildItem ".\Data\MRRConfigDefault.ps1").LastWriteTimeUtc
    if ((Test-Config $ConfigName -LastWriteTime) -or $ForceWrite) {
        if (Test-Path $PathToFile) {
            $Preset = Get-ConfigContent $ConfigName
            if (-not $Session.ConfigFiles[$ConfigName].Healthy) {return}
        }
        try {
            if ($Preset -is [string] -or -not $Preset.PSObject.Properties.Name) {$Preset = [PSCustomObject]@{}}
            $Preset_Copy = $Preset | ConvertTo-Json -Depth 10 -ErrorAction Ignore | ConvertFrom-Json -ErrorAction Ignore

            $Default = [PSCustomObject]@{}
            foreach ($SetupName in (Get-MiningRigRentalConfigFields "MRR").Keys) {$Default | Add-Member $SetupName "" -Force}
            $Setup = Get-ChildItemContent ".\Data\MRRConfigDefault.ps1"
            
            foreach ($RigName in @(@($Setup.PSObject.Properties.Name | Select-Object) + @($Workers) | Select-Object -Unique)) {
                if (-not $Preset.$RigName) {$Preset | Add-Member $RigName $(if ($Setup.$RigName) {$Setup.$RigName} else {[PSCustomObject]@{}}) -Force}
            }

            $Sorted = [PSCustomObject]@{}
            $Preset.PSObject.Properties.Name | Sort-Object | Foreach-Object {                
                foreach($SetupName in $Default.PSObject.Properties.Name) {if ($Preset.$_.$SetupName -eq $null){$Preset.$_ | Add-Member $SetupName $Default.$SetupName -Force}}
                $Sorted | Add-Member $_ $Preset.$_ -Force
            }

            if ($ForceWrite -or -not [RBMToolBox]::CompareObject($Sorted,$Preset_Copy)) {
                Set-ContentJson -PathToFile $PathToFile -Data $Sorted > $null
            }
            $Session.ConfigFiles[$ConfigName].Healthy = $true
            Set-ConfigLastWriteTime $ConfigName
        }
        catch{
            Write-Log -Level Warn "Could not write to $(([IO.FileInfo]$PathToFile).Name). $($_.Exception.Message)"
            $Session.ConfigFiles[$ConfigName].Healthy = $false
        }
    }
    Test-Config $ConfigName -Exists
}

function Set-MiningRigRentalAlgorithmsConfigDefault {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $False)]
        [String]$Folder = "",
        [Parameter(Mandatory = $False)]
        [Switch]$Force = $false
    )
    $ConfigName = "$(if ($Folder) {"$Folder/"})MRRAlgorithms"
    if (-not (Test-Config $ConfigName)) {return}
    $PathToFile = $Session.ConfigFiles[$ConfigName].Path

    $ForceWrite = -not (Test-Path $PathToFile) -or (Get-ChildItem $PathToFile).LastWriteTimeUtc -lt (Get-ChildItem ".\Data\MRRAlgorithmsConfigDefault.ps1").LastWriteTimeUtc
    if ($Force -or $ForceWrite) {
        if (Test-Path $PathToFile) {
            $Preset = Get-ConfigContent $ConfigName
            if (-not $Session.ConfigFiles[$ConfigName].Healthy) {return}
        }
        try {
            if ($Preset -is [string] -or -not $Preset.PSObject.Properties.Name) {$Preset = [PSCustomObject]@{}}
            $Preset_Copy = $Preset | ConvertTo-Json -Depth 10 -ErrorAction Ignore | ConvertFrom-Json -ErrorAction Ignore
            $Default = [PSCustomObject]@{}
            foreach ($SetupName in (Get-MiningRigRentalConfigFields "MRRAlgorithms").Keys) {$Default | Add-Member $SetupName $(if ($SetupName -eq "Enable") {"1"} else {""}) -Force}
            $Setup = Get-ChildItemContent ".\Data\MRRAlgorithmsConfigDefault.ps1"
            $AllAlgorithms = Get-MiningRigRentalAlgos
            foreach ($Algorithm in $AllAlgorithms) {
                $Algorithm_Norm = Get-MiningRigRentalAlgorithm $Algorithm.name
                if (-not $Preset.$Algorithm_Norm) {$Preset | Add-Member $Algorithm_Norm $(if ($Setup.$Algorithm_Norm) {$Setup.$Algorithm_Norm} else {[PSCustomObject]@{}}) -Force}
                foreach($SetupName in $Default.PSObject.Properties.Name) {if ($Preset.$Algorithm_Norm.$SetupName -eq $null){$Preset.$Algorithm_Norm | Add-Member $SetupName $Default.$SetupName -Force}}
            }

            $Sorted = [PSCustomObject]@{}
            $Preset.PSObject.Properties.Name | Sort-Object | Foreach-Object {$Sorted | Add-Member $_ $Preset.$_ -Force}
            if ($ForceWrite -or -not [RBMToolBox]::CompareObject($Sorted,$Preset_Copy)) {
                Set-ContentJson -PathToFile $PathToFile -Data $Sorted > $null
            }
            $Session.ConfigFiles[$ConfigName].Healthy = $true
        }
        catch{
            Write-Log -Level Warn "Could not write to $(([IO.FileInfo]$PathToFile).Name). $($_.Exception.Message)"
            $Session.ConfigFiles[$ConfigName].Healthy = $false
        }
        finally {
            $Preset = $Sorted = $Preset_Copy = $null
        }
    }
    Test-Config $ConfigName -Exists
}

function Update-MiningRigRentalAlgorithmsConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $False)]
        [Int]$UpdateInterval = 3600
    )

    $AllAlgorithms = Get-ConfigContent "MRRAlgorithms" -UpdateLastWriteTime

    if (Test-Config "MRRAlgorithms" -Health) {
        $Session.Config | Add-Member MRRAlgorithms ([PSCustomObject]@{}) -Force

        $EmptyObject = $null
        $EmptyObjectString = @("PriceModifierPercent","PriceFactor","PriceFactorMin","PriceFactorDecayPercent","PriceFactorDecayTime","PriceRiseExtensionPercent")

        foreach ( $a in $AllAlgorithms.PSObject.Properties.Name ) {
            if ($Session.Config.Algorithm.Count -and $Session.Config.Algorithm -notcontains $a) { continue }

            $newAlgo = [PSCustomObject]@{
                Enable          = $(if ($AllAlgorithms.$a.Enable -ne $null) {Get-Yes $AllAlgorithms.$a.Enable} else {$true})
                AllowExtensions = $(if ($AllAlgorithms.$a.AllowExtensions -ne "" -and $AllAlgorithms.$a.AllowExtensions -ne $null) {Get-Yes $AllAlgorithms.$a.AllowExtensions} else {$null})
                PriceModifierPercent = $null
                PriceFactor = $null
                PriceFactorMin = $null
                PriceFactorDecayPercent = $null
                PriceFactorDecayTime = $null
                PriceRiseExtensionPercent = $null
                DiffMessageTolerancyPercent = "$($AllAlgorithms.$a.DiffMessageTolerancyPercent)".Trim()
            }

            foreach ($Algo_Param in $EmptyObjectString) {
                if ($Algo_Param -match "Time$") {
                    $val = "$($AllAlgorithms.$a.$Algo_Param)".Trim()
                    if ($val -ne "") {$newAlgo.$Algo_Param = [Math]::Max((ConvertFrom-Time "$($val)"),$UpdateInterval) / 3600}
                } else {
                    $val = "$($AllAlgorithms.$a.$Algo_Param -replace ",","." -replace "[^\d\.\-]+")"
                    if ($val -ne "") {$newAlgo.$Algo_Param = [Double]$(if ($val.Length -le 1) {$val -replace "[^0-9]"} else {$val[0] + "$($val.Substring(1) -replace "[^0-9\.]")"})}
                }
            }
            if ($newAlgo.PriceModifierPercent -ne $Null) {
                $newAlgo.PriceModifierPercent = [Math]::Max(-30,[Math]::Min(30,[Math]::Round($newAlgo.PriceModifierPercent,2)))
            }

            if ($EmptyObject -eq $null) {
                if ($newAlgo.Enable -and $newAlgo.DiffMessageTolerancyPercent -eq "" -and $newAlgo.AllowExtensions -eq $null) {
                    $isEmpty = $true
                    foreach( $prop in $EmptyObjectString ) {
                        if ($newAlgo.$prop -ne $null) {
                            $isEmpty = $false
                            break
                        }
                    }

                    if ($isEmpty) {
                        $EmptyObject = $newAlgo
                    }
                }

            } elseif ([RBMToolBox]::CompareObject($EmptyObject,$newAlgo)) {
                $newAlgo = $null
                $newAlgo = $EmptyObject
            }

            $Session.Config.MRRAlgorithms | Add-Member $a $newAlgo -Force    
        }
    }
    
    $AllAlgorithms = $null
    Remove-Variable -Name AllAlgorithms -ErrorAction Ignore
}

function Invoke-MiningRigRentalRequest {
[cmdletbinding()]   
param(    
    [Parameter(Mandatory = $False)]
    [String]$endpoint = "",
    [Parameter(Mandatory = $False)]
    [String]$key = "",
    [Parameter(Mandatory = $False)]
    [String]$secret = "",
    [Parameter(Mandatory = $False)]
    [hashtable]$params,
    [Parameter(Mandatory = $False)]
    [String]$method = "GET",
    [Parameter(Mandatory = $False)]
    [String]$base = "https://www.miningrigrentals.com/api/v2",
    [Parameter(Mandatory = $False)]
    [String]$regex = "",
    [Parameter(Mandatory = $False)]
    [String]$regexfld = "",
    [Parameter(Mandatory = $False)]
    [Bool]$regexmatch = $true,
    [Parameter(Mandatory = $False)]
    [int]$Timeout = 15,
    [Parameter(Mandatory = $False)]
    [int]$Cache = 0,
    [Parameter(Mandatory = $False)]
    [int64]$nonce = 0,
    [Parameter(Mandatory = $False)]
    [string]$useragent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/66.0.3359.181 Safari/537.36",
    [Parameter(Mandatory = $False)]
    $JobData,
    [Parameter(Mandatory = $False)]
    [string]$JobKey = "",
    [Parameter(Mandatory = $False)]
    [switch]$ForceLocal,
    [Parameter(Mandatory = $False)]
    [switch]$Raw,
    [Parameter(Mandatory = $False)]
    [switch]$Force = $false
)

    if ($JobKey -and $JobData) {
        $endpoint  = $JobData.endpoint
        $key       = $JobData.key
        $secret    = $JobData.secret
        $params    = $JobData.params
        $method    = $JobData.method
        $base      = $JobData.base
        $regex     = $JobData.regex
        $regexfld  = $JobData.regexfld
        $regexmatch= $JobData.regexmatch
        $Timeout   = $JobData.timeout
        $ForceLocal= $JobData.forcelocal
        $Raw       = $JobData.raw
        $cycletime = $JobData.cycletime
        $retry     = $JobData.retry
        $retrywait = $JobData.retrywait
    } else {
        $JobKey = Get-MD5Hash "$($base)$($method)$($endpoint)$($regexfld)$($regex)$($regexmatch)$(Get-HashtableAsJson $params)"
        $cycletime = $retry = $retrywait = 0
    }

    $Result = $null

    if (-not (Test-Path Variable:Global:MRRCache)) {[hashtable]$Global:MRRCache = @{}}
    if (-not $Cache -or $Force -or -not $Global:MRRCache[$JobKey] -or -not $Global:MRRCache[$JobKey].request -or -not $Global:MRRCache[$JobKey].request.success -or $Global:MRRCache[$JobKey].last -lt (Get-Date).ToUniversalTime().AddSeconds(-$Cache)) {

        $Remote = $false

        if ($nonce -le 0) {$nonce = Get-UnixTimestamp -Milliseconds}

        $params_local = @{}
        if ($params) {$params.Keys | Foreach-Object {$params_local[$_] = $params[$_]}}

        if (-not $ForceLocal) {
            $Config = if ($Session.IsDonationRun) {$Session.UserConfig} else {$Session.Config}

            if ($Config.RunMode -eq "Client" -and $Config.ServerName -and $Config.ServerPort -and ($ServerHost = Get-ServerAddress -ServerName $Config.ServerName -Port $Config.ServerPort)) {
                $serverbody = @{
                    endpoint  = $endpoint
                    key       = $key
                    secret    = $secret
                    params    = $params_local | ConvertTo-Json -Depth 10 -Compress
                    method    = $method
                    base      = $base
                    regex     = $regex
                    regexfld  = $regexfld
                    regexmatch= $regexmatch
                    timeout   = $timeout
                    nonce     = $nonce
                    cycletime = $cycletime
                    retry     = $retry
                    retrywait = $retrywait
                    machinename = $Session.MachineName
                    workername  = $Config.Workername
                    myip      = $Session.MyIP
                }
                try {
                    $GetMrr_Result = Invoke-GetUrl (Get-ServerUrl -ServerHost $ServerHost -Port $Config.ServerPort -Path "getmrr" -SSL:(Get-Yes $Config.ServerSSL) -CertHash "$($Config.ServerCertHash)") -body $serverbody -user $Config.ServerUser -password $Config.ServerPassword -ForceLocal -ForceHttpClient:(Get-Yes $Config.ServerSSL) -Timeout 30
                    if ($GetMrr_Result.Status) {$Data = $GetMrr_Result.Content;$Remote = $true}
                    if ($GetMrr_Result -ne $null) {$GetMrr_Result = $null}
                    #Write-Log -Level Info "MRR server $($method): endpoint=$($endpoint) params=$($serverbody.params)"
                } catch {
                    Write-Log -Level Info "MiningRigRental server call: $($_.Exception.Message)"
                }
            }
        }

        # the API answers HTTP 429 above its request limits (per IP, per key and per account, each per minute):
        # hold all direct calls for a minute then, the callers go on with their cached data
        $RateLimited = -not $Remote -and $Session -ne $null -and $Session.MRRRateLimitUntil -and ($Session.MRRRateLimitUntil -gt (Get-Date).ToUniversalTime())

        if (-not $Remote -and -not $RateLimited) {
            $str = "$key$nonce$endpoint"
            $headers = [hashtable]@{
	            'x-api-sign' = Get-HMACSignature $str $secret "HMACSHA1"
	            'x-api-key'  = $key
	            'x-api-nonce'= $nonce
                'Cache-Control' = 'no-cache'
            }

            $ErrorMessage = ''

            try {
                $body = Switch -Regex ($method) {
                    "^(POST|PUT)$"   {$params_local | ConvertTo-Json -Depth 10 -Compress;Break}
                    "^(DELETE|GET)$" {if ($params_local.Count) {$params_local} else {$null};Break}
                }
                #Write-Log -Level Info "MiningRigRental call: $($endpoint) $($body)"
                $Data = Invoke-GetUrl "$base$endpoint" -useragent $useragent -timeout $Timeout -headers $headers -requestmethod $method -body $body
            } catch {
                $ErrorMessage = "$($_.Exception.Message)"
            }

            if ($ErrorMessage -match "^\s*429\b|Too Many Requests") {
                if ($Session -ne $null) {$Session.MRRRateLimitUntil = (Get-Date).ToUniversalTime().AddSeconds(60)}
                Write-Log -Level Warn "MiningRigRentals: API request limit reached (HTTP 429) at $($method) $($endpoint -replace "\d[\d;]+","..") - no API calls for the next 60 seconds"
            } elseif ($ErrorMessage -ne '') {
                Write-Log -Level Info "MiningRigRental call: $($ErrorMessage)"
            }
        }
        if ($Data.success -ne $null -and -not $Data.success) {
            Write-Log -Level Warn "MiningRigRental error: $(if ($Data.data.message) {$Data.data.message} else {"unknown"})"
        }

        if (($Data -and $Data.success) -or -not $Cache -or -not $Global:MRRCache[$JobKey]) {
            if ($regex -and $regexfld -and $Data.data) {
                if ($regexmatch) {
                    $Data.data = $Data.data | Where-Object {$_.$regexfld -match $regex}
                } else {
                    $Data.data = $Data.data | Where-Object {$_.$regexfld -notmatch $regex}
                }
            }
            $Result = [PSCustomObject]@{last = (Get-Date).ToUniversalTime(); request = $Data; cachetime = $Cache}
        }
        if ($Data -ne $null) {$Data = $null}
    }

    if ($Cache) {
        if ($Result -eq $null) {
            if ($Global:MRRCache[$JobKey]) {
                $Result = $Global:MRRCache[$JobKey]
            }
        } else {
            $Global:MRRCache[$JobKey] = $Result
        }
    } elseif ($Global:MRRCache.ContainsKey($JobKey)) {
        $Global:MRRCache[$JobKey] = $null
        [void]$Global:MRRCache.Remove($JobKey)
    }

    if ($Result -ne $null) {
        if ($Raw) {$Result.request}
        else {
            if ($Result.request -and $Result.request.success) {$Result.request.data}
        }
        $Result = $null
    }

    try {
        if ($Global:MRRCacheLastCleanup -eq $null -or $Global:MRRCacheLastCleanup -lt (Get-Date).AddMinutes(-10).ToUniversalTime()) {
            $Global:MRRCacheLastCleanup = (Get-Date).ToUniversalTime()
            $CacheKeys = $Global:MRRCache.Keys
            if ($RemoveKeys = $CacheKeys | Where-Object {$_ -ne $JobKey -and $Global:MRRCache.$_.last -lt (Get-Date).AddSeconds(-[Math]::Max(3600,$Global:MRRCache.$_.cachetime)).ToUniversalTime()} | Select-Object) {
                $RemoveKeys | Foreach-Object {
                    if ($Global:MRRCache.ContainsKey($_)) {
                        $Global:MRRCache[$_] = $null
                        [void]$Global:MRRCache.Remove($_)
                    }
                }
            }
        }
    } catch {
        Write-Log -Level Info "MiningRigRental cache cleanup: $($_.Exception.Message)"
    }
}

function Invoke-MiningRigRentalRequestAsync {
[cmdletbinding()]   
param(    
    [Parameter(Mandatory = $False)]
    [String]$endpoint = "",
    [Parameter(Mandatory = $False)]
    [String]$key = "",
    [Parameter(Mandatory = $False)]
    [String]$secret = "",
    [Parameter(Mandatory = $False)]
    [hashtable]$params,
    [Parameter(Mandatory = $False)]
    [String]$method = "GET",
    [Parameter(Mandatory = $False)]
    [String]$base = "https://www.miningrigrentals.com/api/v2",
    [Parameter(Mandatory = $False)]
    [String]$regex = "",
    [Parameter(Mandatory = $False)]
    [String]$regexfld = "",
    [Parameter(Mandatory = $False)]
    [Bool]$regexmatch = $true,
    [Parameter(Mandatory = $False)]
    [int]$Timeout = 15,
    [Parameter(Mandatory = $False)]
    [string]$JobKey = "",
    [Parameter(Mandatory = $False)]
    [switch]$ForceLocal,
    [Parameter(Mandatory = $False)]
    [switch]$Raw,
    [Parameter(Mandatory = $False)]   
    [int]$cycletime = 0,
    [Parameter(Mandatory = $False)]   
    [int]$retry = 0,
    [Parameter(Mandatory = $False)]   
    [int]$retrywait = 250,
    [Parameter(Mandatory = $False)]   
    [switch]$force = $false,
    [Parameter(Mandatory = $False)]   
    [switch]$quiet = $false
)
    if (-not $endpoint -and -not $Jobkey) {return}

    if (-not $Jobkey) {$Jobkey = Get-MD5Hash "$($base)$($method)$($endpoint)$($regex)$($regexfld)$($regexmatch)$(Get-HashtableAsJson $params)";$StaticJobKey = $false} else {$StaticJobKey = $true}

    $tag = "MiningRigRentals"

    $Job = $null
    $useAsyncLoader = Test-Path Variable:Global:Asyncloader

    if ($useAsyncLoader) {
        [void]$AsyncLoader.Jobs.TryGetValue($Jobkey, [ref]$Job)
    }
    
    if (-not $Job) {
        $JobHost = try{([System.Uri]$base).Host}catch{"www.miningrigrentals.com"}
        $JobData = [PSCustomObject]@{Url="$($base)$($endpoint)";endpoint=$endpoint;key=$key;secret=$secret;params=$params;method=$method;base=$base;regex=$regex;regexfld=$regexfld;regexmatch=$regexmatch;forcelocal=[bool]$ForceLocal;raw=[bool]$Raw;Host=$JobHost;Error=$null;Running=$true;Paused=$false;Success=0;Fail=0;Prefail=0;LastRequest=(Get-Date).ToUniversalTime();LastCacheWrite=$null;LastFailRetry=$null;LastFailCount=0;CycleTime=$cycletime;Retry=$retry;RetryWait=$retrywait;Tag=$tag;Timeout=$timeout;Index=0}
    }

    if (-not $useAsyncLoader) {
        Invoke-MiningRigRentalRequest -JobData $JobData -JobKey $JobKey
        $JobData.LastCacheWrite = (Get-Date).ToUniversalTime()
        return
    }
    
    if ($StaticJobKey -and $endpoint -and $Job -and ($Job.endpoint -ne $endpoint -or $Job.key -ne $key -or $Job.regex -ne $regex -or $Job.regexfld -ne $regexfld -or $Job.regexmatch -ne $regexmatch -or (Get-HashtableAsJson $Job.params) -ne (Get-HashtableAsJson $params))) {$force = $true;$Job.Url = "$($Job.base)$($endpoint)";$Job.endpoint = $endpoint;$Job.key = $key;$Job.secret = $secret;$Job.params = $params}

    if ($JobHost) {
        $HostDelay = $null
        if (($JobHost -eq "rbminer.net" -or $JobHost -eq "api.rbminer.net") -and -not $AsyncLoader.HostDelays.TryGetValue($JobHost, [ref]$HostDelay)) {
            [void]$AsyncLoader.HostDelays.TryAdd($JobHost, 200)
        }

        if ($AsyncLoader.HostDelays.TryGetValue($JobHost, [ref]$HostDelay) -and $delay -gt $HostDelay) {
            [void]$AsyncLoader.HostDelays.AddOrUpdate($JobHost, $delay, { param($key, $oldValue) $delay })
        }

        $set = $null
        if (-not $AsyncLoader.HostTags.TryGetValue($JobHost, [ref]$set)) {
            $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $AsyncLoader.HostTags[$JobHost] = $set
        }
        [void]$set.Add($tag)
    }

    if (-not (Test-Path ".\Cache")) {New-Item "Cache" -ItemType "directory" -ErrorAction Ignore > $null}

    if ($force -or -not $Job -or $Job.Paused -or -not (Test-Path ".\Cache\$($Jobkey).asy") -or (Get-ChildItem ".\Cache\$($Jobkey).asy").LastWriteTimeUtc -lt (Get-Date).ToUniversalTime().AddSeconds(-$Job.CycleTime*10)) {
        if (-not $Job) {
            $JobData.Index = $AsyncLoader.Jobs.Count + 1
            [void]$AsyncLoader.Jobs.TryAdd($Jobkey, $JobData)
            [void]$AsyncLoader.Jobs.TryGetValue($Jobkey, [ref]$Job)
        } else {
            $Job.Running = $true
            $Job.LastRequest=(Get-Date).ToUniversalTime()
            $Job.Paused=$false
        }

        $retry = $AsyncLoader.Jobs.$Jobkey.Retry + 1

        $StopWatch = [System.Diagnostics.Stopwatch]::New()
        do {
            $Request = $RequestError = $null
            $StopWatch.Restart()
            try {                
                $Request = Invoke-MiningRigRentalRequest -JobData $Job -JobKey $JobKey
                if ($Request) {
                    $Job.Success++
                    $Job.Prefail=0
                } else {
                    $RequestError = "Empty request"
                }
            }
            catch {
                $RequestError = "$($_.Exception.Message)"
            } finally {
                if ($RequestError) {$RequestError = "Problem fetching $($Job.Url) using $($Job.Method): $($RequestError)"}
            }

            $Job.LastRequest=(Get-Date).ToUniversalTime()

            $retry--
            if ($retry -gt 0) {
                if (-not $RequestError) {$retry = 0}
                else {
                     $RetryWait_Time = [Math]::Min($Job.RetryWait - $StopWatch.ElapsedMilliseconds,5000)
                    if ($RetryWait_Time -gt 50) {
                        Start-Sleep -Milliseconds $RetryWait_Time
                    }
                }
            }
        } until ($retry -le 0)

        $StopWatch.Stop()
        $StopWatch = $null

        if (-not $RequestError -and $Request) {
            try {
                $Request = $Request | ConvertTo-Json -Compress -Depth 10 -ErrorAction Stop
            } catch {
                $RequestError = "$($_.Exception.Message)"
            } finally {
                if ($RequestError) {$RequestError = "JSON problem: $($RequestError)"}
            }
        }

        $CacheWriteOk = $false

        if ($RequestError -or -not $Request) {
            $Job.Prefail++
            if ($Job.Prefail -gt 5) {$Job.Fail++;$Job.Prefail=0}            
        } else {
            $retry = 3
            do {
                $RequestError = $null
                try {
                    Write-ToFile -FilePath ".\Cache\$($Jobkey).asy" -Message $Request -NoCR -ThrowError
                    $CacheWriteOk = $true
                } catch {
                    $RequestError = "$($_.Exception.Message)"                
                }
                $retry--
                if ($retry -gt 0) {
                    if (-not $RequestError) {$retry = 0}
                    else {
                        Start-Sleep -Milliseconds 500
                    }
                }
            } until ($retry -le 0)
        }

        if ($CacheWriteOk) {
            $Job.LastCacheWrite=(Get-Date).ToUniversalTime()
        }

        if (-not (Test-Path ".\Cache\$($Jobkey).asy")) {
            try {New-Item ".\Cache\$($Jobkey).asy" -ItemType File > $null} catch {}
        }

        $Job.Error = $RequestError
        $Job.Running = $false
    }
    if (-not $quiet) {
        if ($Job.Error -and $Job.Prefail -eq 0 -and -not (Test-Path ".\Cache\$($Jobkey).asy")) {throw $Job.Error}
        if (Test-Path ".\Cache\$($Jobkey).asy") {
            try {
                if (Test-IsPS7) {
                    Get-ContentByStreamReader ".\Cache\$($Jobkey).asy" | ConvertFrom-Json -ErrorAction Stop
                } else {
                    $Data = Get-ContentByStreamReader ".\Cache\$($Jobkey).asy" | ConvertFrom-Json -ErrorAction Stop
                    $Data
                }
            }
            catch {Remove-Item ".\Cache\$($Jobkey).asy" -Force -ErrorAction Ignore;throw "Job $Jobkey contains clutter."}
        }
    }
}

function Get-MiningRigRentalAlgorithm {
[cmdletbinding()]   
param(    
    [Parameter(Mandatory = $True)]
    [String]$Name
)
    Get-Algorithm $(Switch ($Name) {
            "cuckaroo24"        {"Cuckaroom29";Break}
            "cuckoocycle"       {"Cuckarood29";Break}
            "equihash1505"      {"BeamHash3";Break}
            "x16rt"             {"X16rtVeil";Break}
            "x16rtgin"          {"X16rt";Break}
            "xelishash"         {"XelisHashV2";Break}
            default             {$Name}
        }
    )
}

function Get-MiningRigRentalCoin {
[cmdletbinding()]   
param(    
    [Parameter(Mandatory = $True)]
    [String]$Name
)
    Switch ($Name) {
            "cuckaroo24"        {"PMEER";Break}
            "cuckoocycle"       {"GRIN";Break}
            "cuckoocycle29swap" {"SWAP";Break}
            "equihash1505"      {"BEAM";Break}
            "equihash1505g"     {"GRIMM";Break}
            "blake2b"           {"TNET";Break}
            default             {""}
    }
}

function Get-MiningRigStat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [String]$Name
    )

    $Path   = "Stats\MRR"

    if (-not (Test-Path $Path)) {New-Item $Path -ItemType "directory" > $null}

    $Path = "$($Path)\$($Name).txt"

    try {
        $Stat = ConvertFrom-Json (Get-ContentByStreamReader $Path) -ErrorAction Stop
    } catch {
        if (Test-Path $Path) {
            Write-Log -Level Warn "Stat file ($([IO.Path]::GetFileName($Path)) is corrupt and will be removed. "
            Remove-Item -Path $Path -Force -Confirm:$false
        }
    }
    $Stat
}

function Set-MiningRigStat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [String]$Name,
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$Data
    )

    $Path = "Stats\MRR"

    if (-not (Test-Path $Path)) {New-Item $Path -ItemType "directory" > $null}

    $Path = "$($Path)\$($Name).txt"

    $DataSorted = [PSCustomObject]@{}
    $Data.PSObject.Properties.Name | Sort-Object | Foreach-Object {
        $DeviceName = $_
        $AlgoSorted = [PSCustomObject]@{}
        $Data.$DeviceName.PSObject.Properties.Name | Sort-Object | Foreach-Object {
            $AlgoName = $_
            $AlgoSorted | Add-Member $AlgoName $Data.$DeviceName.$AlgoName -Force
        }
        $DataSorted | Add-Member $DeviceName $AlgoSorted -Force
    }

    try {
        $DataSorted | ConvertTo-Json -Depth 10 -ErrorAction Stop | Set-Content $Path
    } catch {
        Write-Log -Level Warn "Could not write MRR stat file for worker $Name"
    }
}

function Get-MiningRigRentalStat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [String]$Name,
        [Parameter(Mandatory = $false)]
        [Int]$RentalId
    )

    $Path   = "Stats\MRR"

    if (-not (Test-Path $Path)) {New-Item $Path -ItemType "directory" > $null}

    $Path = "$($Path)\$($Name)_rental.txt"

    $RentalError = $null

    try {
        $Stat = ConvertFrom-Json (Get-ContentByStreamReader $Path) -ErrorAction Stop
        if ($RentalId -and ($Stat.id -ne $RentalId)) {
            $RentalError = "obsolete"
        }
    } catch {
        $RentalError = "corrupt"
    }
    if ($RentalError) {
        if (Test-Path $Path) {
            Write-Log -Level Warn "Stat file $([IO.Path]::GetFileName($Path)) is $($RentalError) and will be removed. "
            Remove-Item -Path $Path -Force -Confirm:$false
        }
    } else {
        $Stat
    }
}

function Set-MiningRigRentalStat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [String]$Name,
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$Data
    )

    $Path = "Stats\MRR"

    if (-not (Test-Path $Path)) {New-Item $Path -ItemType "directory" > $null}

    $Path = "$($Path)\$($Name)_rental.txt"

    try {
        $Data | ConvertTo-Json -Depth 10 -ErrorAction Stop | Set-Content $Path
    } catch {
        Write-Log -Level Warn "Could not write MRR rental stat file for worker $Name, rental id $($Data.id)"
    }
}

function Get-MiningRigInfo {
[cmdletbinding()]   
param(
    [Parameter(Mandatory = $True)]
    $id,
    [Parameter(Mandatory = $True)]
    [String]$key,
    [Parameter(Mandatory = $True)]
    [String]$secret,
    [Parameter(Mandatory = $True)]
    [int]$cachetime = 86400,
    [Parameter(Mandatory = $False)]
    [hashtable]$rental = @{}
)
    if (-not $id) {return}

    if (-not (Test-Path Variable:Global:MRRInfoCache)) {
        [hashtable]$Global:MRRInfoCache = @{}
        if (Test-Path ".\Data\mrrinfo.json") {
            try {
                $MrrInfo = Get-Content ".\Data\mrrinfo.json" -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            } catch {
                $MrrInfo = @()
            }
            $MrrInfo | Foreach-Object {$Global:MRRInfoCache["$($_.rigid)"] = $_}
        }
    }

    # the port lookup is expensive on the MRR side: ask once per cachetime, plus once when a rig starts a new rental.
    # A rig that got no port is asked again after 10 minutes
    $Now        = (Get-Date).ToUniversalTime()
    $ErrorTime  = [Math]::Min($cachetime,600)
    if ($Rigs_Ids = $id | Where-Object {-not $Global:MRRInfoCache.ContainsKey("$_") -or $Global:MRRInfoCache."$_".port -eq "error" -or $Global:MRRInfoCache."$_".updated -lt $Now.AddSeconds(-$cachetime) -or ($Global:MRRInfoCache."$_".error -and $Global:MRRInfoCache."$_".updated -lt $Now.AddSeconds(-$ErrorTime)) -or ($rental.ContainsKey("$_") -and "$($Global:MRRInfoCache."$_".rental)" -ne "$($rental["$_"])")} | Sort-Object) {
        $Updated = 0
        $PortErrors = @()
        $PortKept   = 0
        @(Invoke-MiningRigRentalRequest "/rig/$($Rigs_Ids -join ";")/port" $key $secret -Timeout 120 | Select-Object) | Foreach-Object {
            $RigPort   = $_.port
            $RigCached = $Global:MRRInfoCache["$($_.rigid)"]
            $RigRental = if ($rental.ContainsKey("$($_.rigid)")) {"$($rental["$($_.rigid)"])"} elseif ($RigCached) {"$($RigCached.rental)"} else {""}
            $RigError  = -not $RigPort -or "$RigPort" -eq "error"
            if ($RigError) {
                # the API answers port "error" at times, also for a rig that is rented and connected. Dropping the rig
                # would end a running rental: keep the last known port, else the shared port 3333 of the failover entries
                if ($RigCached -and $RigCached.port -and "$($RigCached.port)" -ne "error") {
                    $RigPort = $RigCached.port
                    $PortKept++
                } else {
                    $RigPort = 3333
                    $PortErrors += "#$($_.rigid)"
                }
            }
            $Global:MRRInfoCache["$($_.rigid)"] = [PSCustomObject]@{rigid=$_.rigid;port=$RigPort;server=$_.server;rental=$RigRental;error=$RigError;updated=(Get-Date).ToUniversalTime()}
            $Updated++
        }
        if ($PortKept) {
            Write-Log -Level Info "MiningRigRentals: the API returned no port for $PortKept rig$(if ($PortKept -ne 1) {"s"}), keeping the last known port"
        }
        if ($PortErrors.Count) {
            Write-Log -Level Warn "MiningRigRentals: the API returned no port for $($PortErrors.Count) rig$(if ($PortErrors.Count -ne 1) {"s"}), using port 3333: $(($PortErrors | Select-Object -First 5) -join ", ")$(if ($PortErrors.Count -gt 5) {", .."})"
        }
        if ($Updated) {Set-ContentJson -PathToFile ".\Data\mrrinfo.json" -Data $Global:MRRInfoCache.Values -Compress > $null}
    }
    $id | Where-Object {$Global:MRRInfoCache.ContainsKey("$_")} | Foreach-Object {$Global:MRRInfoCache."$_"}
}

function Get-MiningRigRentalsDivisor {
[cmdletbinding()]   
param(
    [Parameter(Mandatory = $True)]
    [String]$unit
)
    Switch (($unit -split "\*")[0]) {
        "kh" {1e3;Break}
        "mh" {1e6;Break}
        "gh" {1e9;Break}
        "th" {1e12;Break}
        default {1}
    }
}

function Get-MiningRigRentalStatus {
[cmdletbinding()]   
param(
    [Parameter(Mandatory = $True)]
    [Int]$RigId,
    [Parameter(Mandatory = $False)]
    [String]$Status = ""
)
    if ($Session.MRRStatus -ne $null) {
        $RigKey = "$RigId"
        if ($Status -eq "") {
            $Session.MRRStatus[$RigKey]
        } else {
            $Session.MRRStatus[$RigKey][$Status]
        }
    }
}

function Set-MiningRigRentalStatus {
[cmdletbinding()]   
param(
    [Parameter(Mandatory = $True)]
    [Int]$RigId,
    [Parameter(Mandatory = $False)]
    [Switch]$Stop,
    [Parameter(Mandatory = $False)]
    [String]$Status = "",
    [Parameter(Mandatory = $False)]
    [int]$SecondsUntilOffline = 180,
    [Parameter(Mandatory = $False)]
    [int]$SecondsUntilRetry = 900
)
    if ($Session.MRRStatus -eq $null) {[hashtable]$Session.MRRStatus = @{}}
    $RigKey = "$RigId"
    if ($Stop) {
        if ($Session.MRRStatus.ContainsKey($RigKey)) {[void]$Session.MRRStatus.Remove($RigKey)}
    } else {
        $time = (Get-Date).ToUniversalTime()
        if ($SecondsUntilOffline -lt 180) {$SecondsUntilOffline = 180}
        if ($SecondsUntilRetry -lt 180) {$SecondsUntilRetry = 180}
        if ($Session.MRRStatus.ContainsKey($RigKey)) {
            if ($Status -eq "extended") {$Session.MRRStatus[$RigKey].extended = $true}
            elseif ($Status -eq "notextended") {$Session.MRRStatus[$RigKey].extended = $false}
            elseif ($Status -eq "extensionmessagesent") {$Session.MRRStatus[$RigKey].extensionmessagesent = $true}
            elseif ($Status -eq "startmessagesent") {$Session.MRRStatus[$RigKey].startmessagesent = $true}
            elseif ($Status -eq "diffmessagesent") {$Session.MRRStatus[$RigKey].diffmessagesent = $true}
            elseif ($Status -eq "diffisok") {$Session.MRRStatus[$RigKey].diffisbadsince = $null;$Session.MRRStatus[$RigKey].diffmessagesent = $false}
            elseif ($Status -eq "diffisbad") {if ($Session.MRRStatus[$RigKey].diffisbadsince -eq $null) {$Session.MRRStatus[$RigKey].diffisbadsince = $time}}
            elseif ($Status -eq "poolofflinemessagesent") {$Session.MRRStatus[$RigKey].poolofflinemessagesent = $true}
            elseif ($Status -eq "online") {$Session.MRRStatus[$RigKey].next = $time;$Session.MRRStatus[$RigKey].wait = $false;$Session.MRRStatus[$RigKey].enable = $true;$Session.MRRStatus[$RigKey].poolofflinemessagesent = $false}
            elseif ($time -ge $Session.MRRStatus[$RigKey].next) {
                if ($Session.MRRStatus[$RigKey].wait) {$Session.MRRStatus[$RigKey].next = $time.AddSeconds($SecondsUntilRetry);$Session.MRRStatus[$RigKey].wait = $Session.MRRStatus[$RigKey].enable = $false}
                else {$Session.MRRStatus[$RigKey].next = $time.AddSeconds($SecondsUntilOffline);$Session.MRRStatus[$RigKey].wait = $Session.MRRStatus[$RigKey].enable = $true}
            }
        } else {$Session.MRRStatus[$RigKey] = [PSCustomObject]@{next = $time;wait = $false;enable = $true;extended = $(if ($Status -eq "extended") {$true} else {$false});extensionmessagesent = $(if ($Status -eq "extensionmessagesent") {$true} else {$false});startmessagesent = $(if ($Status -eq "startmessagesent") {$true} else {$false});diffmessagesent = $(if ($Status -eq "diffmessagesent") {$true} else {$false});diffisbadsince = $null;lastdiff = $null;lastdiffrental = $null;poolofflinemessagesent = $(if ($Status -eq "poolofflinemessagesent") {$true} else {$false})}}
        $Session.MRRStatus[$RigKey].enable
    }
}

function Get-MiningRigRentalAlgos {
    $Name = "MiningRigRentals"

    $Pool_Request = [PSCustomObject]@{}
    try {
        $Pool_Request = Invoke-RestMethodAsync "https://www.miningrigrentals.com/api/v2/info/algos" -tag $Name -cycletime 120
    }
    catch {
    }

    if (-not $Pool_Request.success) {
        Write-Log -Level Warn "Pool API ($Name/info/algos) returned nothing. "
        return
    }

    $Pool_Request.data | Foreach-Object {$_.display = $_.display.Trim()}

    $Pool_Request.data
}

function Get-MiningRigRentalServers {
[cmdletbinding()]   
param(
    [Parameter(Mandatory = $False)]
    $Region
)

    $Name = "MiningRigRentals"

    $Pool_Request = [PSCustomObject]@{}
    try {
        $Pool_Request = Invoke-RestMethodAsync "https://www.miningrigrentals.com/api/v2/info/servers" -tag $Name -cycletime 86400
    }
    catch {
    }

    try {
        $Servers = Get-Content ".\Data\mrrservers.json" -Raw | ConvertFrom-Json
    } catch {
        Write-Log -Level Warn "mrrservers.json missing in Data folder! Cannot run MiningRigRentals"
    }

    if ($Pool_Request.success -and ((Compare-Object @($Pool_Request.data | Select-Object -ExpandProperty name) @($Servers | Select-Object -ExpandProperty name)) -or -not (Test-Path ".\Data\mrrservers.json"))) {
        Set-ContentJson ".\Data\mrrservers.json" -Data @($Pool_Request.data | Sort-Object @{Expression={$_.region -match "^(eu|us)"};Descending=$true},@{Expression={$_.name};Descending=$false}) > $null
        $Servers = @($Pool_Request.data | Foreach-Object {$_})
    }

    if (-not $Region) {$Servers}
    else {
        if ($Region -is [string]) {$Region = @(Get-Region $Region)+@(Get-Region2 "$(Get-Region $Region)")}
        foreach($Region1 in $Region) {
            $RigServer = $Servers.Where({$Region1 -eq "$(Get-Region ($_.region -replace "^eu-"))"},'First',1)
            if ($RigServer) {break}
        }
        if ($RigServer) {$RigServer | Select-Object -First 1} else {$Servers | Select-Object -First 1}
    }
}

function Get-MiningRigRentalRigs {
[cmdletbinding()]   
param(
    [Parameter(Mandatory = $True)]
    [String]$key,
    [Parameter(Mandatory = $True)]
    [String]$secret,
    [Parameter(Mandatory = $True)]
    [String[]]$workers
)
    $regex = "\[($($workers -join '|'))\]"
    try {
        if ($Session.Config.RunMode -eq "Server") {
            Invoke-MiningRigRentalRequestAsync "/rig/mine" $key $secret -cycletime 60 | Where-Object {$_.description -match $regex}
        } else {
            Invoke-MiningRigRentalRequestAsync "/rig/mine" $key $secret -cycletime 60 -regexfld "description" -regex $regex -regexmatch $true
        }
    } catch {
        Write-Log -Level Warn "MiningRigRentals: /rig/mine request failed: $($_.Exception.Message)"
    }
}

function Get-MiningRigRentalsRigID {
[CmdletBinding()]
Param(   
    [Parameter(
        Mandatory = $True,   
        Position = 0,   
        ValueFromPipeline = $True
    )]   
    [string]$worker
)

    $utf8 = [System.Text.Encoding]::UTF8
    $idstr = $null

    try {
        $md5 = [System.Security.Cryptography.MD5CryptoServiceProvider]::new()
        $idstr = [convert]::ToBase64String($md5.ComputeHash($utf8.GetBytes($worker))) -replace "[^a-z0-9]"
    }
    finally {
        if ($md5) { $md5.Dispose() }
    }

    "$($idstr.substring(0,2))$($idstr.substring($idstr.Length-2,2))"
}

function Get-MiningRigRentalsSubst {
[cmdletbinding()]
Param(   
    [Parameter(Mandatory = $True)]
    [string]$Text,
    [Parameter(Mandatory = $True)]
    [hashtable]$Subst
)
    foreach ($i in $Subst.Keys) {$Text = $Text -replace "%$i%", $Subst[$i]}
    "$($Text -replace "[\s+]"," ")"
}

function Get-MiningRigRentalsPoolsData {
[cmdletbinding()]
Param(   
    [Parameter(Mandatory = $False)]
    [Switch]$UpdateLocalCopy,
    [Parameter(Mandatory = $False)]
    [Switch]$Alt
)
    # -Alt loads the fallback provider rows (mrrpoolsalt.json): a second pool per
    # algorithm that only newer clients know about. A missing file is not an error.
    $FileName  = if ($Alt) {"mrrpoolsalt.json"} else {"mrrpoolsall.json"}
    $PoolsData = $null
    try {
        $PoolsData = Invoke-RestMethodAsync "https://api.rbminer.net/data/$($FileName)" -Tag "MiningRigRentals" -cycletime 1800
        if ($PoolsData -is [string]) {$PoolsData = $null}
        if ($UpdateLocalCopy -and $PoolsData) {
            Set-ContentJson -PathToFile ".\Data\$($FileName)" -Data $PoolsData -Compress > $null
        }
    } catch {
        if ($Alt) {
            Write-Log -Level Info "MiningRigRentals: api.rbminer.net/data/$($FileName) not available"
        } else {
            Write-Log -Level Warn "MiningRigRentals: api.rbminer.net/data/$($FileName) could not be reached"
        }
    }
    if (-not $PoolsData -and (Test-Path ".\Data\$($FileName)")) {
        try {
            $PoolsData = Get-ContentByStreamReader ".\Data\$($FileName)" | ConvertFrom-Json -ErrorAction Stop
        } catch {}
    }
    $PoolsData | Where-Object {$_.Algorithm} | Foreach-Object {$_.Algorithm = Get-Algorithm $_.Algorithm}
    $PoolsData
}

function Get-MiningRigRentalsRigPool {
[cmdletbinding()]
Param(
    [Parameter(Mandatory = $False)]
    $PoolsData,
    [Parameter(Mandatory = $False)]
    [String]$Algorithm = "",
    [Parameter(Mandatory = $False)]
    [String]$ExcludeHost = ""
)
    # best row of a pool data set for an algorithm: non-SSL, with a port, own region first
    $PoolsData | Where-Object {$_.Algorithm -eq $Algorithm -and -not $_.SSL -and $_.Port -and $_.Host -ne $ExcludeHost} | Sort-Object -Descending {$_.Region -eq $Session.Config.Region}, {$ix = $Session.Config.DefaultPoolRegion.IndexOf($_.Region);[int]($ix -ge 0)*(100-$ix)} | Select-Object -First 1
}

function Test-MiningRigRentalsOwnPool {
[cmdletbinding()]
Param(
    [Parameter(Mandatory = $False)]
    $Pool
)
    # a pool entry on a rig that RainbowMiner put there (donate worker mrx, legacy rbm.worker1)
    ($Pool.user -match "[./]mrx(#|$)") -or ($Pool.pass -match "^@?mrx(:|$)") -or ($Pool.pass -match "=mrx") -or ($Pool.user -eq "rbm.worker1")
}

function Get-MiningRigRentalGroups {
[cmdletbinding()]   
param(
    [Parameter(Mandatory = $True)]
    [String]$key,
    [Parameter(Mandatory = $True)]
    [String]$secret,
    [Parameter(Mandatory = $False)]
    [String[]]$workers,
    [Parameter(Mandatory = $False)]
    [Int]$Cache = 0
)
    if ($Result = Invoke-MiningRigRentalRequest "/riggroup" $key $secret -Cache $Cache) {
        $Result.PSObject.Properties.Value | Where-Object {-not $Workers.Count -or "$($_.name -replace "^RBM-")" -in $Workers}
    }
}
