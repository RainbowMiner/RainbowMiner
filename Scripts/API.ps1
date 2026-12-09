param([int]$ThreadID,$APIHttpListener,$CurrentPwd)

Set-Location $CurrentPwd

if ($API.Debug -and -not $psISE -and $Session.LogLevel -ne "Silent") {Start-Transcript ".\Logs\API$($ThreadID)_$(Get-Date -Format "yyyy-MM-dd_HH-mm-ss").txt"}

$ProgressPreference = "SilentlyContinue"

$BasePath = Join-Path $PWD "web"

Set-OsFlags

function ConvertFrom-APIJson {
    param($Data)
    # the Core stores the API payloads as UTF-8 byte arrays (RBMToolBox writer)
    if ($Data -is [byte[]]) {$Data = [System.Text.Encoding]::UTF8.GetString($Data)}
    if ($Data) {ConvertFrom-Json $Data -ErrorAction Ignore}
}

$GCStopWatch = [System.Diagnostics.StopWatch]::New()
$GCStopWatch.Start()
$GCRuns = 0

$EnableFixBigInt = (Get-Command "Invoke-GetUrlAsync").parameters.fixbigint -ne $null

# -NoTypeInformation is obsolete since PowerShell 7.7 (warns on every use), but Windows PowerShell 5.1 still needs it
$CsvCompat = if ($PSVersionTable.PSVersion.Major -lt 6) {@{NoTypeInformation = $true}} else {@{}}

While ($APIHttpListener.IsListening -and -not $API.Stop) {
    $Data    = $null
    $Context = $null

    $task = $APIHttpListener.GetContextAsync()
    while(-not $Context -and -not $API.Stop){
        if($task.Wait(500)){$Context = $task.Result}
        if (-not $Context) {Start-Sleep -Milliseconds 100}
    }

    if ($API.Stop) {Break}

    $Response = $Context.Response
	[void]$Response.Headers.Add("Accept-Encoding","gzip");
	[void]$Response.Headers.Add("Server","RainbowMiner API on $($API.MachineName) [$($ThreadID)]");
	[void]$Response.Headers.Add("X-Powered-By","Microsoft PowerShell");

    $Request         = $Context.Request
	$InputStream     = $Request.InputStream
	$ContentEncoding = $Request.ContentEncoding

	# Get query and post parameters
	$Parameters = Get-QueryParameters -Request $Request -InputStream $InputStream -ContentEncoding $ContentEncoding

    # Determine the requested resource and parse query strings
    $Path = $Request.Url.LocalPath

    if ($API.Debug) {
        Write-ToFile -FilePath "Logs\requests$($ThreadID)_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "$Path $($Parameters | ConvertTo-Json -Depth 10 -Compress)" -Append -Timestamp
    }

    # Create the defaults for associated settings
    $ContentType     = "application/json"
    $StatusCode      = [System.Net.HttpStatusCode]::OK
    $ContentFileName = ""
    $CacheControl    = $null
    $LastModified    = $null

    if ($Path -match $API.RandTag) {$Path = "/stop";$API.APIauth = $false}

    $IsAuth = $true

    $RemoteIP   = "$($Request.RemoteEndPoint)" -replace ":\d+$" -replace "^\[(.+)\]$", '$1'
    $RemoteAuth = $API.RemoteAPI -and $API.APIauth
    
    if ($RemoteAuth -or $API.AllowIPs) {
    
        $IsAuth = (-not $RemoteAuth -or ($Context.User.Identity.IsAuthenticated -and $Context.User.Identity.Name -eq $API.APIuser -and $Context.User.Identity.Password -eq $API.APIpassword)) -and (-not $API.AllowIPs -or $RemoteIP -eq "" -or ($API.AllowIPs | Where-Object { Test-IPInRange -IP $RemoteIP -Pattern $_ } | Measure-Object).Count)

        if ($API.MaxLoginAttempts -gt 0 -and $RemoteIP -ne "") {

            $AuthNow = (Get-Date).ToUniversalTime()

            if ($IsAuth) {
                if ($APIAccessDB.ContainsKey($RemoteIP)) {
                    if ($APIAccessDB[$RemoteIP].BlockedUntil -ne $null -and ($APIAccessDB[$RemoteIP].BlockedUntil -ge $AuthNow)) {
                        $IsAuth = $false
                    } else {
                        [void]$APIAccessDB.Remove($RemoteIP)
                    }
                }
            } else {
                if (-not $APIAccessDB.ContainsKey($RemoteIP)) {
                    $APIAccessDB[$RemoteIP] = [PSCustomObject]@{
                        FailedCount  = 0
                        LastFailed   = $null
                        BlockedUntil = $null
                    }
                } elseif ($APIAccessDB[$RemoteIP].LastFailed -ne $null -and ($APIAccessDB[$RemoteIP].LastFailed -lt $AuthNow.AddSeconds(-$API.BlockLoginAttemptsTime))) {
                    $APIAccessDB[$RemoteIP].FailedCount = 0
                    $APIAccessDB[$RemoteIP].BlockedUntil = $null
                }

                $APIAccessDB[$RemoteIP].FailedCount++
                $APIAccessDB[$RemoteIP].LastFailed = $AuthNow

                if ($APIAccessDB[$RemoteIP].FailedCount -gt $API.MaxLoginAttempts) {
                    $APIAccessDB[$RemoteIP].BlockedUntil = $AuthNow.AddSeconds($API.BlockLoginAttemptsTime)
                }
            }
        }
    }

    if(-not $IsAuth) {
        $Data        = "Access denied"
        $StatusCode  = [System.Net.HttpStatusCode]::Unauthorized
        $ContentType = "text/html"
    } else {
        # Set the proper content type, status code and data for each resource
        Switch($Path) {
        "/version" {
            $Data = ConvertTo-Json $API.Version -ErrorAction Ignore -Depth 10
            break
        }
        "/info" {
            $Data = $API.Info
            break
        }
        "/remoteip" {
            $Data = if ($API.RemoteIP) {ConvertTo-Json $API.RemoteIP -ErrorAction Ignore -Depth 10} else {$null}
            break
        }
        "/console" {
            $CountLines = 0
            $ConsoleTimestamp = [int]$(if (Test-Path ".\Logs\console.txt") {Get-UTCToUnix (Get-Item ".\Logs\console.txt" -ErrorAction Ignore).LastWriteTime} else {0})
            
            $CurrentConsole = if (-not $Parameters.ts -or ($ConsoleTimestamp -ne $Parameters.ts)) {[String]::Join("`n",@(Get-ContentByStreamReader -FilePath ".\Logs\console.txt" -ExpandLines | Where-Object {
                if ($_ -match "^\*+$") {$CountLines++}
                else {
                    $CountLines -eq 2 -and $_ -notmatch "console.txt"
                }
            } | Foreach-Object {
                $_ -replace "\x1B\[[;\d]+m"
            }))} else {'*'}

            $CurrentMiners = @()
            if (($IsLinux -or -not $Session.Config.ShowMinerWindow) -and $API.RunningMiners) {
                $RunningMiners = ConvertFrom-APIJson $API.RunningMiners
                $CurrentMiners = @($RunningMiners | Where-Object {$_.LogFile -and (Test-Path $_.LogFile)} | Sort-Object -Property Name | Foreach-Object {
                    [PSCustomObject]@{
                        Name = "$($_.DeviceModel) $($_.BaseName)"
                        Content = [String]::Join("`n",@(Get-Content $_.LogFile -Tail 20 -ErrorAction Ignore | Foreach-Object {$_ -replace "\x1B\[[;\d]+m"}))
                    }
                })
            }

            $Data = ConvertTo-Json ([PSCustomObject]@{Content = $CurrentConsole; Miners = $CurrentMiners; Timestamp = $ConsoleTimestamp; CmdMenu = $API.CmdMenu; CmdKey = $API.CmdKey})

            $RunningMiners = $CurrentMiners = $CurrentConsole = $ConsoleTimestamp = $null
            Remove-Variable -Name RunningMiners, CurrentMiners, CurrentConsole, ConsoleTimestamp -ErrorAction Ignore
            break
        }
        "/cmdkey" {
            $API.CmdKey = $Parameters.CmdKey
            $Data = ConvertTo-Json $API.CmdKey
            break
        }
        "/cpuinfo" {
            $Data = $API.CPUinfo
            break
        }
        "/sysinfo" {
            $Data = if ($Session.SysInfo) {ConvertTo-Json $Session.SysInfo -ErrorAction Ignore -Depth 10} else {"{}"}
            break
        }
        "/uptime" {
            $Timer = Get-UpTime
            $Data = ConvertTo-Json ([PSCustomObject]@{
                                        AsString = "{0:d}.{1:d2}:{2:d2}:{3:d2}" -f ($Timer.Days,$Timer.Hours,$Timer.Minutes,$Timer.Seconds+[int]($Timer.Milliseconds/1000))
                                        Seconds  = [int64]$Timer.TotalSeconds
                                    }) -Depth 10
            $Timer = $null
            Remove-Variable -Name Timer -ErrorAction Ignore
            break
        }
        "/systemuptime" {
            $Timer = Get-UpTime -System
            $Data = ConvertTo-Json ([PSCustomObject]@{
                                        AsString = "{0:d}.{1:d2}:{2:d2}:{3:d2}" -f ($Timer.Days,$Timer.Hours,$Timer.Minutes,$Timer.Seconds+[int]($Timer.Milliseconds/1000))
                                        Seconds  = [int64]$Timer.TotalSeconds
                                    }) -Depth 10
            $Timer = $null
            Remove-Variable -Name Timer -ErrorAction Ignore
            break
        }
        "/isserver" {
            $Data = [PSCustomObject]@{Status=$API.IsServer} | ConvertTo-Json -Depth 10
            break
        }
        "/activeminers" {
            $Data = if ($API.ActiveMiners) {$API.ActiveMiners} else {"[]"}
            break
        }
        "/runningminers" {
            $Data = if ($API.RunningMiners) {$API.RunningMiners} else {"[]"}
            Break
        }
        "/failedminers" {
            $Data = if ($API.FailedMiners) {$API.FailedMiners} else {"[]"}
            Break
        }
        "/remoteminers" {
            if ($Parameters.Mode -eq "miners") {
                $AllMiners = @($API.RemoteMiners | Where-Object {$_.online} | Foreach-Object {
                    $Worker = $_.worker
                    $_.data | Foreach-Object {
                        $Data = ConvertTo-Json $_ -ErrorAction Ignore -Depth 10 | ConvertFrom-Json -ErrorAction Ignore
                        $Data | Add-Member Worker $Worker -Force -PassThru
                    }
                } | Select-Object)
                $Data = if ($AllMiners) {ConvertTo-Json $AllMiners -Depth 10} else {"[]"}
                $AllMiners = $null
                Remove-Variable -Name AllMiners -ErrorAction Ignore
            } else {
                $Data = if ($API.RemoteMiners) {ConvertTo-Json $API.RemoteMiners -Depth 10} else {"[]"}
            }
            Break
        }
        "/minersneedingbenchmark" {
            $Data = if ($API.MinersNeedingBenchmark) {$API.MinersNeedingBenchmark} else {"[]"}
            Break
        }
        "/minerinfo" {
            $Data = if (Test-Path ".\Data\minerinfo.json") {Get-ContentByStreamReader ".\Data\minerinfo.json"} else {"[]"}
            Break
        }
        "/minerspeeds" {
            $Data = if (Test-Path ".\Data\minerspeeds.json") {Get-ContentByStreamReader ".\Data\minerspeeds.json"} else {"[]"}
            Break
        }
        "/pools" {
            $Data = if ($API.Pools) {$API.Pools} else {"[]"}
            Break
        }
        "/allpools" {
            $Data = if ($API.AllPools) {$API.AllPools} else {"[]"}
            Break
        }
        "/newpools" {
            $Data = if (Test-Path ".\Data\newpools.json") {Get-ContentByStreamReader ".\Data\newpools.json"} else {"[]"}
            Break
        }
        "/algorithms" {
            $Data = if ($API.Algorithms) {ConvertTo-Json $API.Algorithms -Depth 10} else {"[]"}
            Break
        }
        "/miners" {
            $Data = if (Test-Path ".\Data\miners.json") {Get-ContentByStreamReader ".\Data\miners.json"} else {"[]"}
            Break
        }
        "/fastestminers" {
            $Data = if ($API.FastestMiners) {$API.FastestMiners} else {"[]"}
            Break
        }
        "/availminers" {
            $Data = if ($Session.AvailMiners) {ConvertTo-Json $Session.AvailMiners -Depth 10} else {"[]"}
        }
        "/availminerstats" {
            $Data = if ($Session.AvailMiners) {
                ConvertTo-Json @($Session.AvailMiners | Foreach-Object {
                    [PSCustomObject]@{
                        Name = $_
                        Statcount = (Get-ChildItem ".\Stats\Miners" -File -Filter "*-$($_)-*_Hashrate.txt" | Measure-Object).Count
                    }
                }) -Depth 10
            } else {"[]"}
        }
        "/disabled" {
            $Data = ConvertTo-Json @((Get-Stat -Disabled).Keys | Select-Object) -Depth 10
            Break
        }
        "/getwtmurls" {
            $WTMdata = Get-WhatToMineData
            $WTMdata_algos = @($WTMdata | Where-Object {$_.id} | Foreach-Object {if ($_.algo -eq "ProgPow") {"ProgPowZ","ProgPowSero"} else {$_.algo}} | Select-Object)
            $WTMdata_result = [hashtable]@{}
            if ($API.FastestMiners) {
                $API_FastestMiners = ConvertFrom-APIJson $API.FastestMiners
                $API_FastestMiners | Where-Object {$_.BaseAlgorithm -notmatch '-' -and $_.DeviceModel -notmatch '-' -and $WTMdata_algos -icontains $_.BaseAlgorithm} | Group-Object -Property DeviceModel | Foreach-Object {
                    $Group = $_.Group
                    $WTMdata_result[$_.Name] = "https://whattomine.com/coins?$(@($WTMdata | Where-Object {$_.id} | Foreach-Object {$Algo = @(if ($_.algo -eq "ProgPow") {"ProgPowZ","ProgPowSero"} else {$_.algo});if (($One = $Group | Where-Object {$_.BaseAlgorithm -in $Algo} | Select-Object -First 1) -and (($OneHR = if ($One.HashRates."$($One.BaseAlgorithm)") {$One.HashRates."$($One.BaseAlgorithm)"} elseif ($One.HashRates."$($One.BaseAlgorithm)-$($One.DeviceModel)") {$One.HashRates."$($One.BaseAlgorithm)-$($One.DeviceModel)"} else {$One.HashRates."$($One.BaseAlgorithm)-GPU"}) -gt 0)) {"$($_.id)=true&factor[$($_.id)_hr]=$([Math]::Round($OneHR/$_.factor,3))&factor[$($_.id)_p]=$([int]$One.PowerDraw)"} else {"$($_.id)=false&factor[$($_.id)_hr]=$(if ($_.id -eq "eth") {"0.000001"} else {"0"})&factor[$($_.id)_p]=0"}}) -join '&')&factor[cost]=$(if ($Session.Config.UsePowerPrice) {[Math]::Round($API.CurrentPowerPrice*$(if ($Session.Config.PowerPriceCurrency -ne "USD" -and $Rates."$($Session.Config.PowerPriceCurrency)") {$Rates.USD/$Rates."$($Session.Config.PowerPriceCurrency)"} else {1}),4)} else {0})&sort=Profitability24&volume=0&revenue=24h&dataset=$($Session.Config.WorkerName)&commit=Calculate"
                }
            }
            $Data = ConvertTo-Json $WTMdata_result -Depth 10
            
            $API_FastestMiners = $Group = $WTMdata = $WTMdata_algos = $WTMdata_result = $null
            Remove-Variable -Name API_FastestMiners, Group, WTMdata, WTMdata_algos, WTMdata_result -ErrorAction Ignore
            Break
        }
        "/loadconfigjson" {
            $ConfigName = if ($Parameters.ConfigName) {$Parameters.ConfigName} else {"Config"}

            $ConfigActual = Get-ConfigContent $ConfigName

            $Success = $false
            $Data = $null
            if ($Session.ConfigFiles[$ConfigName].Healthy -and (Test-Path $Session.ConfigFiles[$ConfigName].Path)) {
                try {
                    $Data = Get-ContentByStreamReader $Session.ConfigFiles[$ConfigName].Path -ThrowError
                    $Success = $true
                } catch {
                    Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Error reading config file $($Session.ConfigFiles[$ConfigName].Path): $($_.Exception.Message)" -Append -Timestamp
                }
            }

            if ($Success -and $Data) {
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$true;Data=$Data}) -Depth 10
            } else {
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$false}) -Depth 10
            }

            $ConfigName = $ConfigActual = $null
            Remove-Variable -Name ConfigName, ConfigActual -ErrorAction Ignore
            Break
        }
        "/saveconfigjson" {
            if ($API.LockConfig) {
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$false}) -Depth 10
                Break;
            }

            $ConfigName = if ($Parameters.ConfigName) {$Parameters.ConfigName} else {"Config"}

            $Success = $false
            if ("$($Parameters.Data)" -ne "") {
                try {
                    $Data = $Parameters.Data | ConvertFrom-Json -ErrorAction Stop
                    $ConfigActual = Get-ConfigContent $ConfigName
                    $ChangeTag = Get-ContentDataMD5hash($ConfigActual)
                    $Success = Set-ContentJson -PathToFile $Session.ConfigFiles[$ConfigName].Path -Data $Data -MD5hash $ChangeTag
                } catch {
                    Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Error writing config file $($Session.ConfigFiles[$ConfigName].Path): $($_.Exception.Message)" -Append -Timestamp
                }
            }

            $Data = ConvertTo-Json ([PSCustomObject]@{Success=$Success}) -Depth 10

            $ConfigName = $ConfigActual = $ChangeTag = $Success = $null
            Remove-Variable -Name ConfigName, ConfigActual, ChangeTag, Success -ErrorAction Ignore
            Break
        }
        "/loadconfig" {
            $ConfigName = if ($Parameters.ConfigName) {$Parameters.ConfigName} else {"Config"}
            if ($ConfigName -eq "Config") {
                $ConfigSetup = Get-ChildItemContent ".\Data\ConfigDefault.ps1"
                $ConfigParameters = @{}
                $Session.DefaultValues.Keys | Where-Object {$_ -ne "SetupOnly"} | ForEach-Object {
                    $val = $Session.DefaultValues[$_]
                    if ($ConfigSetup.$_ -ne $null) {$val = $ConfigSetup.$_}
                    if ($val -is [array]) {$val = $val -join ','}
                    [void]$ConfigParameters.Add($_ , $val)
                }
                $ConfigActual = Get-ChildItemContent $Session.ConfigFiles["Config"].Path -Force -Parameters $ConfigParameters
                $Data = ConvertTo-Json $ConfigActual -Depth 10
            } else {
                $ConfigActual = Get-ConfigContent $ConfigName
                if (-not $Session.ConfigFiles[$ConfigName].Healthy) {
                    $Data = "[]"
                } else {
                    if ($ConfigName -eq "Miners") {
                        $Data = ConvertTo-Json @($ConfigActual.PSObject.Properties | Foreach-Object {
                            $MinerName = $_.Name -replace "-.+$"
                            $MinerDevice = $_.Name -replace "^.+?-"
                            $_.Value | Foreach-Object {
                                [PSCustomObject]@{
                                    Name               = $MinerName
                                    Device             = $MinerDevice
                                    MainAlgorithm      = $_.MainAlgorithm
                                    SecondaryAlgorithm = $_.SecondaryAlgorithm
                                    Params             = $_.Params
                                    MSIAprofile        = $_.MSIAprofile
                                    OCprofile          = $_.OCprofile
                                    Difficulty         = $_.Difficulty
                                    Penalty            = $_.Penalty
                                    Disable            = $_.Disable
                                    Tuning             = $_.Tuning
                                }
                            }
                        }) -Depth 10 -Compress
                    } elseif ($ConfigName -eq "Pools") {
                        $PoolSetup = Get-ChildItemContent ".\Data\PoolsConfigDefault.ps1"
                        if ($Parameters.PoolName) {
                            if ($Parameters.PoolName -in @("ls","list")) {
                                $RealConfig = if ($Session.UserConfig) {$Session.UserConfig} else {$Session.Config}
                                $Data = ConvertTo-Json @($ConfigActual.PSObject.Properties.Name | Foreach-Object {"$($_)$(if ($_ -in $RealConfig.PoolName) {"*"})"} | Sort-Object -Unique)
                            } else {
                                $Data = ConvertTo-Json ([PSCustomObject]@{
                                    PoolName = $Parameters.PoolName
                                    Config = $ConfigActual."$($Parameters.PoolName)"
                                    Setup  = $PoolSetup."$($Parameters.PoolName)"
                                }) -Depth 10 -Compress
                            }
                        } else {
                            $Data = ConvertTo-Json ([PSCustomObject]@{
                                Pools = $ConfigActual
                                Setup = $PoolSetup
                            }) -Depth 10 -Compress
                        }
                    } else {
                        $Data = ConvertTo-Json $ConfigActual -Depth 10 -Compress
                    }
                }
            }
            $ConfigName = $ConfigSetup = $ConfigParameters = $ConfigActual = $MinerName = $MinerDevice = $PoolSetup = $RealConfig = $null
            Remove-Variable -Name ConfigName, ConfigSetup, ConfigParameters, ConfigActual, MinerName, MinerDevice, PoolSetup, RealConfig -ErrorAction Ignore
            Break
        }
        "/saveconfig" {
            if ($API.LockConfig) {
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$false}) -Depth 10
                Break;
            }

            $ConfigName = if ($Parameters.ConfigName) {$Parameters.ConfigName} else {"Config"}

            $ConfigActual = Get-ConfigContent $ConfigName

            $ConfigChanged = 0

            if ($ConfigName -eq "Config") {

                $ConfigSetup = Get-ChildItemContent ".\Data\ConfigDefault.ps1"
                $ConfigParameters = @{}
                $Session.DefaultValues.Keys | Where-Object {$_ -ne "SetupOnly"} | ForEach-Object {
                    $val = $Session.DefaultValues[$_]
                    if ($ConfigSetup.$_ -ne $null) {$val = $ConfigSetup.$_}
                    if ($val -is [array]) {$val = $val -join ','}
                    [void]$ConfigParameters.Add($_ , $val)
                }

                $DataSaved = [hashtable]@{}

                $Parameters.PSObject.Properties.Name | Where-Object {$ConfigActual.$_ -ne $null} | Foreach-Object {
                    if ($_ -eq "APIpassword" -or $_ -eq "ServerPassword") {
                        if ($Parameters."Reset$_") {
                            $DataSaved[$_] = ""
                        } elseif ($Parameters.$_ -ne "") {
                            $DataSaved[$_] = $Parameters.$_
                        } else {
                            $DataSaved[$_] = $ConfigActual.$_
                        }                 
                    } else {
                        $DataSaved[$_] = "$(if ($Parameters.$_ -is [System.Collections.ArrayList]) {($Parameters.$_ | Foreach-Object {$_.Trim()}) -join ","} else {$Parameters.$_.Trim()})"
                    }

                    if ($ConfigParameters.ContainsKey($_) -and $DataSaved[$_] -eq $ConfigParameters[$_]) {
                        $DataSaved[$_] = "`$$_"
                    }

                    if ($DataSaved[$_] -ne "$($ConfigActual.$_)") {
                        $ConfigChanged++
                        $ConfigActual.$_ = $DataSaved[$_]
                    }
                }

                if ($ConfigActual.MinerStatusKey -eq "new") {
                    $ConfigActual.MinerStatusKey = Get-MinerStatusKey
                    $ConfigChanged++
                }

                #reset checkbox-arrays
                $Parameters.savearrays | Where-Object {$Parameters.$_ -eq $null} | Foreach-Object {
                    $DataSaved[$_] = ""
                    if ($DataSaved[$_] -ne "$($ConfigActual.$_)") {
                        $ConfigChanged++
                        $ConfigActual.$_ = $DataSaved[$_]
                    }
                }
            } elseif ($ConfigName -eq "Pools") {

                $PoolName = $Parameters.PoolName

                if ($PoolName -and $ConfigActual.$PoolName) {
                    $DataSaved = [PSCustomObject]@{}

                    $NewCoin = "$($Parameters.AddNewCoin)".Trim().ToUpper()

                    if ($NewCoin -ne "" -and $ConfigActual.$NewCoin -eq $null) {
                        $DataSaved | Add-Member $NewCoin "$($Parameters.AddNewCoinWallet.Trim())"
                        $DataSaved | Add-Member "$($NewCoin)-Params" "$($Parameters.AddNewCoinParams.Trim())"

                        $ConfigActual.$PoolName | Add-Member $NewCoin "$($Parameters.AddNewCoinWallet.Trim())" -Force
                        $ConfigActual.$PoolName | Add-Member "$($NewCoin)-Params" "$($Parameters.AddNewCoinParams.Trim())" -Force
                        $ConfigChanged++
                    }

                    $Parameters.PSObject.Properties.Name | Where-Object {$_ -notmatch "^AddNewCoin" -and ($ConfigActual.$PoolName.$_ -ne $null -or $_ -match "-Params$")} | Foreach-Object {
                        $Value = $Parameters.$_.Trim()

                        $Type = Switch($_) {
                            #Common
                            "Penalty" {"float"}
                            "MaxAllowedLuck" {"float"}
                            "MaxMarginOfError" {"float"}
                            "MaxTimeSinceLastBlock" {"timespan"}
                            "MaxTimeToFind" {"timespan"}
                            "SwitchingHysteresis" {"float"}

                            #MiningRigRentals
                            "PriceBTC" {"float"}
                            "PriceFactor" {"float"}
                            "AutoCreateMinProfitPercent" {"float"}
                            "AutoCreateMinCPUProfitBTC" {"float"}
                            "MinHours" {"int"}
                            "MaxHours" {"int"}
                            "AutoCreateMaxMinHours" {"int"}
                            "AutoPriceModifierPercent" {"float"}
                            "AutoUpdateMinPriceChangePercent" {"float"}
                            "PowerDrawFactor" {"float"}
                            "AutoExtendTargetPercent" {"float"}
                            "AutoExtendMaximumPercent" {"float"}
                            "AutoBonusExtendForHours" {"float"}
                            "AutoBonusExtendByHours" {"float"}
                            "PauseBetweenRentals" {"timespan"}
                            "ExtensionMessageTime" {"timespan"}
                            "PriceFactorMin" {"float"}
                            "PriceFactorDecayPercent" {"float"}
                            "PriceFactorDecayTime" {"timespan"}
                            "UpdateInterval" {"timespan"}

                            default {
                                if ($_ -match "^Allow|Enable|Disable") {"bool"} else {$null}
                            }
                        }

                        if ($Type) {
                            $Value = Switch($Type) {
                                "bool" {"$([int](Get-Yes $Value))"}
                                "float" {ConvertTo-DecimalString $Value}
                                "int" {"$([int]($Value -replace ",","." -replace "[^0-9`-`.]+"))"}
                                "timespan" {"$($Value -replace ",","." -replace "[^0-9smhdw`.]+"  -replace "([A-Z])[A-Z]+","`$1")"}
                                default {$Value}
                            }
                        }

                        if ($ConfigActual.$PoolName.$_ -ne $null) {
                            if ("$($Value)" -ne "$($ConfigActual.$PoolName.$_)") {
                                $ConfigActual.$PoolName.$_ = $Value
                                $DataSaved | Add-Member $_ $Value
                                $ConfigChanged++
                            }
                        } else {
                            $ConfigActual.$PoolName | Add-Member $_ "$($Value)" -Force
                            $DataSaved | Add-Member $_ $Value
                        }
                    }
                }

            } elseif ($ConfigName -eq "Coins") {
                $Parameters.Coins | Foreach-Object {
                    $CoinSymbol = $_
                    $CoinSymbol_Real = if ($CoinSymbol -eq "NewCoin") {"$($Parameters."Newcoin--CoinSymbol")".Trim().ToUpper()} else {$CoinSymbol}

                    if ($CoinSymbol_Real) {
                        if ($CoinSymbol -ne "NewCoin" -and $Parameters."$($CoinSymbol)--RemoveCoin") {
                            if ($ConfigActual.$CoinSymbol) {
                                [void]$ConfigActual.PSObject.Properties.Remove($CoinSymbol)
                                $ConfigChanged++
                            }
                        } else {
                            $DataSaved = [PSCustomObject]@{}
                            @("Wallet","Penalty","MinHashrate","MinWorkers","MaxTimeToFind","PostBlockMining","MinProfitPercent","EnableAutoPool","Comment") | Foreach-Object {
                                $Value = $Parameters."$($CoinSymbol)--$($_)"
                                $Value = Switch ($_) {
                                    "Penalty"          {ConvertTo-DecimalString $Value}
                                    "MinHashrate"      {"$($Value -replace ",","." -replace "[^0-9kMGTPH`.]+" -replace "([A-Z]{2})[A-Z]+","`$1")"}
                                    "MinWorkers"       {"$($Value -replace ",","." -replace "[^0-9kMGTPH`.]+" -replace "([A-Z])[A-Z]+","`$1")"}
                                    "MaxTimeToFind"    {"$($Value -replace ",","." -replace "[^0-9smhdw`.]+"  -replace "([A-Z])[A-Z]+","`$1")"}
                                    "PostBlockMining"  {"$($Value -replace ",","." -replace "[^0-9smhdw`.]+"  -replace "([A-Z])[A-Z]+","`$1")"}
                                    "MinProfitPercent" {(ConvertTo-DecimalString $Value) -replace "^-"}
                                    "EnableAutoPool"   {"$([int](Get-Yes $Value))"}
                                    default {$Value.Trim()}
                                }
                                
                                $DataSaved | Add-Member $_ $Value

                                if ($CoinSymbol -eq "NewCoin" -or $Value -ne "$($ConfigActual.$CoinSymbol.$_)") {
                                    $ConfigChanged++
                                }
                            }

                            if ($CoinSymbol -eq "NewCoin") {
                                $i=0
                                do {
                                    $CoinSymbol = "$($CoinSymbol_Real)$(if ($i) {"-$($i)"})"
                                    $i++
                                } while ([bool]$ConfigActual.PSObject.Properties["$($CoinSymbol)"])
                            }
                            $ConfigActual | Add-Member $CoinSymbol $DataSaved -Force
                        }
                    }
                }
                $Sorted = [PSCustomObject]@{}
                $ConfigActual.PSObject.Properties.Name | Sort-Object | Foreach-Object {                
                    $Sorted | Add-Member $_ $ConfigActual.$_ -Force
                }
                $ConfigActual = $Sorted
            }

            if ($ConfigChanged -and ($ConfigPath = Get-ConfigPath $ConfigName)) {
                Set-ContentJson -PathToFile $ConfigPath -Data $ConfigActual > $null
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$true;Data=$DataSaved}) -Depth 10
            } else {
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$false}) -Depth 10
            }

            $ConfigName = $ConfigPath = $ConfigSetup = $ConfigParameters = $ConfigActual = $ConfigChanged = $DataSaved = $PoolName = $NewCoin = $Value = $Type = $CoinSymbol = $i = $Sorted = $null
            Remove-Variable -Name ConfigName, ConfigPath, ConfigSetup, ConfigParameters, ConfigActual, ConfigChanged, DataSaved, PoolName, NewCoin, Value, Type, CoinSymbol, i, Sorted -ErrorAction Ignore
            Break
        }
        "/loadminerstats" {
            

            Break
        }
        "/saveminerstats" {
            $Miner = "$(if ($Parameters.MinerName -and $Parameters.MinerName -ne "all") {$Parameters.MinerName -replace "[^A-Za-z0-9]"} else {"all"})"
            if ($Miner -eq "all" -or $Session.AvailMiners -contains $Miner) {
                $ZipDate     = Get-Date -Format "yyyy-MM-dd"
                $ZipFileName = "minerstats-$($Miner)-$($ZipDate).zip"
                $ZipPath     = Join-Path (Resolve-Path ".\Logs") $ZipFileName
                $StatsPath   = Join-Path (Resolve-Path ".\Stats\Miners") "*$(if ($Miner -ne "all") {"-$($Miner)-*"})_HashRate.txt"
                if ($IsWindows) {
                    $Params = @{
                        FilePath     = "7z.exe"
                        ArgumentList = "a `"$($ZipPath)`" `"$($StatsPath)`" -y -tzip"
                        WindowStyle  = "Hidden"
                    }
                } else {
                    $Params = @{
                        FilePath     = "7z"
                        ArgumentList = "a `"$($ZipPath)`" `"$($StatsPath)`" -y -tzip"
                    }
                }

                $Params.PassThru = $true
                (Start-Process @Params).WaitForExit()>$null

                $Data = [System.IO.File]::ReadAllBytes($ZipPath)
                $ContentType = Get-MimeType ".zip"
                $ContentFileName = $ZipFileName

                Remove-Item $ZipPath -Force -ErrorAction Ignore
            }
            $Miner = $ZipDate = $ZipFileName = $ZipPath = $StatsPath = $Params = $null
            Remove-Variable -Name Miner, ZipDate, ZipFileName, ZipPath, StatsPath, Params -ErrorAction Ignore
            Break
        }
        "/minerstatsbackups" {
            $Data = ConvertTo-Json @(Get-MinerStatsBackups | Select-Object) -Depth 10
            Break
        }
        "/minerstatsbackup" {
            # Action=create|restore|delete (POST) or download (GET), Name=<backup zip name>,
            # Mode=missing restores only the stats that do not exist today
            $BackupAction = "$($Parameters.Action)".Trim().ToLower()
            $BackupName   = "$($Parameters.Name)".Trim()
            $BackupMode   = "$($Parameters.Mode)".Trim().ToLower()
            if ($BackupAction -eq "download") {
                if ($BackupPath = Get-MinerStatsBackupPath -Name $BackupName) {
                    $Data = [System.IO.File]::ReadAllBytes($BackupPath)
                    $ContentType = Get-MimeType ".zip"
                    $ContentFileName = $BackupName
                } else {
                    $Data = ConvertTo-Json ([PSCustomObject]@{Success=$false;Error="Backup not found"}) -Depth 10
                }
            } else {
                $Success = $false
                $ErrMsg  = ""
                $Result  = $null
                if ($BackupAction -in @("restore","delete") -and $API.LockConfig) {
                    $ErrMsg = "The configuration is locked (APIlockConfig in config.txt)"
                } else {
                    try {
                        if ($BackupAction -eq "create") {$Result = New-MinerStatsBackup}
                        elseif ($BackupAction -eq "restore") {$Result = Restore-MinerStatsBackup -Name $BackupName -OnlyMissing:($BackupMode -eq "missing")}
                        elseif ($BackupAction -eq "delete") {Remove-MinerStatsBackup -Name $BackupName}
                        else {throw "Unknown action"}
                        $Success = $true
                    } catch {
                        $ErrMsg = "$($_.Exception.Message)"
                    }
                }
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$Success;Error=$ErrMsg;Result=$Result}) -Depth 10
            }
            $BackupAction = $BackupName = $BackupMode = $BackupPath = $Success = $ErrMsg = $Result = $null
            Remove-Variable -Name BackupAction, BackupName, BackupMode, BackupPath, Success, ErrMsg, Result -ErrorAction Ignore
            Break
        }
        "/minerstatsstale" {
            # Days=<minimum age in days, default 30>: benchmarks that cannot be used any more, with the reason
            $StaleDays = if ("$($Parameters.Days)" -match "^\d+$") {[int]$Parameters.Days} else {30}
            $StaleAlgos = if (Test-Path ".\Data\mineralgorithms.json") {ConvertFrom-Json "$(Get-ContentByStreamReader ".\Data\mineralgorithms.json")" -ErrorAction Ignore} else {$null}
            $Data = ConvertTo-Json @(Get-MinerStatsStale -Days $StaleDays -Devices @($API.AllDevices | Select-Object) -AvailMiners @($Session.AvailMiners | Where-Object {$_}) -MinerAlgorithms $StaleAlgos | Select-Object) -Depth 10
            $StaleDays = $StaleAlgos = $null
            Remove-Variable -Name StaleDays, StaleAlgos -ErrorAction Ignore
            Break
        }
        "/minerstatscleanup" {
            # POST Names=<comma separated benchmark file names>: deletes them after a "beforecleanup" backup
            $Success = $false
            $ErrMsg  = ""
            $Result  = $null
            if ($API.LockConfig) {
                $ErrMsg = "The configuration is locked (APIlockConfig in config.txt)"
            } else {
                try {
                    $StaleNames = @("$($Parameters.Names)" -split "," | Foreach-Object {$_.Trim()} | Where-Object {$_})
                    if (-not $StaleNames.Count) {throw "No benchmarks given"}
                    $Result = Remove-MinerStatsStale -Names $StaleNames
                    $Success = $true
                } catch {
                    $ErrMsg = "$($_.Exception.Message)"
                }
            }
            $Data = ConvertTo-Json ([PSCustomObject]@{Success=$Success;Error=$ErrMsg;Result=$Result}) -Depth 10
            $Success = $ErrMsg = $Result = $StaleNames = $null
            Remove-Variable -Name Success, ErrMsg, Result, StaleNames -ErrorAction Ignore
            Break
        }
        "/config" {
            $Data = ConvertTo-Json $Session.Config -Depth 10
            Break
        }
        "/userconfig" {
            $Data = if ($Session.UserConfig) {ConvertTo-Json $Session.UserConfig -Depth 10} else {ConvertTo-Json $Session.Config -Depth 10}
            Break
        }
        "/ocprofiles" {
            $Data = ConvertTo-Json @($Session.Config.OCProfiles.PSObject.Properties).Foreach({
                        [PSCustomObject]@{
                            Name             = $_.Name -replace "-.+$"
                            Device           = $(if ($_.Name -match "-(.+)$") {$Matches[1]} else {""})
                            PowerLimit       = $_.Value.PowerLimit
                            ThermalLimit     = $_.Value.ThermalLimit
                            MemoryClockBoost = $_.Value.MemoryClockBoost
                            MemoryClockScale = $_.Value.MemoryClockScale
                            CoreClockBoost   = $_.Value.CoreClockBoost
                            LockVoltagePoint = $_.Value.LockVoltagePoint
                            VoltageOffset    = $_.Value.VoltageOffset
                            LockMemoryClock  = $_.Value.LockMemoryClock
                            LockCoreClock    = $_.Value.LockCoreClock
                        }
                    }) -Depth 10
            Break
        }
        "/downloadlist" {
            $Data = ConvertTo-Json @($API.DownloadList | Select-Object) -Depth 10
            Break
        }
        "/debug" {
            # one run at a time: runs share their output folder and hold an API thread
            # for minutes. A run that died midway is ignored after 30 minutes
            $DebugNow = (Get-Date).ToUniversalTime()
            [System.Threading.Monitor]::Enter($API.SyncRoot)
            try {
                $DebugSince = $API.DebugStarted
                $DebugBusy  = $DebugSince -and $DebugSince -gt $DebugNow.AddMinutes(-30)
                if (-not $DebugBusy) {$API.DebugStarted = $DebugNow}
            } finally {
                [System.Threading.Monitor]::Exit($API.SyncRoot)
            }
            if ($DebugBusy) {
                $Data        = "A /debug run is still in progress (started $($DebugSince.ToString("HH:mm:ss")) UTC). Please retry when it has finished."
                $StatusCode  = [System.Net.HttpStatusCode]::ServiceUnavailable
                $ContentType = "text/html"
                Remove-Variable -Name DebugBusy, DebugNow, DebugSince -ErrorAction Ignore
                Break
            }

            #create zip log and xxx out all purses
            $DebugDate     = Get-Date -Format "yyyy-MM-dd"
            $DebugPath     = Join-Path (Resolve-Path ".\Logs") "debug-$DebugDate"

            $PurgeStrings  = [System.Collections.Generic.List[string]]::new()
            # short identity values match as whole tokens only, or they corrupt other words
            $PurgeStringsBounded = [System.Collections.Generic.List[string]]::new()
            # short pure-word secrets go into the bounded list
            $AddPurgeString = {
                param($Value)
                if ($Value -match "^\w{1,15}$") {[void]$PurgeStringsBounded.Add($Value)} else {[void]$PurgeStrings.Add($Value)}
            }
            $UserConfig    = if ($Session.UserConfig) {$Session.UserConfig | ConvertTo-Json -Depth 10 -ErrorAction Ignore | ConvertFrom-Json -ErrorAction Ignore} else {$null}
            $RunningConfig = $Session.Config | ConvertTo-Json -Depth 10 -ErrorAction Ignore | ConvertFrom-Json -ErrorAction Ignore
            @($RunningConfig,$UserConfig) | Where-Object {$_} | Foreach-Object {
                $CurrentConfig = $_
                @("Wallet","API_Key","MinerStatusKey","MinerStatusEmail","PushOverUserKey") | Where-Object {$CurrentConfig.$_} | Foreach-Object {& $AddPurgeString ([string]$CurrentConfig.$_)}
                @("ServerName","ServerUser","APIuser") | Where-Object {$CurrentConfig.$_ -and "$($CurrentConfig.$_)" -notmatch "^\`$"} | Foreach-Object {[void]$PurgeStringsBounded.Add($CurrentConfig.$_);$CurrentConfig.$_ = "XXX"}
                @("Username","APIPassword","ServerPassword") | Where-Object {$CurrentConfig.$_} | Foreach-Object {$CurrentConfig.$_ = "XXX"}
                $CurrentConfig.Pools.PSObject.Properties.Value | Foreach-Object {
                    $CurrentPool = $_
                    $CurrentPool.Wallets.PSObject.Properties.Value | Where-Object {$_ -and "$_" -notmatch "^\`$"} | Foreach-Object {& $AddPurgeString ([string]$_)}
                    @("Wallet","API_Key","API_Secret","OrganizationID","Password","PartyPassword","Email") | Where-Object {$CurrentPool.$_ -and $CurrentPool.$_.Length -gt 5} | Foreach-Object {& $AddPurgeString ([string]$CurrentPool.$_)}
                    @("User","Username") | Where-Object {$CurrentPool.$_ -and $CurrentPool.$_.Length -gt 5 -and "$($CurrentPool.$_)" -notmatch "^\`$"} | Foreach-Object {[void]$PurgeStringsBounded.Add([string]$CurrentPool.$_)}
                    @("Username") | Where-Object {$CurrentPool.$_} | Foreach-Object {$CurrentPool.$_ = "XXX"}
                }
                $CurrentConfig.Coins.PSObject.Properties.Value | Where-Object {$_.Wallet -and $_.Wallet.Length -gt 5} | Foreach-Object {& $AddPurgeString ([string]$_.Wallet)}
                $CurrentConfig.Userpools | Where-Object {$_} | Foreach-Object {
                    if ($_.Wallet -and $_.Wallet.Length -gt 5) {& $AddPurgeString ([string]$_.Wallet)}
                    if ($_.User -and $_.User.Length -gt 5 -and "$($_.User)" -notmatch "^\`$") {[void]$PurgeStringsBounded.Add([string]$_.User)}
                }
            }

            # one alternation, longest first, so substrings need no dedup pass
            $PurgeRegex = @(
                @($PurgeStrings | Where-Object {$_ -and $_.Length -gt 2} | Select-Object -Unique | Sort-Object -Property {$_.Length} -Descending | Foreach-Object {[regex]::Escape($_)}) +
                @($PurgeStringsBounded | Where-Object {$_ -and $_.Length -gt 2} | Select-Object -Unique | Sort-Object -Property {$_.Length} -Descending | Foreach-Object {"(?<!\w)$([regex]::Escape($_))(?!\w)"})
            ) -join "|"

            # tag version numbers with a sentinel, mask the remaining IPv4s, strip the
            # sentinel. -replace is much faster than [regex]::Replace here; the protect
            # alternation starts with rare chars to keep the engine's prefix scan
            $ip_protect = '((?:v|version\w{0,30}"?[:=]\s{0,4}"?|unix\s{1,4}|windows\s{1,4})\d)(?=\d{0,2}(?:\.\d{1,3}){3}(?![\w.]))'
            $ip_regex   = '\b(?<!\.)(?<!\w[ \t]{2,40})(?!127\.)(?!0\.0\.0\.0(?![\w.]))(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}\b(?!\.)'
            $ip_mark    = [string][char]1

            # the sentinel protects the project's own names from a purge value equal to them
            $pub_protect = '((?:rainbow|srb|rb)m)(?=iner)'

            # keep "--server <pool>:<port>" miner arguments, pools are needed for diagnosis
            $MaskDebugText = {
                param($Text)
                $Text = $Text -replace $pub_protect,"`$1$ip_mark"
                if ($PurgeRegex) {$Text = $Text -replace "($PurgeRegex)","XXX"}
                $Text = $Text -replace "onnected to [^\s]+:\d+","onnected to XXX:NNN" -replace "(?<![\w-])Server [^\s]+:\d+","Server XXX:NNN" -replace "(?<![\w-])Port=\d+","Port=NNN" -replace "(?!127\.0\.0\.1\b)(\d+\.){3}\d+:\d+","X.X.X.X:NNN"
                $Text = $Text -replace $ip_protect,"`$1$ip_mark" -replace $ip_regex,"X.X.X.X"
                $Text.Replace($ip_mark,"") -replace "([0-9a-f]+:){7}[0-9a-f]+","X:X:X:X:X:X:X:X"
            }

            # a runaway miner log can reach hundreds of MB: keep only its head and tail
            $ReadDebugText = {
                param($File)
                if ($File.Length -le 4MB) {return Get-ContentByStreamReader $File}
                $Stream = [System.IO.File]::Open($File.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                try {
                    $Head = [byte[]]::new(64KB)
                    $HeadLength = $Stream.Read($Head, 0, $Head.Length)
                    $Tail = [byte[]]::new(2MB)
                    [void]$Stream.Seek(-$Tail.Length, [System.IO.SeekOrigin]::End)
                    $TailLength = 0
                    while ($TailLength -lt $Tail.Length -and ($ReadLength = $Stream.Read($Tail, $TailLength, $Tail.Length - $TailLength)) -gt 0) {$TailLength += $ReadLength}
                } finally {
                    $Stream.Dispose()
                }
                # cut both parts at line boundaries
                $HeadText = [System.Text.Encoding]::UTF8.GetString($Head, 0, $HeadLength).TrimStart([char]0xFEFF)
                $HeadText = $HeadText.Substring(0, $HeadText.LastIndexOf("`n") + 1)
                $TailText = [System.Text.Encoding]::UTF8.GetString($Tail, 0, $TailLength)
                $TailText = $TailText.Substring($TailText.IndexOf("`n") + 1)
                "$($HeadText)[... $([Math]::Round(($File.Length - $HeadLength - $TailLength)/1MB,1)) MB truncated by /debug ...]`r`n$($TailText)"
            }

            # only a run that died midway leaves the folder behind - start clean
            if (Test-Path $DebugPath) {Remove-Item $DebugPath -Recurse -Force -ErrorAction Ignore}
            New-Item $DebugPath -ItemType "directory" > $null
            @(Get-ChildItem ".\Logs\*$(Get-Date -Format "yyyy-MM-dd")*.txt" | Select-Object) + @(Get-ChildItem ".\Logs\*$((Get-Date).AddDays(-1).ToString('yyyy-MM-dd'))*.txt" | Select-Object) | Sort-Object LastWriteTime | Foreach-Object {
                $LastWriteTime = $_.LastWriteTime
                $NewFile = "$DebugPath\$($_.Name)"
                $PurgeString = & $MaskDebugText (& $ReadDebugText $_)
                Out-File -InputObject $PurgeString -FilePath $NewFile
                Get-ChildItem $NewFile | Foreach-Object {$_.LastWriteTime = $_.CreationTime = $_.LastAccessTime = $LastWriteTime}
            }

            # last round's per-module timing snapshots (timerselect/timerpools/timerminers.json)
            @(Get-ChildItem ".\Logs\timer*.json" -ErrorAction Ignore | Select-Object) | Foreach-Object {
                $LastWriteTime = $_.LastWriteTime
                $NewFile = "$DebugPath\$($_.Name)"
                $PurgeString = & $MaskDebugText (Get-ContentByStreamReader $_)
                Out-File -InputObject $PurgeString -FilePath $NewFile
                Get-ChildItem $NewFile | Foreach-Object {$_.LastWriteTime = $_.CreationTime = $_.LastAccessTime = $LastWriteTime}
            }

            if ($Session.Config) {
                $NewFile = "$DebugPath\config.json"
                Out-File -InputObject (& $MaskDebugText ($RunningConfig | ConvertTo-Json -Depth 10)) -FilePath $NewFile
            }

            if ($Session.UserConfig) {
                $NewFile = "$DebugPath\userconfig.json"
                Out-File -InputObject (& $MaskDebugText ($UserConfig | ConvertTo-Json -Depth 10)) -FilePath $NewFile
            }

            # generated miner start scripts (Linux screen/tmux), masked like the logs
            @(Get-ChildItem ".\Data\pid\*.sh" -ErrorAction Ignore | Select-Object) + @(Get-ChildItem ".\Bin\*\*.sh" -ErrorAction Ignore | Select-Object) | Where-Object {$_.LastWriteTime -gt (Get-Date).AddDays(-2)} | Foreach-Object {
                $LastWriteTime = $_.LastWriteTime
                $NewFile = "$DebugPath\startsh_$($_.Directory.Name)_$($_.Name)"
                $PurgeString = & $MaskDebugText (Get-ContentByStreamReader $_)
                Out-File -InputObject $PurgeString -FilePath $NewFile
                Get-ChildItem $NewFile | Foreach-Object {$_.LastWriteTime = $_.CreationTime = $_.LastAccessTime = $LastWriteTime}
            }

            $TestFileName = ".\Data\gpu-test.txt"

            "GPU-TEST $((Get-Date).ToUniversalTime())" | Out-File $TestFileName -Encoding utf8
            "="*80 | Out-File $TestFileName -Append -Encoding utf8
            " " | Out-File $TestFileName -Append -Encoding utf8

            if ($IsLinux) {

                try {
                    Invoke-Expression "lspci" | Select-String -Pattern "VGA compatible controller|3D controller|Display controller" | Tee-Object -Variable lspci | Tee-Object -FilePath ".\Data\gpu-count.txt" | Out-null
                } catch {
                }

                if ($API.AllDevices | Where-Object {$_.Type -eq "Gpu" -and $_.Vendor -eq "NVIDIA"}) {

                    try {
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        "[nvidia-smi]" | Out-File $TestFileName -Append -Encoding utf8
                        "-"*80 | Out-File $TestFileName -Append -Encoding utf8
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        $Arguments = @(
                            '--query-gpu=gpu_name,utilization.gpu,utilization.memory,temperature.gpu,power.draw,power.limit,fan.speed,pstate,clocks.current.graphics,clocks.current.memory,power.max_limit,power.default_limit'
                            '--format=csv,noheader'
                        )
                        Invoke-Exe "nvidia-smi" -ArgumentList ($Arguments -join ' ') -WorkingDirectory $Pwd -ExpandLines -ExcludeEmptyLines -WaitForExit 15 -KillOnTimeout | Out-File $TestFileName -Encoding utf8 -Append
                    } catch {
                    }

                }
            } elseif ($IsWindows) {

                try {
                    @(try {
                        Get-CimInstance CIM_VideoController | Where-Object {
                            (Get-ItemProperty -path "HKLM:\SYSTEM\CurrentControlSet\Enum\$($_.PNPDeviceID)" -name locationinformation).locationInformation -match "\d+,\d+,\d+"
                        } | Foreach-Object {"$("{0:X2}:{1:X2}.{2:d}" -f ($Matches[0] -split "," | Foreach-Object {[int]$_})) $(if ($_.AdapterCompatibility -match "Advanced Micro Devices") {"$($Matches[0]) "})$($_.Name)"} | Sort-Object
                    }
                    catch {
                    }) | Tee-Object -Variable lspci | Tee-Object -FilePath ".\Data\gpu-count.txt" | Out-Null
                } catch {
                }
               
                if ($API.AllDevices | Where-Object {$_.Type -eq "Gpu" -and $_.Vendor -eq "AMD"}) {

                    try {
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        "[OdVII 8]" | Out-File $TestFileName -Append -Encoding utf8
                        "-"*80 | Out-File $TestFileName -Append -Encoding utf8
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        Invoke-Exe ".\Includes\odvii_$(if ([System.Environment]::Is64BitOperatingSystem) {"x64"} else {"x86"}).exe" -WorkingDirectory $Pwd -ExpandLines -ExcludeEmptyLines -WaitForExit 15 -KillOnTimeout -NoCrashDialog | Out-File $TestFileName -Encoding utf8 -Append
                    } catch {
                    }

                }
                
                if ($API.AllDevices | Where-Object {$_.Type -eq "Gpu" -and $_.Vendor -eq "NVIDIA"}) {

                    try {    
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        "[nvidia-smi]" | Out-File $TestFileName -Append -Encoding utf8
                        "-"*80 | Out-File $TestFileName -Append -Encoding utf8
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        $Arguments = @(
                            '--query-gpu=gpu_name,utilization.gpu,utilization.memory,temperature.gpu,power.draw,power.limit,fan.speed,pstate,clocks.current.graphics,clocks.current.memory,power.max_limit,power.default_limit'
                            '--format=csv,noheader'
                        )
                        Invoke-Exe ".\Includes\nvidia-smi.exe" -ArgumentList ($Arguments -join ' ') -WorkingDirectory $Pwd -ExpandLines -ExcludeEmptyLines -WaitForExit 15 -KillOnTimeout -NoCrashDialog | Out-File $TestFileName -Encoding utf8 -Append
                    } catch {
                    }

                }
            }

            if ($API.AllDevices) {Set-ContentJson -PathToFile ".\Data\alldevices.json" -Data $API.AllDevices > $null} else {"[]" > ".\Data\alldevices.json"}

            $TestFileName = ".\Data\gpu-minerlist.txt"

            "GPU-MINERLIST $((Get-Date).ToUniversalTime())" | Out-File $TestFileName -Encoding utf8
            "="*80 | Out-File $TestFileName -Append -Encoding utf8
            " " | Out-File $TestFileName -Append -Encoding utf8

            if (Test-Path ".\Data\miners.json") {
                $API_Miners = ConvertFrom-Json "$(Get-ContentByStreamReader ".\Data\miners.json")" -ErrorAction Ignore
                $API_Miners | Where-Object {$_.ListDevices -ne $null} | Select-Object -Unique -Property BaseName,Path,ListDevices,ListPlatforms | Sort-Object -Property BaseName | Where-Object {Test-Path $_.Path} | Foreach-Object {
                    try {
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        "[$($_.BaseName)]" | Out-File $TestFileName -Append -Encoding utf8
                        "-"*80 | Out-File $TestFileName -Append -Encoding utf8
                        " " | Out-File $TestFileName -Append -Encoding utf8
                        if ($_.ListPlatforms) {
                            $Global:LASTEXEEXITCODE = 0
                            Invoke-Exe $_.Path -ArgumentList $_.ListPlatforms -WorkingDirectory $Pwd -ExpandLines -WaitForExit 15 -KillOnTimeout -NoCrashDialog | Out-File $TestFileName -Encoding utf8 -Append
                            if ($Global:LASTEXEEXITCODE) {
                                $ExeExit = if ($Global:LASTEXEEXITCODE -eq -1) {"timeout/killed"} else {"0x{0:X8}" -f $Global:LASTEXEEXITCODE}
                                "** $($_.BaseName) $($_.ListPlatforms) exited with code $ExeExit" | Out-File $TestFileName -Encoding utf8 -Append
                                Write-Log -Level Warn "Debug device listing: $($_.BaseName) $($_.ListPlatforms) exited with code $ExeExit"
                            }
                        }
                        $Global:LASTEXEEXITCODE = 0
                        Invoke-Exe $_.Path -ArgumentList $_.ListDevices -WorkingDirectory $Pwd -ExpandLines -WaitForExit 15 -KillOnTimeout -NoCrashDialog | Out-File $TestFileName -Encoding utf8 -Append
                        if ($Global:LASTEXEEXITCODE) {
                            $ExeExit = if ($Global:LASTEXEEXITCODE -eq -1) {"timeout/killed"} else {"0x{0:X8}" -f $Global:LASTEXEEXITCODE}
                            "** $($_.BaseName) $($_.ListDevices) exited with code $ExeExit" | Out-File $TestFileName -Encoding utf8 -Append
                            Write-Log -Level Warn "Debug device listing: $($_.BaseName) $($_.ListDevices) exited with code $ExeExit"
                        }
                    } catch {
                    }
                }
            }

            @(".\Data\lscpu.txt", ".\Data\gpu-count.txt", ".\Data\gpu-minerlist.txt", ".\Data\gpu-test.txt", ".\Data\alldevices.json", ".\Data\sysinfo.json") | Where-Object {Test-Path $_} | Foreach-Object {
                Copy-Item $_ $DebugPath -ErrorAction Ignore
            }

            if ($IsWindows) {
                $Params = @{
                    FilePath     = "7z.exe"
                    ArgumentList = "a `"$($DebugPath).zip`" `"$(Join-Path $DebugPath "*")`" -y -sdel -tzip"
                    WindowStyle  = "Hidden"
                }
            } else {
                $Params = @{
                    FilePath     = "7z"
                    ArgumentList = "a `"$($DebugPath).zip`" `"$(Join-Path $DebugPath "*")`" -y -sdel -tzip"
                }
            }

            $Params.PassThru = $true
            (Start-Process @Params).WaitForExit()>$null

            Remove-Item $DebugPath -Recurse -Force

            $Data = [System.IO.File]::ReadAllBytes("$($DebugPath).zip")
            $ContentType = Get-MimeType ".zip"
            $ContentFileName = "debug_$($DebugDate).zip"

            Remove-Item "$($DebugPath).zip" -Force -ErrorAction Ignore

            $API.DebugStarted = $null

            $AddPurgeString = $API_Miners = $Arguments = $CurrentConfig = $CurrentPool = $DebugBusy = $DebugDate = $DebugNow = $DebugPath = $DebugSince = $ExeExit = $ip_mark = $ip_protect = $ip_regex = $LastWriteTime = $MaskDebugText = $NewFile = $Params = $pub_protect = $PurgeRegex = $PurgeString = $PurgeStrings = $PurgeStringsBounded = $RunningConfig = $TestFileName = $UserConfig = $null
            Remove-Variable -Name AddPurgeString, API_Miners, Arguments, CurrentConfig, CurrentPool, DebugBusy, DebugDate, DebugNow, DebugPath, DebugSince, ExeExit, ip_mark, ip_protect, ip_regex, LastWriteTime, MaskDebugText, NewFile, Params, pub_protect, PurgeRegex, PurgeString, PurgeStrings, PurgeStringsBounded, RunningConfig, TestFileName, UserConfig -ErrorAction Ignore
            Break
        }
        "/setup.json" {
            $Data = ConvertTo-Json ([PSCustomObject]@{Autostart=[PSCustomObject]@{Enable="0";ConfigName="All";DeviceName="GPU";WorkerName=""};Exclude=$Session.Config.ExcludeServerConfigVars;Config=(Get-ConfigContent "config");Pools=(Get-ConfigContent "pools");Coins=(Get-ConfigContent "coins");OCProfiles=(Get-ConfigContent "ocprofiles");Scheduler=(Get-ConfigContent "scheduler");Userpools=(Get-ConfigContent "userpools");CustomMiners=(Get-ConfigContent "customminers")}) -Depth 10
            $ContentFileName = "setup.json"
            Break
        }
        "/alldevices" {
            $Data = if ($API.AllDevices) {ConvertTo-Json $API.AllDevices -Depth 10} else {"[]"}
            Break
        }
        "/devices" {
            $Data = if ($API.Devices) {ConvertTo-Json $API.Devices -Depth 10} else {"[]"}
            Break
        }
        "/platforms" {
            $Data = if (Test-Path ".\Logs\platforms.json") {Get-Content ".\Logs\platforms.json" -Raw}
            Break
        }
        "/devicecombos" {
            $Data = if ($API.DeviceCombos) {ConvertTo-Json $API.DeviceCombos -Depth 10} else {"[]"}
            Break
        }
        "/getdeviceconfig" {
            $Data = if ($API.AllDevices) {
                # config.txt selection only: the setup form saves it back, a /setdevices
                # override must not become permanent
                $DeviceName_Config        = if ($Session.DeviceNameBase -ne $null) {$Session.DeviceNameBase} else {$Session.Config.DeviceName}
                $ExcludeDeviceName_Config = if ($Session.ExcludeDeviceNameBase -ne $null) {$Session.ExcludeDeviceNameBase} else {$Session.Config.ExcludeDeviceName}
                $GPUDevices = $API.AllDevices | Where-Object {$_.Type -eq "Gpu" -and $_.Vendor -in @("AMD","INTEL","NVIDIA")}
                $CPUDevice  = $API.AllDevices | Where-Object {$_.Type -eq "Cpu"} | Select-Object -First 1
                ConvertTo-Json @(@("CPU") + @($GPUDevices.Vendor | Select-Object -Unique | Sort-Object) + @($GPUDevices.Model | Select-Object -Unique | Sort-Object) + @($GPUDevices.Name | Select-Object -Unique | Sort-Object) | Foreach-Object {
                    if ($_ -eq "CPU") {
                        [PSCustomObject]@{Name=$_;Selected=$($_ -in $DeviceName_Config);Excluded=$($_ -in $ExcludeDeviceName_Config);Cores=$CPUDevice.Data.Cores;Threads=$CPUDevice.Data.Threads}
                    } else {
                        [PSCustomObject]@{Name=$_;Selected=$($_ -in $DeviceName_Config);Excluded=$($_ -in $ExcludeDeviceName_Config)}
                    }
                }) -Depth 10
                $GPUDevices = $CPUDevices = $DeviceName_Config = $ExcludeDeviceName_Config = $null
                Remove-Variable -Name GPUDevices, CPUDevice, DeviceName_Config, ExcludeDeviceName_Config -ErrorAction Ignore
            } else {"[]"}
            Break
        }
        "/stats" {
            $Data = ConvertTo-Json $StatsCache -Depth 10
            Break
        }
        "/totals" {
            $Totals = @((Get-Stat -Totals).Values | Foreach-Object {$_.Power *= 24} | Select-Object)
            $Data = ConvertTo-Json @((Get-Stat -Totals).Values | Select-Object) -Depth 10
            Break
        }
        "/totalscsv" {
            $Data = @((Get-Stat -Totals).Values | Sort-Object Pool | Select-Object) | ConvertTo-Csv @CsvCompat -ErrorAction Ignore
            $Data = $Data -join "`r`n"
            $ContentType = "text/csv"
            $ContentFileName = "totals_$(Get-Date -Format "yyyy-MM-dd_HHmmss").txt"
            Break
        }
        "/earnings" {
            $Data = ""
            if (Test-Path "Stats\Balances\Earnings.csv") {

                $reader = $null
                try {
                    $APIData = $null
                    if ($APICacheDB.ContainsKey("earnings")) {
                        $APIData = $APICacheDB["earnings"]
                    }
                    if (-not $APIData -or $APIData.LastWrite -lt (Get-ChildItem "Stats\Balances\Earnings.csv" -File).LastWriteTimeUtc) {
                        $Earnings = [System.Collections.Generic.List[PSCustomObject]]::new()
                        $sourceFile = (Get-Item "Stats\Balances\Earnings.csv").FullName

                        $reader = [System.IO.StreamReader]::new($sourceFile)
                        $header = $reader.ReadLine()

                        if (-not $header) {
                            throw "Earnings.csv is empty."
                        }

                        $columns = $header -split ',' | Foreach-Object {$_.Trim('"')}

                        while (!$reader.EndOfStream) {
                            $line = $reader.ReadLine()
                            $line = $line -replace "^[^`"]+" -replace "[^`"]+$"
                            if ([string]::IsNullOrWhiteSpace($line)) { continue }

                            $fields = $line -split ','
                            if ($fields.Count -ne $columns.Count) { continue }  # skip malformed rows

                            $row = @{}
                            for ($i = 0; $i -lt $columns.Count; $i++) {
                                $row[$columns[$i]] = $fields[$i].Trim('"')
                            }

                            $Rate = $Rates."$($row.Currency)"

                            [void]$Earnings.Add([PSCustomObject]@{
                                Date          = if ($Parameters.as_csv) {[DateTime]$row.Date} else {([DateTime]$row.Date).ToString("yyyy-MM-dd HH:mm:ss")}
                                Date_UTC      = if ($Parameters.as_csv) {[DateTime]$row.Date_UTC} else {([DateTime]$row.Date_UTC).ToString("yyyy-MM-dd HH:mm:ss")}
                                PoolName      = $row.PoolName
                                Currency      = $row.Currency
                                Balance       = [Decimal]$row.Balance
                                Paid          = [Decimal]$row.Paid
                                Earnings      = [Decimal]$row.Earnings
                                Value         = [Decimal]$row.Value
                                Balance_BTC   = [Decimal]$(if ($Rate) {$row.Balance / $Rate} else {0})
                                Paid_BTC      = [Decimal]$(if ($Rate) {$row.Paid / $Rate} else {0})
                                Earnings_BTC  = [Decimal]$(if ($Rate) {$row.Earnings / $Rate} else {0})
                                Value_BTC     = [Decimal]$(if ($Rate) {$row.Value / $Rate} else {0})
                            })
                        }

                        $CacheTime = (Get-Date).ToUniversalTime()
                        if (-not $APIData) {
                            $APICacheDB["earnings"] = [PSCustomObject]@{LastWrite = $CacheTime; LastAccess = $CacheTime; Data = $Earnings}
                        } else {
                            $APIData.LastWrite = $APIData.LastAccess = $CacheTime
                            $APIData.Data = $null
                            $APIData.Data = $Earnings
                        }
                    } else {
                        $Earnings = $APIData.Data
                        $APIData.LastAccess = (Get-Date).ToUniversalTime()
                    }
                } catch {
                    
                } finally {
                    if ($reader) { $reader.Close() }
                }

                if ($Parameters.as_csv) {
                    $Data = $Earnings | ConvertTo-Csv @CsvCompat -UseCulture -ErrorAction Ignore
                    $Data = $Data -join "`r`n"
                    $ContentType = "text/csv"
                    $ContentFileName = "earnings_$(Get-Date -Format "yyyy-MM-dd_HHmmss").csv"
                } else {
                    $Filter = if ($Parameters.filter) { $Parameters.filter | ConvertFrom-Json -ErrorAction Ignore } else { $null }
                    $Sort   = if ($Parameters.sort) { $Parameters.sort } else { "Date" }
                    $Order  = $Parameters.order -eq "desc"

                    $TotalNotFiltered = $Earnings.Count

                    # Filter manually if filter exists
                    if ($Filter) {
                        $filtered = [System.Collections.Generic.List[PSObject]]::new()
                        foreach ($item in $Earnings) {
                            $match = $true
                            foreach ($prop in $Filter.PSObject.Properties.Name) {
                                if ($item.$prop -ne $Filter.$prop) {
                                    $match = $false
                                    break
                                }
                            }
                            if ($match) { $filtered.Add($item) }
                        }
                        $Earnings = $filtered
                    }

                    $Total = $Earnings.Count

                    $Earnings = $Earnings | Sort-Object -Property $Sort -Descending:$Order

                    # Apply paging
                    if ($Parameters.limit) {
                        $Earnings = $Earnings | Select-Object -Skip ([int]$Parameters.offset) -First ([int]$Parameters.limit)
                    }
                    if (-not $Earnings.Count) {
                        $Earnings = @()
                    } elseif ($Earnings.Count -eq 1) {
                        $Earnings = @($Earnings)
                    }

                    $Data = [PSCustomObject]@{
                        total = $Total
                        totalNotFiltered = $TotalNotFiltered
                        rows = $Earnings
                    } | ConvertTo-Json -Depth 10
                }

                $reader = $Earnings = $SourceFile = $header = $columns = $line = $row = $Filter = $Sort = $Order = $TotalNotFiltered = $filtered = $item = $null
                Remove-Variable -Name reader, Earnings, SourceFile, header, columns, line, row, Filter, Sort, Order, TotalNotFiltered, filtered, item -ErrorAction Ignore
            }
            Break
        }
        "/sessionvars" {           
            $SessionVars = [hashtable]@{}
            $Session.Keys | Where-Object {$Session[$_] -isnot [hashtable] -and $Session[$_] -isnot [array] -and $Session[$_] -isnot [pscustomobject] -and $Session[$_] -isnot [System.Collections.ArrayList] -and $Session[$_] -ne $null} | Sort-Object | Foreach-Object {$SessionVars[$_] = $Session[$_]}
            $Data = ConvertTo-Json $SessionVars -Depth 10

            $SessionVars = $null
            Remove-Variable -Name SessionVars -ErrorAction Ignore
            Break
        }
        "/session" {
            $Data = ConvertTo-Json $Session -Depth 10
            Break
        }
        "/gc" {
            $Data = ConvertTo-Json $SyncCache -Depth 10
            Break
        }
        "/watchdogtimers" {
            $Data = if ($API.WatchdogTimers) {ConvertTo-Json $API.WatchdogTimers -Depth 2 -WarningAction Ignore} else {"[]"}
            Break
        }
        "/memoryskipped" {
            $Data = if ($API.MemorySkipped) {$API.MemorySkipped} else {"[]"}
            Break
        }
        "/crashcounter" {
            $Data = if ($API.CrashCounter) {ConvertTo-Json $API.CrashCounter -Depth 2 -WarningAction Ignore} else {"[]"}
            Break
        }
        "/balances" {
            if ($Parameters.raw) {
                $Data = if ($API.Balances) {$API.Balances} else {"[]"}
                Break
            }
            if ($API.Balances) {$Balances = ConvertFrom-Json $API.Balances -ErrorAction Ignore}
            $Balances = $Balances | Where-Object {($Parameters.add_total -or $_.Name -notmatch "^\*") -and ($Parameters.add_wallets -or $_.BaseName -ne "Wallet")}

            if ($Session.Config.ShowWalletBalances -and $Parameters.add_total -and -not $Parameters.add_wallets) {
                $Balances = $Balances | Where-Object {$_.BaseName -eq "TotalPools" -or $_.Name -notmatch "^\*"}
            }

            if ($Parameters.consolidate) {
                $Balances = $Balances | Where-Object {$_.Name -notmatch "^\*"} | Group-Object -Property Name | Foreach-Object {
                    $BalanceGroup = $_.Group | Where-Object {$Rates."$($_.Currency)"}
                    [PSCustomObject]@{
                        Name = $_.Name
                        Total = [Decimal]($BalanceGroup | Foreach-Object {$_.Total / $Rates."$($_.Currency)"} | Measure-Object -Sum).Sum
                        Paid  = [Decimal]($BalanceGroup | Foreach-Object {$_.Paid / $Rates."$($_.Currency)"} | Measure-Object -Sum).Sum
                        Earnings  = [Decimal]($BalanceGroup | Foreach-Object {$_.Earnings / $Rates."$($_.Currency)"} | Measure-Object -Sum).Sum
                        Earnings_1h  = [Decimal]($BalanceGroup | Foreach-Object {$_.Earnings_1h / $Rates."$($_.Currency)"} | Measure-Object -Sum).Sum
                        Earnings_1d  = [Decimal]($BalanceGroup | Foreach-Object {$_.Earnings_1d / $Rates."$($_.Currency)"} | Measure-Object -Sum).Sum
                        Earnings_1w  = [Decimal]($BalanceGroup | Foreach-Object {$_.Earnings_1w / $Rates."$($_.Currency)"} | Measure-Object -Sum).Sum
                        Earnings_Avg = [Decimal]($BalanceGroup | Foreach-Object {$_.Earnings_Avg / $Rates."$($_.Currency)"} | Measure-Object -Sum).Sum
                    }
                }
            }
                                        
            if ($Parameters.as_csv) {
                if (-not $Parameters.consolidate) {
                    $Balances = $Balances | Foreach-Object {
                        $Rate = $Rates."$($_.Currency)"
                        [PSCustomObject]@{
                            Name = $_.Name
                            Currency = $_.Currency
                            Started = [DateTime]$_.Started
                            Total = [Decimal]$_.Total
                            Paid  = [Decimal]$_.Paid
                            Earnings  = [Decimal]$_.Earnings
                            Earnings_1h  = [Decimal]$_.Earnings_1h
                            Earnings_1d  = [Decimal]$_.Earnings_1d
                            Earnings_1w  = [Decimal]$_.Earnings_1w
                            Earnings_Avg  = [Decimal]$_.Earnings_Avg
                            Total_BTC = [Decimal]$(if ($Rate) {$_.Total / $Rate} else {0})
                            Paid_BTC = [Decimal]$(if ($Rate) {$_.Paid / $Rate} else {0})
                            Earnings_BTC  = [Decimal]$(if ($Rate) {$_.Earnings / $Rate} else {0})
                            Earnings_1h_BTC  = [Decimal]$(if ($Rate) {$_.Earnings_1h / $Rate} else {0})
                            Earnings_1d_BTC  = [Decimal]$(if ($Rate) {$_.Earnings_1d / $Rate} else {0})
                            Earnings_1w_BTC  = [Decimal]$(if ($Rate) {$_.Earnings_1w / $Rate} else {0})
                            Earnings_Avg_BTC = [Decimal]$(if ($Rate) {$_.Earnings_Avg / $Rate} else {0})
                        }
                    }
                }
                $ContentType = "text/csv"
                $ContentFileName = "$(if ($Parameters.consolidate) {"consolidate"} else {"balances"})_$(Get-Date -Format "yyyy-MM-dd_HHmmss").csv"
                $Data = $Balances | ConvertTo-Csv @CsvCompat -UseCulture -ErrorAction Ignore
                $Data = $Data -join "`r`n"
            } else {
                if (-not $Parameters.consolidate) {
                    $Balances = $Balances | ConvertTo-Json -Compress -Depth 10 | ConvertFrom-Json
                }
                if ($Parameters.add_btc) {
                    $Balances | Foreach-Object {
                        $Rate = if ($_.Currency) {$Rates."$($_.Currency)"} else {0}
                        $_ | Add-Member -NotePropertyMembers @{
                            Total_BTC = [Decimal]$(if ($Rate) {$_.Total / $Rate} else {0})
                            Paid_BTC = [Decimal]$(if ($Rate) {$_.Paid / $Rate} else {0})
                            Earnings_BTC  = [Decimal]$(if ($Rate) {$_.Earnings / $Rate} else {0})
                            Earnings_1h_BTC  = [Decimal]$(if ($Rate) {$_.Earnings_1h / $Rate} else {0})
                            Earnings_1d_BTC  = [Decimal]$(if ($Rate) {$_.Earnings_1d / $Rate} else {0})
                            Earnings_1w_BTC  = [Decimal]$(if ($Rate) {$_.Earnings_1w / $Rate} else {0})
                            Earnings_Avg_BTC = [Decimal]$(if ($Rate) {$_.Earnings_Avg / $Rate} else {0})
                        } -Force
                    }
                }
                if ($Parameters.add_total) {
                    $Balances | Where-Object {$_.Name -notmatch "^\*"} | Foreach-Object {
                        if ($_.Last_Earnings -ne $null) {[void]$_.PSObject.Properties.Remove("Last_Earnings")}
                        if ($_.Payouts -ne $null) {[void]$_.PSObject.Properties.Remove("Payouts")}
                    }
                }
                $Balances | Where-Object {$_.Started} | Foreach-Object {$_.Started = ([DateTime]$_.Started).ToString("yyyy-MM-dd HH:mm:ss")}
                $Data = ConvertTo-Json @($Balances | Select-Object) -Depth 10
            }

            $BalanceGroup = $Balances = $Rate = $null
            Remove-Variable -Name BalanceGroup, Balances, Rate -ErrorAction Ignore
            Break
        }
        "/payouts" {
            if ($API.Balances) {$Balances = ConvertFrom-Json $API.Balances}
            $Data = ConvertTo-Json @($Balances | Where {$_.Currency -ne $null -and $_.Payouts} | Select-Object BaseName,Currency,Payouts | Foreach-Object {
                $Balance_BaseName = $_.BaseName
                $Balance_Currency = $_.Currency
                $_.Payouts | Foreach-Object {
                    [PSCustomObject]@{
                        Name     = $Balance_BaseName
                        Currency = $Balance_Currency
                        Date     = $_.Date.ToString("yyyy-MM-dd HH:mm:ss")
                        Amount   = [Double]$_.amount
                        Txid     = $_.Txid
                    }
                }
            } | Sort-Object Date,Name,Currency | Select-Object) -Depth 10

            $Balances = $Balance_BaseName = $Balance_Currency = $null
            Remove-Variable -Name Balances, Balance_BaseName, Balance_Currency -ErrorAction Ignore
            Break
        }
        "/rates" {
            if ($Parameters.format -eq "table") {
                $CurrentRates = $API.ActualRates.PSObject.Properties.Name | Sort-Object | Foreach-Object {[PSCustomObject]@{symbol=$_;rate=$API.ActualRates.$_}}
                $Data = foreach ($sym in @($Rates.Keys)) {
                    $val = [PSCustomObject]@{
                        symbol = $sym
                    }
                    $rate = $Rates.$sym
                    $CurrentRates | Foreach-Object {
                        $rate_sym = if ($rate) {$Rates."$($_.symbol)" / $rate} else {0}
                        $val | Add-Member "rate$($_.symbol)" $rate_sym
                    }
                    $val
                }
                $Data = ConvertTo-Json @($Data) -Depth 10
            } else {
                $Data = ConvertTo-Json $Rates -Depth 10
            }
            $CurrentRates = $rate = $rate_sym = $val = $null
            Remove-Variable -Name CurrentRates, rate, rate_sym, val -ErrorAction Ignore
            Break
        }
        "/asyncloaderjobs" {
            $Data = ConvertTo-Json @($Asyncloader.Jobs).Where({$_}) -Depth 10
            Break
        }
        "/decsep" {
            $Data = (Get-Culture).NumberFormat.NumberDecimalSeparator | ConvertTo-Json -Depth 10
            Break
        }
        "/getminerlog" {
            $Data = [PSCustomObject]@{Status=$false;Content=""}
            if ($Parameters.logfile -and ($Parameters.logfile -match "\d+_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.txt$") -and (Test-Path (Join-Path ".\Logs" $Parameters.logfile))) {
                $Data.Status  = $true
                $Data.Content = Get-ContentByStreamReader (Join-Path ".\Logs" $Parameters.logfile)
            }
            $Data = ConvertTo-Json $Data
            Break
        }
        "/minerstats" {
            [hashtable]$JsonUri_Dates = @{}
            [hashtable]$Miners_List = @{}
            [System.Collections.ArrayList]$Out = @()
            if (Test-Path ".\Data\miners.json") {
                $API_Miners = ConvertFrom-Json "$(Get-ContentByStreamReader ".\Data\miners.json")" -ErrorAction Ignore

                $API_Miners | Where-Object {$_.DeviceModel -notmatch '-' -or $Session.Config.MiningMode -eq "legacy"} | Foreach-Object {
                    if (-not $JsonUri_Dates.ContainsKey($_.BaseName)) {
                        $JsonUri = Join-Path (Get-MinerInstPath $_.Path) "_uri.json"
                        $JsonUri_Dates[$_.BaseName] = if (Test-Path $JsonUri) {(Get-ChildItem $JsonUri -ErrorAction Ignore).LastWriteTimeUtc} else {$null}
                    }
                    [String]$Algo = $_.HashRates.PSObject.Properties.Name | Select -First 1
                    [String]$SecondAlgo = ''
                    $Speed = @($_.HashRates.$Algo)
                    $Ratio = @($_.Ratios.$Algo)
                    if (($_.HashRates.PSObject.Properties.Name | Measure-Object).Count -gt 1) {
                        $SecondAlgo = $_.HashRates.PSObject.Properties.Name | Select -Index 1
                        $Speed += $_.HashRates.$SecondAlgo
                        $Ratio += $_.Ratios.$SecondAlgo
                    }
                        
                    $Miners_Key = "$($_.Name)_$($Algo -replace '\-.*$')"
                    if ($JsonUri_Dates[$_.BaseName] -ne $null -and -not $Miners_List.ContainsKey($Miners_Key)) {
                        $Miners_List[$Miners_Key] = $true
                        $Miner_Path = Get-ChildItem "Stats\Miners\*-$($Miners_Key)_HashRate.txt" -ErrorAction Ignore
                        $Miner_Failed = @($_.HashRates.PSObject.Properties.Value) -contains 0 -or @($_.HashRates.PSObject.Properties.Value) -contains $null
                        $Miner_NeedsBenchmark = $Miner_Path -and $Miner_Path.LastWriteTimeUtc -lt $JsonUri_Dates[$_.BaseName]
                        $Miner_DeviceModel = if ($Session.Config.MiningMode -eq "legacy" -and $_.DeviceModel -match "-") {$API.DevicesToVendors."$($_.DeviceModel)"} else {$_.DeviceModel}
                        if ($Miner_DeviceModel -notmatch "-" -or $Miner_Path) {
                            [void]$Out.Add([PSCustomObject]@{
                                BaseName = $_.BaseName
                                Name = $_.Name
                                Algorithm = $Algo
                                SecondaryAlgorithm = $SecondAlgo
                                Speed = $Speed
                                Ratio = $Ratio
                                PowerDraw = $_.PowerDraw
                                Devices     = $Miner_DeviceModel
                                DeviceModel = $_.DeviceModel
                                MSIAprofile = $_.MSIAprofile
                                OCprofile   = $_.OCprofile
                                Benchmarking = -not $Miner_Path
                                NeedsBenchmark = $Miner_NeedsBenchmark
                                BenchmarkFailed = $Miner_Failed
                                Benchmarked = if ($_.Benchmarked) {$_.Benchmarked.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")} else {$null}
                                LogFile     = "$(if ($_.LogFile -and (Test-Path (Join-Path ".\Logs" $_.LogFile))) {$_.LogFile})"
                            })
                        }
                    }
                }
            }
            $Data = ConvertTo-Json @($Out) -Depth 10
            $Out.Clear()
            $JsonUri_Dates.Clear()
            $Miners_List.Clear()

            $Algo = $API_Miners = $JsonUri = $JsonUri_Dates = $Miner_DeviceModel = $Miner_Failed = $Miner_NeedsBenchmark = $Miner_Path = $Miners_Key = $Miners_List = $Out = $Ratio = $SecondAlgo = $Speed = $null
            Remove-Variable -Name Algo, API_Miners, JsonUri, JsonUri_Dates, Miner_DeviceModel, Miner_Failed, Miner_NeedsBenchmark, Miner_Path, Miners_Key, Miners_List, Out, Ratio, SecondAlgo, Speed -ErrorAction Ignore
            Break
        }
        "/activity" {
            $LimitDays = (Get-Date).ToUniversalTime().AddDays(-[Math]::Max(1,[Math]::Min(7,[int]$Session.Config.MaxActivityDays)))
            $Activities = Get-ChildItem "Logs\Activity_*.txt" -ErrorAction Ignore | Where-Object LastWriteTime -gt $LimitDays | Sort-Object LastWriteTime -Descending | Foreach-Object {"[$(Get-ContentByStreamReader $_){`"ActiveStart`":`"0001-01-01 00:00:00`"}]" | ConvertFrom-Json -ErrorAction Ignore | Foreach-Object {$_}} | Where-Object ActiveStart -ne "0001-01-01 00:00:00" | Group-Object ActiveStart,Name,Device | Foreach-Object {
                $AvgProfit     = ($_.Group | Measure-Object Profit -Average).Average
                $AvgPowerDraw  = ($_.Group | Measure-Object PowerDraw -Average).Average
                $One           = $_.Group | Sort-Object ActiveLast -Descending | Select-Object -First 1
                $Active        = ((Get-Date $One.ActiveLast)-(Get-Date $One.ActiveStart)).TotalMinutes
                if ($Parameters.as_csv) {
                    [PSCustomObject]@{
                        ActiveStart = $One.ActiveStart
                        ActiveLast  = $One.ActiveLast
                        Name        = $One.Name
                        Device      = $One.Device -join '-'
                        Algorithm   = $One.Algorithm[0]
                        Algorithm2nd= "$($One.Algorithm[1])"
                        Pool        = $One.Pool[0]
                        Pool2nd     = "$($One.Pool[1])"
                        Speed       = $One.Speed[0]
                        Speed2nd    = [double]$One.Speed[1]
                        Ratio       = $One.Ratio[0]
                        Ratio2nd    = [double]$One.Ratio[1]
                        Crashed     = $One.Crashed
                        OCmode      = $One.OCmode
                        OCP         = "$($One.OCP.PSObject.Properties.Foreach({"$($_.Name)=$($_.Value)"}) -join ',')"

                        Profit      = $AvgProfit
                        PowerDraw   = $AvgPowerDraw
                        TotalPowerDraw = ($AvgPowerDraw * $Active / 60000)
                        TotalProfit = ($AvgProfit * $Active / 1440)
                        Active      = $Active
                        Mined       = "$(if ($One.Donation) {"for dev"} else {"for you"})"
                    }
                } else {
                    [PSCustomObject]@{
                        ActiveStart = $One.ActiveStart
                        ActiveLast  = $One.ActiveLast
                        Name        = $One.Name
                        Device      = $One.Device
                        Algorithm   = $One.Algorithm
                        Pool        = $One.Pool
                        Speed       = $One.Speed
                        Ratio       = $One.Ratio
                        Crashed     = $One.Crashed
                        OCmode      = $One.OCmode
                        OCP         = $One.OCP

                        Profit      = $AvgProfit
                        PowerDraw   = $AvgPowerDraw
                        TotalPowerDraw = ($AvgPowerDraw * $Active / 60000)
                        TotalProfit = ($AvgProfit * $Active / 1440)
                        Active      = $Active
                        Donation    = $One.Donation
                    }
                }
            } | Sort-Object ActiveStart,Name,Device
                    
            if ($Parameters.as_csv) {
                    $Data = $Activities | ConvertTo-Csv @CsvCompat -UseCulture -ErrorAction Ignore
                    $Data = $Data -join "`r`n"
                    $ContentType = "text/csv"
                    $ContentFileName = "activities_$(Get-Date -Format "yyyy-MM-dd_HHmmss").csv"
            } else {
                $Data = $Activities | ConvertTo-Json -Compress -Depth 10
            }

            $Active = $Activities = $AvgPowerDraw = $AvgProfit = $LimitDays = $One = $null
            Remove-Variable -Name Active, Activities, AvgPowerDraw, AvgProfit, LimitDays, One -ErrorAction Ignore
            Break
        }
        "/computerstats" {
            $Data = $API.ComputerStats
            Break
        }
        "/minerports" {
            $Data = $API.MinerPorts
            Break
        }
        "/currentprofit" {
            $Profit = [decimal]$API.CurrentProfit
            $Earnings_Avg = [decimal]$API.Earnings_Avg
            $Earnings_1d  = [decimal]$API.Earnings_1d
            if ($API.RemoteMiners) {
                $Profit += [decimal]$API.RemoteMinersProfit
                $Earnings_Avg = [Math]::Max($Earnings_Avg,[decimal]$API.RemoteMinersEarnings_Avg)
                $Earnings_1d  = [Math]::Max($Earnings_1d,[decimal]$API.RemoteMinersEarnings_1d)
            }
            $Timer = Get-UpTime
            $Uptime= [PSCustomObject]@{
                                        AsString = "{0:d}.{1:d2}:{2:d2}:{3:d2}" -f ($Timer.Days,$Timer.Hours,$Timer.Minutes,$Timer.Seconds+[int]($Timer.Milliseconds/1000))
                                        Seconds  = [int64]$Timer.TotalSeconds
                                    }
            $Timer = Get-UpTime -System
            $SysUptime= [PSCustomObject]@{
                                        AsString = "{0:d}.{1:d2}:{2:d2}:{3:d2}" -f ($Timer.Days,$Timer.Hours,$Timer.Minutes,$Timer.Seconds+[int]($Timer.Milliseconds/1000))
                                        Seconds  = [int64]$Timer.TotalSeconds
                                    }

            $Data  = [PSCustomObject]@{AllProfitBTC=$Profit;ProfitBTC=[decimal]$API.CurrentProfit;Earnings_Avg=[decimal]$API.Earnings_Avg;Earnings_1d=[decimal]$API.Earnings_1d;AllEarnings_Avg=$Earnings_Avg;AllEarnings_1d=$Earnings_1d;Rates=$API.ActualRates;PowerPrice=$API.CurrentPowerPrice;Power=$API.CurrentPower;Uptime=$Uptime;SysUptime=$SysUptime;RemoteIP=$API.RemoteIP} | ConvertTo-Json -Depth 10

            $Earnings_1d = $Earnings_Avg = $Profit = $SysUptime = $Timer = $Uptime = $null
            Remove-Variable -Name Earnings_1d, Earnings_Avg, Profit, SysUptime, Timer, Uptime -ErrorAction Ignore
            Break
        }
        "/stop" {
            $API.Stop = $true
            $Data = "Stopping"
            Break
        }
        "/reboot" {
            if ($Session.Config.EnableRestartComputer) {
                try {
                    $API.Reboot = $true
                    Invoke-Reboot
                    $Data = "Rebooting now!"
                } catch {
                    $Data = if ($IsLinux) {"Rebooting in some moments"} else {"Failed to reboot, sorry!"}
                }
            } else {
                $Data = "Reboot is disabled. Set `"EnableRestartComputer`": `"1`" in config.txt to enable."
            }
            Break
        }
        "/pause" {
            if ($Parameters.action -in @("set","reset","pause","unpause")) {
                $API.Pause = ($Parameters.action -in @("set","pause")) -ne $API.PauseMiners.PauseIA
            } else {
                $API.Pause = $true
            }
            $Data = $API.Pause | ConvertTo-Json
            Break
        }
        "/getdevices" {
            # read the override from $Session: Available/Active republish only on a device set change
            $Data = if ($API.DeviceSelection) {
                ConvertTo-Json ([PSCustomObject]@{
                    Available = @($API.DeviceSelection.Available)
                    Active    = @($API.DeviceSelection.Active)
                    Override  = $Session.DeviceOverride
                }) -Depth 10
            } else {"{}"}
            Break
        }
        "/setdevices" {
            $Warnings = @()
            $Error_Message = ""
            $Override = $null

            # ask the property list: $Parameters.count hits the intrinsic Count member on PS7
            $Params_Sent = if ($Parameters) {@($Parameters.PSObject.Properties.Name)} else {@()}

            if (-not $API.DeviceSelection) {
                $Error_Message = "Device detection has not finished yet. Please try again in a moment."
            } elseif ($Params_Sent -contains "reset" -and (Get-Yes $Parameters.reset)) {
                $Override = $null
            } elseif ($Params_Sent -contains "count") {
                $Devices_Gpu  = @($API.DeviceSelection.Available | Where-Object {$_.Type -ne "CPU"})
                $Devices_Cpu  = @($API.DeviceSelection.Available | Where-Object {$_.Type -eq "CPU"})
                $Devices_Keep = @()
                $Count_Param  = "$($Parameters.count)".Trim()
                if ($Count_Param -match '^\d+$') {
                    # count=N: the first N GPUs of the configured selection, whatever their model
                    $Count_Wanted = [int]$Count_Param
                    if ($Count_Wanted -gt $Devices_Gpu.Count) {
                        $Warnings += "Only $($Devices_Gpu.Count) of $($Count_Wanted) requested GPUs are configured, using $($Devices_Gpu.Count)."
                        $Count_Wanted = $Devices_Gpu.Count
                    }
                    $Devices_Keep = @($Devices_Gpu | Select-Object -First $Count_Wanted)
                } elseif ($Count_Param -match '^[A-Za-z0-9_]+:\d+(\s*,\s*[A-Za-z0-9_]+:\d+)*$') {
                    # count=<group>:<N>,..: per device group, unnamed groups keep all their GPUs
                    $Models_Avail = @($Devices_Gpu | Select-Object -ExpandProperty Model -Unique)
                    $Count_Groups = [ordered]@{}
                    foreach ($Count_Group in ($Count_Param -split '\s*,\s*')) {
                        $Count_Model, $Count_Num = $Count_Group -split ':'
                        $Count_Model = @($Models_Avail | Where-Object {$_ -eq $Count_Model} | Select-Object -First 1)
                        if (-not $Count_Model.Count) {
                            $Error_Message = "Unknown device group '$($Count_Group -replace ':.*$')'. Configured groups: $($Models_Avail -join ', ')"
                            break
                        }
                        $Count_Groups[$Count_Model[0]] = [int]$Count_Num
                    }
                    if ($Error_Message -eq "") {
                        $Count_Wanted = @()
                        foreach ($Count_Model in $Models_Avail) {
                            $Devices_Model = @($Devices_Gpu | Where-Object {$_.Model -eq $Count_Model})
                            if ($Count_Groups.Contains($Count_Model)) {
                                $Count_Num = $Count_Groups[$Count_Model]
                                if ($Count_Num -gt $Devices_Model.Count) {
                                    $Warnings += "Only $($Devices_Model.Count) of $($Count_Num) requested GPUs are configured in group $($Count_Model), using $($Devices_Model.Count)."
                                    $Count_Num = $Devices_Model.Count
                                }
                                $Devices_Keep += @($Devices_Model | Select-Object -First $Count_Num)
                                $Count_Wanted += "$($Count_Model):$($Count_Num)"
                            } else {
                                $Devices_Keep += $Devices_Model
                            }
                        }
                        $Count_Wanted = $Count_Wanted -join ","
                    }
                } else {
                    $Error_Message = "Parameter count must be a positive integer, or a list of <group>:<number> pairs like count=GTX1070:2,RTX3070:1"
                }
                if ($Error_Message -eq "") {
                    $Override = [PSCustomObject]@{
                        DeviceName        = @(@($Devices_Keep) + @($Devices_Cpu) | Select-Object -ExpandProperty Selector)
                        ExcludeDeviceName = @($Session.ExcludeDeviceNameBase)
                        Count             = $Count_Wanted
                        Since             = "$((Get-Date).ToUniversalTime())"
                        Source            = $RemoteIP
                    }
                }
            } elseif ($Params_Sent -contains "devicename") {
                $DeviceName_New        = @([regex]::split("$($Parameters.devicename)","\s*[,;]+\s*") | Where-Object {$_})
                $ExcludeDeviceName_New = if ($Params_Sent -contains "excludedevicename") {@([regex]::split("$($Parameters.excludedevicename)","\s*[,;]+\s*") | Where-Object {$_})} else {@($Session.ExcludeDeviceNameBase)}
                if (-not $DeviceName_New.Count) {
                    $Error_Message = "Parameter devicename must not be empty. Use reset=1 to return to config.txt, or count=0 to stop mining."
                } elseif (@($DeviceName_New + $ExcludeDeviceName_New | Where-Object {$_ -notmatch "^[A-Za-z0-9#\*\.\-_]+$"}).Count) {
                    $Error_Message = "Parameters devicename and excludedevicename may only contain letters, digits and the characters # * . - _"
                } else {
                    $Override = [PSCustomObject]@{
                        DeviceName        = $DeviceName_New
                        ExcludeDeviceName = $ExcludeDeviceName_New
                        Count             = $null
                        Since             = "$((Get-Date).ToUniversalTime())"
                        Source            = $RemoteIP
                    }
                }
            } else {
                $Error_Message = "Please call with one of the parameters count, devicename or reset."
            }

            if ($Error_Message -ne "") {
                $Data = ConvertTo-Json ([PSCustomObject]@{Success=$false;Error=$Error_Message}) -Depth 10
            } else {
                $Session.DeviceOverride = $Override
                $API.SetDevices     = $true
                # @() keeps the answer's shape for single-element and empty results
                $Data = ConvertTo-Json ([PSCustomObject]@{
                    Success           = $true
                    DeviceName        = @(if ($Override) {$Override.DeviceName} else {$Session.DeviceNameBase})
                    ExcludeDeviceName = @(if ($Override) {$Override.ExcludeDeviceName} else {$Session.ExcludeDeviceNameBase})
                    Count             = if ($Override) {$Override.Count} else {$null}
                    Available         = @($API.DeviceSelection.Available | Where-Object {$_.Type -ne "CPU"}).Count
                    Pending           = $true
                    Warnings          = @($Warnings)
                }) -Depth 10
            }

            $Warnings = $Error_Message = $Override = $Params_Sent = $Devices_Gpu = $Devices_Cpu = $Devices_Keep = $Devices_Model = $Count_Param = $Count_Wanted = $Count_Groups = $Count_Group = $Count_Model = $Count_Num = $Models_Avail = $DeviceName_New = $ExcludeDeviceName_New = $null
            Remove-Variable -Name Warnings, Error_Message, Override, Params_Sent, Devices_Gpu, Devices_Cpu, Devices_Keep, Devices_Model, Count_Param, Count_Wanted, Count_Groups, Count_Group, Count_Model, Count_Num, Models_Avail, DeviceName_New, ExcludeDeviceName_New -ErrorAction Ignore
            Break
        }
        "/lockminers" {
            $API.LockMiners = -not $API.LockMiners
            $Data = $API.LockMiners | ConvertTo-Json
            Break
        }
        "/resetworkers" {
            if ($Session.Config.MinerStatusKey -match "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$") {
                $Result = Invoke-GetUrl "https://api.rbminer.net/reset_workers.php?user=$($Session.Config.MinerStatusKey)" -timeout 10
                if ($Result.status) {
                    $Data = "The signal to delete all offline workers was successfully sent to api.rbminer.net."
                } else {
                    $Data = "Failed to send reset signal to api.rbminer.net."
                }

                $Result = $null
                Remove-Variable -Name Result -ErrorAction Ignore
            } else {
                $Data = "No valid MinerStatusKey found in config.txt"
            }
            Break
        }
        "/applyoc" {
            $API.ApplyOC = $true
            $Data = "Please wait, OC will be applied asap"
            Break
        }
        "/update" {
            $API.Update = $true
            $Data = $API.Update | ConvertTo-Json
            Break
        }
        "/updatebalance" {
            $API.UpdateBalance = $true
            $Data = $API.UpdateBalance | ConvertTo-Json
            Break
        }
        "/updatemrr" {
            $API.UpdateMRR = $true
            $Data = $API.UpdateMRR | ConvertTo-Json
            Break
        }
        "/watchdogreset" {
            $API.WatchdogReset = $true
            $Data = $API.WatchdogReset | ConvertTo-Json
            Break
        }
        "/clearcache" {
            $API.ClearCache = $true
            $Data = $API.ClearCache | ConvertTo-Json
            Break
        }
        "/status" {
            $Data = [PSCustomObject]@{Pause=$API.PauseMiners.Pause;PauseIAOnly=$API.PauseMiners.PauseIAOnly;LockMiners=$Session.LockMiners;IsExclusiveRun=$Session.IsExclusiveRun;IsDonationRun=$Session.IsDonationRun} | ConvertTo-Json -Depth 10
            Break
        }
        "/clients" {
            $Config = if ($Session.UserConfig) {$Session.UserConfig} else {$Session.Config}
            if ($Parameters.include_server -eq "true" -and $Config.RunMode -eq "Server") {
                $Data = @($APIClients.ToArray()) + @([PSCustomObject]@{workername = $Config.Workername; machinename = $Session.MachineName; machineip = $Session.MyIP; port = $Config.APIPort; timestamp = Get-UnixTimestamp; isserver=$true}) | ConvertTo-Json
            } else {
                $Data = ConvertTo-Json @($APIClients.ToArray())
            }
            $Config = $null
            Remove-Variable -Name Config -ErrorAction Ignore
            Break
        }
        "/action/toggleminer" {
            $status = $false
            if ($Parameters.name -and $Parameters.algorithm -and $Parameters.devicemodel) {
                $status = $true
                $count = 0
                $Vendor = $API.DevicesToVendors[$Parameters.devicemodel]
                $Parameters.algorithm -split '-' | Foreach-Object {
                    $Name = "$Vendor-$($Parameters.name)_$($_ -replace '-.+$')_HashRate.txt"
                    Get-ChildItem ".\Stats\Disabled\$Name" -ErrorAction Ignore | Foreach-Object {Remove-Item $_ -ErrorAction Ignore;$count++}
                }
                if ($count) {$disabled = $false}
                else {
                    $Parameters.algorithm -split '-' | Foreach-Object {
                        $Name = "$Vendor-$($Parameters.name)_$($_ -replace '-.+$')_HashRate.txt"
                        if (Test-Path ".\Stats\Miners\$Name") {Copy-Item ".\Stats\Miners\$Name" ".\Stats\Disabled\$Name" -Force}
                        else {Set-ContentJson -PathToFile ".\Stats\Disabled\$Name" -Data ([PSCustomObject]@{DisabledWhen=(Get-Date).ToUniversalTime()}) -Compress > $null}
                        $disabled = $true
                    }
                }
            }
            $Data = ConvertTo-Json $(if ($status) {[PSCustomObject]@{Status=$status;Disabled=$disabled}} else {[PSCustomObject]@{Status=$status}}) -Depth 10
            $Status = $Count = $Vendor = $Name = $disabled = $null
            Remove-Variable -Name Status, Count, Vendor, Name, disabled -ErrorAction Ignore
            Break
        }
        "/action/togglepool" {
            $status = $false
            if ($Parameters.name -and ($Parameters.algorithm -or $Parameters.coinsymbol)) {
                $status = $true
                $count = 0
                $Name = "$($Parameters.name)_$(if ($Parameters.coinsymbol) {$Parameters.coinsymbol} else {$Parameters.algorithm})_Profit.txt"
                Get-ChildItem ".\Stats\Disabled\$Name" -ErrorAction Ignore | Foreach-Object {Remove-Item $_.FullName -Force;$count++}
                if ($count) {$disabled = $false}
                else {
                    if (Test-Path ".\Stats\Pools\$Name") {Copy-Item ".\Stats\Pools\$Name" ".\Stats\Disabled\$Name" -Force}
                    else {Set-ContentJson -PathToFile ".\Stats\Disabled\$Name" -Data ([PSCustomObject]@{DisabledWhen=(Get-Date).ToUniversalTime()}) -Compress > $null}
                    $disabled = $true
                }
            }
            $Data = ConvertTo-Json $(if ($status) {[PSCustomObject]@{Status=$status;Disabled=$disabled}} else {[PSCustomObject]@{Status=$status}}) -Depth 10
            $Status = $Count = $Vendor = $Name = $disabled = $null
            Remove-Variable -Name Status, Count, Vendor, Name, disabled -ErrorAction Ignore
            Break
        }
        "/getconfig" {
            $Status = $false
            if ($API.IsServer) {
                if ($Parameters.workername -and $Parameters.machinename) {
                    $Client = $APIClients.ToArray() | Where-Object {$_.workername -eq $Parameters.workername -and $_.machinename -eq $Parameters.machinename}
                    if ($Client) {
                        $Client.machineip = $Parameters.myip
                        $Client.port      = $Parameters.port 
                        $Client.timestamp = Get-UnixTimestamp
                    }
                    else {[void]$APIClients.Add([PSCustomObject]@{workername = $Parameters.workername; machinename = $Parameters.machinename; machineip = $Parameters.myip; port = $Parameters.port; timestamp = Get-UnixTimestamp})}
                }
                $Result = [PSCustomObject]@{}
                $Parameters.config -split ',' | Where-Object {$_} | Foreach-Object {
                    $GetConfigA = @($_ -split 'ZZZ' | Select-Object)
                    if ($PathToFile = Get-ConfigPath -ConfigName $GetConfigA[0] -WorkerName $Parameters.workername -GroupName $Parameters.groupname) {
                        $ConfigLwt = Get-UTCToUnix (Get-ChildItem $PathToFile).LastWriteTimeUtc
                        $GetConfigNew = ($GetConfigA.Count -lt 2) -or ([int]$GetConfigA[1] -lt $ConfigLwt)
                        $Result | Add-Member $GetConfigA[0] ([PSCustomObject]@{
                                                    isnew = $GetConfigNew
                                                    lwt   = $ConfigLwt
                                                    data  = if ($GetConfigNew) {Get-ConfigContent -ConfigName $GetConfigA[0] -WorkerName $Parameters.workername -GroupName $Parameters.groupname}
                                                    }) -Force
                        $Status = $true
                    }
                }
            }
            if (-not $Status) {
                $Result = if (-not $API.IsServer) {"$($API.MachineName) is not a server"}
                        elseif ($API.Version.Version -ne $Parameters.version) {"Server runs on wrong Version v$($API.Version.Version)"}
                        else {"No data found"}
            }
            $Data = [PSCustomObject]@{Status=$Status;Content=$Result;ExcludeList=$Session.Config.ExcludeServerConfigVars} | ConvertTo-Json -Depth 10

            $Status = $Client = $PathToFile = $ConfigLwt = $Result = $GetConfigA = $GetConfigNew = $null
            Remove-Variable -Name Status, Client, PathToFile, ConfigLwt, Result, GetConfigA, GetConfigNew -ErrorAction Ignore
            Break
        }
        "/getjob" {
            if ($API.IsServer) {
                $Status = $false
                if ($Parameters.workername -and $Parameters.machinename) {
                    $Client = $APIClients.ToArray() | Where-Object {$_.workername -eq $Parameters.workername -and $_.machinename -eq $Parameters.machinename}
                    if ($Client) {
                        $Client.machineip = $Parameters.myip
                        $Client.port      = $Parameters.port; 
                        $Client.timestamp = Get-UnixTimestamp
                    }
                    else {[void]$APIClients.Add([PSCustomObject]@{workername = $Parameters.workername; machinename = $Parameters.machinename; machineip = $Parameters.myip; port = $Parameters.port; timestamp = Get-UnixTimestamp})}
                }
                $Result = $null
                try {
                    # an invalid url would poison this server's asyncloader (#3052)
                    if ("$($Parameters.url)" -notmatch "^https?://") {throw "invalid url `"$($Parameters.url)`" received"}
                    $pbody = $null
                    if ($Parameters.body -match "^{.+}$") {
                        $pbody_in = $Parameters.body | ConvertFrom-Json -ErrorAction Ignore
                        $pbody_in.PSObject.Properties | Foreach-Object {if ($pbody -eq $null) {$pbody = @{}};$pbody[$_.Name] = $_.Value}

                        $pbody_in = $null
                        Remove-Variable -Name pbody_in -ErrorAction Ignore
                    } elseif ($Parameters.body -match '^".*"$') {
                        # a string body arrives JSON-quoted by the client: decode it once
                        $pbody = $Parameters.body | ConvertFrom-Json -ErrorAction Ignore
                    }
                    $pheaders = $null
                    if ($Parameters.headers -match "^{.+}$") {
                        $pheaders_in = $Parameters.headers | ConvertFrom-Json -ErrorAction Ignore
                        $pheaders_in.PSObject.Properties | Foreach-Object {if ($pheaders -eq $null) {$pheaders = @{}};$pheaders[$_.Name] = $_.Value}

                        $pheaders_in = $null
                        Remove-Variable -Name pheaders_in -ErrorAction Ignore
                    }
                    if ($Parameters.jobkey -eq "morerates") {
                        try {
                            $RatesUri = [System.Uri]$Parameters.url
                            $RatesQry = [System.Web.HttpUtility]::ParseQueryString($RatesUri.Query)
                            Compare-Object $Session.GetTicker.ToArray() @([System.Web.HttpUtility]::UrlDecode($RatesQry["symbols"]) -split ',' | Select-Object) | Where-Object {$_.SideIndicator -eq "=>" -and $_.InputObject} | Foreach-Object {[void]$Session.GetTicker.Add($_.InputObject.ToUpper())}
                            $SymbolStr = "$(($Session.GetTicker.ToArray() | Sort-Object) -join ',')".ToUpper()
                            $Parameters.url = "https://api.rbminer.net/cmc.php?symbols=$($SymbolStr)"

                            $RatesUri = $RatesQry = $SymbolStr = $null
                            Remove-Variable -Name RatesUri, RatesQry, SymbolStr -ErrorAction Ignore
                        } catch {}
                    }
                    if ($EnableFixBigInt) {
                        $Result = Invoke-GetUrlAsync $Parameters.url -requestmethod $Parameters.requestmethod -method $Parameters.method -cycletime $Parameters.cycletime -retry $Parameters.retry -retrywait $Parameters.retrywait -tag $Parameters.tag -delay $Parameters.delay -timeout $Parameters.timeout -body $pbody -headers $pheaders -jobkey $Parameters.jobkey -fixbigint $(Get-Yes $Parameters.fixbigint)
                    } else {
                        $Result = Invoke-GetUrlAsync $Parameters.url -requestmethod $Parameters.requestmethod -method $Parameters.method -cycletime $Parameters.cycletime -retry $Parameters.retry -retrywait $Parameters.retrywait -tag $Parameters.tag -delay $Parameters.delay -timeout $Parameters.timeout -body $pbody -headers $pheaders -jobkey $Parameters.jobkey
                    }
                    if ($Result) {$Status = $true}
                } catch {}
                $Data = [PSCustomObject]@{Status=$Status;Content=if ($Result -is [array]) {@($Result | Select-Object)} else {$Result}} | ConvertTo-Json -Depth 10 -Compress

                $Status = $Client = $pbody = $pheaders = $Result = $null
                Remove-Variable -Name Status, Client, pbody, pheaders, Result -ErrorAction Ignore
            }
            break
        }
        "/getmrr" {
            if ($API.IsServer) {
                $Status = $false
                if ($Parameters.workername -and $Parameters.machinename) {
                    $Client = $APIClients.ToArray() | Where-Object {$_.workername -eq $Parameters.workername -and $_.machinename -eq $Parameters.machinename}
                    if ($Client) {
                        $Client.machineip = $Parameters.myip
                        $Client.port      = $Parameters.port; 
                        $Client.timestamp = Get-UnixTimestamp
                    }
                    else {[void]$APIClients.Add([PSCustomObject]@{workername = $Parameters.workername; machinename = $Parameters.machinename; machineip = $Parameters.myip; port = $Parameters.port; timestamp = Get-UnixTimestamp})}
                }
                $Result = $null
                try {
                    if (-not $Parameters.key) {
                        $Parameters | Add-Member key $Session.Config.Pools.MiningRigRentals.API_Key -Force
                    }
                    if ($Parameters.key -eq $Session.Config.Pools.MiningRigRentals.API_Key) {
                        $Parameters | Add-Member secret $Session.Config.Pools.MiningRigRentals.API_Secret -Force
                        $Parameters | Add-Member nonce 0 -Force
                    }
                    if ($Parameters.key -and $Parameters.secret) {
                        $Params = [hashtable]@{}
                        ($Parameters.params | ConvertFrom-Json -ErrorAction Ignore).PSObject.Properties | Where-Object MemberType -eq "NoteProperty" | Foreach-Object {$Params[$_.Name] = $_.Value}

                        $regex = "$($Parameters.regex)"
                        $regexfld = "$($Parameters.regexfld)"
                        $regexmatch = Get-Yes $Parameters.regexmatch
                        $cycletime = [int]$Parameters.cycletime
                        $nonce     = [int]$Parameters.nonce

                        if (-not $nonce -and $cycletime -and (Test-Path Variable:Global:AsyncLoader) -and $AsyncLoader.Timestamp -and ($AsyncLoader.Timestamp -gt (Get-Date).ToUniversalTime().AddMinutes(-10))) {
                            $Result = Invoke-MiningRigRentalRequestAsync $Parameters.endpoint $Parameters.key $Parameters.secret -method $Parameters.method -params $Params -Timeout $Parameters.Timeout -cycletime $cycletime -retry $Parameters.retry -retrywait $Parameters.retrywait -Raw
                            if ($regexfld -and $regex -and $Result.data) {
                                if ($regexmatch) {
                                    $Result.data = $Result.data | Where-Object {$_.$regexfld -match $regex}
                                } else {
                                    $Result.data = $Result.data | Where-Object {$_.$regexfld -notmatch $regex}
                                }
                            }
                        } else {
                            $Result = Invoke-MiningRigRentalRequest $Parameters.endpoint $Parameters.key $Parameters.secret -method $Parameters.method -params $Params -Timeout $Parameters.Timeout -nonce $nonce -regexfld $regexfld -regex $regex -regexmatch $regexmatch -Raw -Cache $(if ($cycletime) {30} else {0})
                        }

                        $Status = $true
                    }
                } catch {}
                $Data = [PSCustomObject]@{Status=$Status;Content=$Result} | ConvertTo-Json -Depth 10 -Compress

                $Client = $cycletime = $nonce = $regex = $regexfld = $regexmatch = $Result = $Status = $null
                Remove-Variable -Name Client, cycletime, nonce, regex, regexfld, regexmatch, Result, Status -ErrorAction Ignore
            }
            break
        }
        "/getbinance" {
            if ($API.IsServer) {
                $Status = $false
                if ($Parameters.workername -and $Parameters.machinename) {
                    $Client = $APIClients.ToArray() | Where-Object {$_.workername -eq $Parameters.workername -and $_.machinename -eq $Parameters.machinename}
                    if ($Client) {
                        $Client.machineip = $Parameters.myip
                        $Client.port      = $Parameters.port
                        $Client.timestamp = Get-UnixTimestamp
                    }
                    else {[void]$APIClients.Add([PSCustomObject]@{workername = $Parameters.workername; machinename = $Parameters.machinename; machineip = $Parameters.myip; port = $Parameters.port; timestamp = Get-UnixTimestamp})}
                }
                $Result = $null
                try {
                    if (-not $Parameters.key -and $Session.Config.Pools.Binance.API_Key  -and $Session.Config.Pools.Binance.API_Secret) {
                        $Parameters | Add-Member key    $Session.Config.Pools.Binance.API_Key -Force
                        $Parameters | Add-Member secret $Session.Config.Pools.Binance.API_Secret -Force
                    }
                    if ($Parameters.key -and $Parameters.secret) {
                        $Params = [hashtable]@{}
                        ($Parameters.params | ConvertFrom-Json -ErrorAction Ignore).PSObject.Properties | Where-Object MemberType -eq "NoteProperty" | Foreach-Object {$Params[$_.Name] = $_.Value}
                        $Result = Invoke-BinanceRequest $Parameters.endpoint $Parameters.key $Parameters.secret -method $Parameters.method -params $Params -Timeout $Parameters.Timeout -Cache 30
                        $Status = $true
                    }
                } catch {}
                $Data = [PSCustomObject]@{Status=$Status;Content=$Result} | ConvertTo-Json -Depth 10 -Compress

                $Status = $Client = $Params = $Result = $null
                Remove-Variable -Name Status, Client, Params, Result -ErrorAction Ignore
            }
            break
        }
        "/getnh" {
            if ($API.IsServer) {
                $Status = $false
                if ($Parameters.workername -and $Parameters.machinename) {
                    $Client = $APIClients.ToArray() | Where-Object {$_.workername -eq $Parameters.workername -and $_.machinename -eq $Parameters.machinename}
                    if ($Client) {
                        $Client.machineip = $Parameters.myip
                        $Client.port      = $Parameters.port
                        $Client.timestamp = Get-UnixTimestamp
                    }
                    else {[void]$APIClients.Add([PSCustomObject]@{workername = $Parameters.workername; machinename = $Parameters.machinename; machineip = $Parameters.myip; port = $Parameters.port; timestamp = Get-UnixTimestamp})}
                }
                $Result = $null
                try {
                    if (-not $Parameters.key -and $Session.Config.Pools.NiceHash.API_Key  -and $Session.Config.Pools.NiceHash.API_Secret -and $Session.Config.Pools.NiceHash.OrganizationID) {
                        $Parameters | Add-Member key    $Session.Config.Pools.NiceHash.API_Key -Force
                        $Parameters | Add-Member secret $Session.Config.Pools.NiceHash.API_Secret -Force
                        $Parameters | Add-Member orgid  $Session.Config.Pools.NiceHash.OrganizationID -Force
                    }
                    if ($Parameters.key -and $Parameters.secret -and $Parameters.orgid) {
                        $Params = [hashtable]@{}
                        ($Parameters.params | ConvertFrom-Json -ErrorAction Ignore).PSObject.Properties | Where-Object MemberType -eq "NoteProperty" | Foreach-Object {$Params[$_.Name] = $_.Value}
                        $Result = Invoke-NHRequest $Parameters.endpoint $Parameters.key $Parameters.secret $Parameters.orgid -method $Parameters.method -params $Params -Timeout $Parameters.Timeout -Cache 30
                        $Status = $true
                    }
                } catch {}
                $Data = [PSCustomObject]@{Status=$Status;Content=$Result} | ConvertTo-Json -Depth 10 -Compress

                $Status = $Client = $Params = $Result = $null
                Remove-Variable -Name Status, Client, Params, Result -ErrorAction Ignore
            }
            break
        }
        "/getunmineable" {
            if ($API.IsServer) {
                $Status = $false
                if ($Parameters.workername -and $Parameters.machinename) {
                    $Client = $APIClients.ToArray() | Where-Object {$_.workername -eq $Parameters.workername -and $_.machinename -eq $Parameters.machinename}
                    if ($Client) {
                        $Client.machineip = $Parameters.myip
                        $Client.port      = $Parameters.port
                        $Client.timestamp = Get-UnixTimestamp
                    }
                    else {[void]$APIClients.Add([PSCustomObject]@{workername = $Parameters.workername; machinename = $Parameters.machinename; machineip = $Parameters.myip; port = $Parameters.port; timestamp = Get-UnixTimestamp})}
                }
                $Result = $null
                try {
                    if (-not $Parameters.key -and $Session.Config.Pools.unMineable.API_Key  -and $Session.Config.Pools.unMineable.API_Secret) {
                        $Parameters | Add-Member key    $Session.Config.Pools.unMineable.API_Key -Force
                        $Parameters | Add-Member secret $Session.Config.Pools.unMineable.API_Secret -Force
                    }
                    if ($Parameters.key -and $Parameters.secret) {
                        $Params = [hashtable]@{}
                        ($Parameters.params | ConvertFrom-Json -ErrorAction Ignore).PSObject.Properties | Where-Object MemberType -eq "NoteProperty" | Foreach-Object {$Params[$_.Name] = $_.Value}
                        $Result = Invoke-UnMineableRequest $Parameters.endpoint $Parameters.key $Parameters.secret -method $Parameters.method -params $Params -Timeout $Parameters.Timeout -Cache 30
                        $Status = $true
                    }
                } catch {}
                $Data = [PSCustomObject]@{Status=$Status;Content=$Result} | ConvertTo-Json -Depth 10 -Compress

                $Status = $Client = $Params = $Result = $null
                Remove-Variable -Name Status, Client, Params, Result -ErrorAction Ignore
            }
            break
        }
        "/mrrstats" {
            [System.Collections.ArrayList]$Mrr_Data = @()
            $CpuDevices = ($API.Devices | Where-Object Type -eq "CPU" | Measure-Object).Count
            $GpuDevices = ($API.Devices | Where-Object Type -eq "GPU" | Measure-Object).Count

            if ($Pool_Request = Get-MiningRigRentalAlgos) {
                $ActiveMiners = @()

                if ($API.ActiveMiners) {
                    $ActiveMiners = ConvertFrom-APIJson $API.ActiveMiners
                }

                [hashtable]$StatsCPU = @{}
                [hashtable]$StatsGPU = @{}
                if ($CpuDevices) {
                    $StatsCache.Keys | Where-Object {$_ -match "CPU#.+_(.+)_HashRate"} | Foreach-Object {if ($StatsCPU[$Matches[1]] -lt $StatsCache.$_.Day) {$StatsCPU[$Matches[1]] = $StatsCache.$_.Day}}
                    $ActiveMiners | Where-Object {$_.DeviceName -match "CPU"} | Group-Object {$_.BaseAlgorithm[0]} | Foreach-Object {$StatsCPU[$_.Name] = ($_.Group.Speed | Measure-Object -Maximum).Maximum}
                }
                if ($GpuDevices) {
                    $StatsCache.Keys | Where-Object {$_ -match "GPU#.+_(.+)_HashRate"} | Foreach-Object {if ($StatsGPU[$Matches[1]] -lt $StatsCache.$_.Day) {$StatsGPU[$Matches[1]] = $StatsCache.$_.Day}}
                    $ActiveMiners | Where-Object {$_.DeviceName -match "GPU"} | Group-Object {$_.BaseAlgorithm[0]} | Foreach-Object {$StatsGPU[$_.Name] = ($_.Group.Speed | Measure-Object -Maximum).Maximum}
                }
                $Pool_Request | Foreach-Object {
                    $Algo  = Get-MiningRigRentalAlgorithm $_.name
                    $Speed = [Double]$StatsCPU[$Algo] + [Double]$StatsGPU[$Algo]
                    [void]$Mrr_Data.Add([PSCustomObject]@{
                        Algorithm = $Algo
                        Title     = $_.display
                        SuggPrice = $_.suggested_price.amount
                        LastPrice = $_.stats.prices.last.amount
                        RigsPrice = ($Speed / (Get-MiningRigRentalsDivisor $_.suggested_price.unit))*[double]$_.suggested_price.amount
                        Unit      = $_.hashtype.ToUpper()
                        Hot       = $_.hot
                        RigsAvail = $_.stats.available.rigs
                        RigsRented= $_.stats.rented.rigs
                        HashRate  = $Speed
                    })
                }
            }
            $Data = ConvertTo-Json @($Mrr_Data) -Depth 10 -Compress

            $ActiveMiners = $Algo = $CpuDevices = $GpuDevices = $Mrr_Data = $Pool_Request = $Speed = $StatsCPU = $StatsGPU = $null
            Remove-Variable -Name ActiveMiners, Algo, CpuDevices, GpuDevices, Mrr_Data, Pool_Request, Speed, StatsCPU, StatsGPU -ErrorAction Ignore
            break
        }
        "/mrrrigs" {
            [System.Collections.ArrayList]$Mrr_Data = @()
            $CpuDevices = ($API.Devices | Where-Object Type -eq "CPU" | Measure-Object).Count
            $GpuDevices = ($API.Devices | Where-Object Type -eq "GPU" | Measure-Object).Count

            if ($Session.Config.Pools.MiningRigRentals.API_Key -and $Session.Config.Pools.MiningRigRentals.API_Secret) {
                $Workers = @($Session.Config.DeviceModel | Where-Object {$Session.Config.Devices.$_.Worker} | Foreach-Object {$Session.Config.Devices.$_.Worker} | Select-Object -Unique) + $Session.Config.WorkerName | Select-Object -Unique
                if (($Pool_Request = Get-MiningRigRentalAlgos) -and ($AllRigs_Request = Get-MiningRigRentalRigs -key $Session.Config.Pools.MiningRigRentals.API_Key -secret $Session.Config.Pools.MiningRigRentals.API_Secret -workers $Workers)) {
                    $ActiveMiners = @()

                    if ($API.ActiveMiners) {
                        $ActiveMiners = ConvertFrom-APIJson $API.ActiveMiners
                    }
                    
                    [hashtable]$StatsCPU = @{}
                    [hashtable]$StatsGPU = @{}
                    if ($CpuDevices) {
                        $StatsCache.Keys | Where-Object {$_ -match "CPU#.+_(.+)_HashRate"} | Foreach-Object {if ($StatsCPU[$Matches[1]] -lt $StatsCache.$_.Day) {$StatsCPU[$Matches[1]] = $StatsCache.$_.Day}}
                        $ActiveMiners | Where-Object {$_.DeviceName -match "CPU"} | Group-Object {$_.BaseAlgorithm[0]} | Foreach-Object {$StatsCPU[$_.Name] = ($_.Group.Speed | Measure-Object -Maximum).Maximum}
                    }
                    if ($GpuDevices) {
                        $StatsCache.Keys | Where-Object {$_ -match "GPU#.+_(.+)_HashRate"} | Foreach-Object {if ($StatsGPU[$Matches[1]] -lt $StatsCache.$_.Day) {$StatsGPU[$Matches[1]] = $StatsCache.$_.Day}}
                        $ActiveMiners | Where-Object {$_.DeviceName -match "GPU"} | Group-Object {$_.BaseAlgorithm[0]} | Foreach-Object {$StatsGPU[$_.Name] = ($_.Group.Speed | Measure-Object -Maximum).Maximum}
                    }
                    $AllRigs_Request | Foreach-Object {
                        $Rig = $_
                        if ($Pool_Data = $Pool_Request | Where-Object {$_.name -eq $Rig.type}) {
                            $Algo  = Get-MiningRigRentalAlgorithm $_.type
                            $Speed = [Double]$StatsCPU[$Algo] + [Double]$StatsGPU[$Algo]
                            [void]$Mrr_Data.Add([PSCustomObject]@{
                                Algorithm = $Algo
                                Title     = $Pool_Data.display
                                SuggPrice = $Pool_Data.suggested_price.amount
                                LastPrice = $Pool_Data.stats.prices.last.amount
                                RigsPrice = [double]$Rig.hashrate.advertised.hash*[double]$Rig.price.BTC.price
                                Unit      = "$($Pool_Data.hashtype)".ToUpper()
                                Hot       = $Pool_Data.hot
                                RigsAvail = $Pool_Data.stats.available.rigs
                                RigsRented= $Pool_Data.stats.rented.rigs
                                Price     = $Rig.price.BTC.price
                                MinPrice  = $Rig.price.BTC.minimum
                                Modifier  = $Rig.price.BTC.modifier
                                Multiplier= Get-MiningRigRentalsDivisor $Rig.price.type
                                PriceData = $Rig.price
                                MinHours  = $Rig.minhours
                                MaxHours  = $Rig.maxhours
                                HashRate  = $Speed
                                HashRateAdv = $Rig.hashrate.advertised.hash * (Get-MiningRigRentalsDivisor $Rig.hashrate.advertised.type)
                            })
                        }
                    }
                }
            }
            $Data = ConvertTo-Json @($Mrr_Data) -Depth 10 -Compress

            $ActiveMiners = $AllRigs_Request = $Algo = $CpuDevices = $GpuDevices = $Mrr_Data = $Pool_Data = $Pool_Request = $Rig = $Speed = $StatsCPU = $StatsGPU = $null
            Remove-Variable -Name ActiveMiners, AllRigs_Request, Algo, CpuDevices, GpuDevices, Mrr_Data, Pool_Data, Pool_Request, Rig, Speed, StatsCPU, StatsGPU -ErrorAction Ignore
            break
        }
        "/mrrcontrol" {
            $Data = try {
                (Get-ContentByStreamReader ".\Data\mrrcontrol.json" | ConvertFrom-Json -ErrorAction Stop) | Foreach-Object {
                    [PSCustomObject]@{
                        Name = $_.Name
                        PriceFactor = $_.PriceFactor
                        Algorithms = $_.Algorithms
                        LastReset = "$(([datetime]$_.LastReset).ToString("yyyy-MM-dd HH:mm:ss"))"
                    }
                }
            } catch {}
            $Data = if ($Data) {ConvertTo-Json $Data -Depth 10} else {"[]"}
            break
        }
        "/mrrconfig" {
            # the sections of mrr.config.txt (per worker) and mrralgorithms.config.txt (per algorithm), plus the pools.config.txt values they override
            $Data = "{}"
            try {
                $MrrPools  = if (Test-Config "Pools" -Exists) {Get-ConfigContent "Pools"} else {$null}
                $MrrPool   = if ($MrrPools -ne $null -and $MrrPools -isnot [string]) {$MrrPools.MiningRigRentals} else {$null}
                $MrrSetup  = (Get-ChildItemContent ".\Data\PoolsConfigDefault.ps1").MiningRigRentals
                $MrrFields = [ordered]@{Workers = (Get-MiningRigRentalConfigFields "MRR"); Algorithms = (Get-MiningRigRentalConfigFields "MRRAlgorithms")}

                $MrrDefaults = [ordered]@{}
                $MrrHelp     = [ordered]@{}
                foreach ($MrrField in @(@($MrrFields.Workers.Keys) + @($MrrFields.Algorithms.Keys) + @("AutoCreateMinCPUProfitBTC") | Select-Object -Unique)) {
                    $MrrDefaults[$MrrField] = if ($MrrPool -ne $null -and $MrrPool.$MrrField -ne $null) {"$($MrrPool.$MrrField)"} elseif ($MrrSetup.Fields.$MrrField -ne $null) {"$($MrrSetup.Fields.$MrrField)"} else {""}
                    if ($MrrSetup.SetupFields.$MrrField -ne $null) {$MrrHelp[$MrrField] = "$($MrrSetup.SetupFields.$MrrField)"}
                }

                # the worker names of this rig, like the pool module builds them
                $MrrWorker = "$($Session.Config.Pools.MiningRigRentals.Worker)".Trim()
                if ($MrrWorker -eq "" -or $MrrWorker.StartsWith('$')) {$MrrWorker = "$($Session.Config.WorkerName)"}
                $MrrLocal   = @(@($Session.Config.DeviceModel | Where-Object {$Session.Config.Devices.$_.Worker} | Foreach-Object {"$($Session.Config.Devices.$_.Worker)"}) + @($MrrWorker) | Where-Object {$_} | Select-Object -Unique)
                $MrrUse     = @("$($MrrPool.UseWorkerName)" -split "[,; ]+" | Where-Object {$_} | Select-Object -Unique)
                $MrrExclude = @("$($MrrPool.ExcludeWorkerName)" -split "[,; ]+" | Where-Object {$_} | Select-Object -Unique)

                $MrrConfig   = if (Test-Config "Config" -Exists) {Get-ConfigContent "Config"} else {$null}
                $MrrSelected = @(Get-ConfigPoolNames $MrrConfig)
                $MrrExcluded = @(Get-ConfigPoolNames $MrrConfig -Field "ExcludePoolName")

                $Data = ConvertTo-Json ([ordered]@{
                    Fields     = $MrrFields
                    Defaults   = $MrrDefaults
                    Help       = $MrrHelp
                    Workers    = @(Get-MiningRigRentalConfigSections -ConfigName "MRR" -Names $MrrLocal | Foreach-Object {
                        $MrrIsLocal = [bool]($MrrLocal -icontains $_.Name)
                        $_ | Add-Member Local $MrrIsLocal -Force
                        $_ | Add-Member Used ($MrrIsLocal -and (-not $MrrUse.Count -or $MrrUse -icontains $_.Name) -and ($MrrExclude -inotcontains $_.Name)) -Force
                        $_
                    })
                    Algorithms = @(Get-MiningRigRentalConfigSections -ConfigName "MRRAlgorithms")
                    Managed    = [ordered]@{Workers = (Test-ConfigManagedByServer "mrr"); Algorithms = (Test-ConfigManagedByServer "mrralgorithms"); Pool = (Test-ConfigManagedByServer "pools")}
                    ServerName = "$($Session.Config.ServerName)"
                    Pool       = [ordered]@{
                        Selected          = [bool]((-not $MrrSelected.Count -or $MrrSelected -icontains "MiningRigRentals") -and ($MrrExcluded -inotcontains "MiningRigRentals"))
                        HasCredentials    = [bool]("$($MrrPool.API_Key)".Trim() -ne "" -and "$($MrrPool.API_Secret)".Trim() -ne "")
                        UseWorkerName     = $MrrUse
                        ExcludeWorkerName = $MrrExclude
                    }
                }) -Depth 10 -Compress
            } catch {
                Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Error reading the MRR config: $($_.Exception.Message)" -Append -Timestamp
            }
            $MrrPools = $MrrPool = $MrrSetup = $MrrFields = $MrrDefaults = $MrrHelp = $MrrField = $MrrWorker = $MrrLocal = $MrrUse = $MrrExclude = $MrrConfig = $MrrSelected = $MrrExcluded = $MrrIsLocal = $null
            Break
        }
        "/savemrrconfig" {
            # POST ConfigName=MRR|MRRAlgorithms, Action=update|delete, Name, [Tag], [Data=<fields json>]
            $Success = $false
            $ErrMsg  = ""
            $MrrName = "$($Parameters.Name)".Trim()
            $MrrConfigName = if ("$($Parameters.ConfigName)".Trim() -ieq "MRRAlgorithms") {"MRRAlgorithms"} else {"MRR"}
            if ($API.LockConfig) {
                $ErrMsg = "The configuration is locked (APIlockConfig in config.txt)"
            } elseif (Test-ConfigManagedByServer $MrrConfigName.ToLower()) {
                $ErrMsg = "$($MrrConfigName.ToLower()).config.txt is managed by the server $($Session.Config.ServerName)"
            } else {
                try {
                    $MrrAction = "$($Parameters.Action)".Trim().ToLower()
                    if ($MrrAction -notin @("update","delete")) {throw "Unknown action"}
                    $MrrData = $null
                    if ($MrrAction -eq "update") {
                        if ("$($Parameters.Data)" -eq "") {throw "No data received"}
                        $MrrData = $Parameters.Data | ConvertFrom-Json -ErrorAction Stop
                    }
                    $MrrName = Set-MiningRigRentalConfigSection -Name $MrrName -ConfigName $MrrConfigName -Action $MrrAction -Data $MrrData -Tag "$($Parameters.Tag)"
                    $Success = $true
                } catch {
                    $Success = $false
                    $ErrMsg = "$($_.Exception.Message)"
                    Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Error saving the MRR config: $($_.Exception.Message)" -Append -Timestamp
                }
            }
            $Data = ConvertTo-Json ([PSCustomObject]@{Success=$Success;Error=$ErrMsg;Name="$MrrName"}) -Depth 10
            $Success = $ErrMsg = $MrrName = $MrrConfigName = $MrrAction = $MrrData = $null
            Break
        }
        "/minerapis" {
            # class names of Modules\MinerAPIs.psm1 for the custom miner form (Wrapper first); cached per file version
            $APIsFile = ".\Modules\MinerAPIs.psm1"
            $APIsLwt  = (Get-ChildItem $APIsFile).LastWriteTimeUtc
            $CacheTime = (Get-Date).ToUniversalTime()
            if (-not $APICacheDB.ContainsKey("minerapis") -or $APICacheDB["minerapis"].LastWrite -ne $APIsLwt) {
                $APIsList = @([regex]::Matches((Get-ContentByStreamReader $APIsFile),"(?m)^class\s+(\w+)\s*:\s*Miner\b") | Foreach-Object {$_.Groups[1].Value} | Where-Object {$_ -notin @("Wrapper","CustomWrapper")} | Sort-Object -Unique)
                $APICacheDB["minerapis"] = [PSCustomObject]@{LastWrite = $APIsLwt; LastAccess = $CacheTime; Data = @(@("Wrapper") + $APIsList)}
            }
            $APICacheDB["minerapis"].LastAccess = $CacheTime
            $Data = ConvertTo-Json @($APICacheDB["minerapis"].Data) -Depth 10
            $APIsFile = $APIsLwt = $APIsList = $CacheTime = $null
            Break
        }
        "/customminers" {
            # raw definitions of customminers.config.txt (the form edits the raw strings) plus a per-miner status block
            $CmConfig = Get-ConfigContent "CustomMiners"
            $Data = if ($CmConfig -and $CmConfig -isnot [string] -and $CmConfig -isnot [array]) {
                ConvertTo-Json @($CmConfig.PSObject.Properties | Foreach-Object {
                    $CmName = $_.Name
                    $CmDef  = $_.Value
                    $CmOS   = $CmDef."$(Get-CustomMinerPlatform)"
                    $CmUri  = "$($CmOS.Uri)".Trim()
                    $CmExe  = "$($CmOS.Path)".Trim() -replace "^[\\/]+" -replace "/","\"
                    $CmBin  = if ($CmExe) {".\Bin\Custom-$($CmName)\$($CmExe)"} else {""}
                    $CmUriMatch = $false
                    if ($CmUri -and (Test-Path ".\Bin\Custom-$($CmName)\_uri.json")) {
                        try {$CmUriMatch = (Get-ContentByStreamReader ".\Bin\Custom-$($CmName)\_uri.json" | ConvertFrom-Json -ErrorAction Stop).URI -eq $CmUri} catch {}
                    }
                    $CmOut = [PSCustomObject]@{Name = $CmName}
                    $CmDef.PSObject.Properties | Where-Object {$_.Name -ne "Name"} | Foreach-Object {$CmOut | Add-Member $_.Name $_.Value -Force}
                    $CmOut | Add-Member Status ([PSCustomObject]@{
                        Valid          = Test-CustomMinerName $CmName
                        HasBinaryForOS = [bool]($CmUri -and $CmExe)
                        Installed      = [bool]($CmBin -and (Test-Path $CmBin))
                        UriMatch       = $CmUriMatch
                        StatCount      = (Get-ChildItem ".\Stats\Miners" -File -Filter "*-$($CmName)-*_Hashrate.txt" -ErrorAction Ignore | Measure-Object).Count
                    }) -Force
                    $CmOut
                }) -Depth 10
            } else {"[]"}
            $CmConfig = $CmName = $CmDef = $CmOS = $CmUri = $CmExe = $CmBin = $CmUriMatch = $CmOut = $null
            Break
        }
        "/savecustomminer" {
            # POST Action=add|update|delete, Name, [OldName], Data=<definition json>, [Userpool=<userpool json>]
            $Success = $false
            $ErrMsg  = ""
            $UpWarning = ""
            if ($API.LockConfig) {
                $ErrMsg = "The configuration is locked (APIlockConfig in config.txt)"
            } elseif (Test-ConfigManagedByServer "customminers") {
                $ErrMsg = "customminers.config.txt is managed by the server $($Session.Config.ServerName)"
            } else {
                try {
                    $CmAction = "$($Parameters.Action)".Trim().ToLower()
                    $CmName   = "$($Parameters.Name)".Trim()
                    $CmOld    = "$($Parameters.OldName)".Trim()
                    if ($CmAction -notin @("add","update","delete")) {throw "Unknown action"}
                    if (-not (Test-CustomMinerName $CmName)) {throw "Invalid name: use letters, digits and underscore only, and not the name of a built-in miner"}

                    $ConfigActual = Get-ConfigContent "CustomMiners"
                    if ($ConfigActual -eq $null -or $ConfigActual -is [string] -or $ConfigActual -is [array]) {$ConfigActual = [PSCustomObject]@{}}
                    $ChangeTag = Get-ContentDataMD5hash($ConfigActual)

                    if ($CmAction -eq "delete") {
                        if ($ConfigActual.PSObject.Properties[$CmName]) {[void]$ConfigActual.PSObject.Properties.Remove($CmName)}
                    } else {
                        if ("$($Parameters.Data)" -eq "") {throw "No data received"}
                        $CmData = $Parameters.Data | ConvertFrom-Json -ErrorAction Stop

                        $CmVendors = @(Get-ConfigArray "$($CmData.Vendors)" | Foreach-Object {"$_".Trim().ToUpper()} | Where-Object {$_ -in @("AMD","CPU","INTEL","NVIDIA")} | Select-Object -Unique)
                        if (-not $CmVendors.Count) {throw "Select at least one device type (AMD, CPU, INTEL, NVIDIA)"}
                        if ("$($CmData.Port)".Trim() -notmatch "^\d+$" -or [int]"$($CmData.Port)".Trim() -lt 1024 -or [int]"$($CmData.Port)".Trim() -gt 65000) {throw "The API port must be a number between 1024 and 65000"}
                        if (-not (("$($CmData.Windows.Uri)".Trim() -and "$($CmData.Windows.Path)".Trim()) -or ("$($CmData.Linux.Uri)".Trim() -and "$($CmData.Linux.Path)".Trim()) -or ("$($CmData.LinuxArm.Uri)".Trim() -and "$($CmData.LinuxArm.Path)".Trim()))) {throw "Enter a download URL and the executable for at least one platform (Windows, Linux or Linux ARM)"}
                        if ("$($CmData.HashRateRegex)".Trim() -ne "") {
                            try {[void][regex]::new("$($CmData.HashRateRegex)".Trim())} catch {throw "Invalid hashrate regex: $($_.Exception.Message)"}
                        } elseif ("$($CmData.API)".Trim() -ne "" -and "$($CmData.API)".Trim() -ne "Wrapper" -and (Get-ContentByStreamReader ".\Modules\MinerAPIs.psm1") -notmatch "(?m)^class\s+$([regex]::Escape("$($CmData.API)".Trim()))\s*:\s*Miner\b") {
                            throw "Unknown API class $($CmData.API)"
                        }
                        $CmCommands = @(@($CmData.Commands) | Where-Object {$_ -ne $null -and $_ -isnot [string] -and "$($_.MainAlgorithm)".Trim() -ne ""} | Foreach-Object {
                            $_.MainAlgorithm = Get-Algorithm "$($_.MainAlgorithm)".Trim()
                            $_
                        })
                        if (-not $CmCommands.Count) {throw "Add at least one algorithm"}
                        $CmData | Add-Member Commands $CmCommands -Force
                        $CmData | Add-Member Vendors ($CmVendors -join ",") -Force
                        if ("$($CmData.Version)".Trim() -eq "") {$CmData | Add-Member Version "1.0" -Force}
                        if ($CmData.PSObject.Properties["Name"]) {[void]$CmData.PSObject.Properties.Remove("Name")}
                        if ($CmData.PSObject.Properties["Status"]) {[void]$CmData.PSObject.Properties.Remove("Status")}

                        if ($CmAction -eq "add" -and $ConfigActual.PSObject.Properties[$CmName]) {throw "A custom miner named $($CmName) exists already"}
                        if ($CmAction -eq "update" -and $CmOld -ne "" -and $CmOld -ne $CmName) {
                            if ($ConfigActual.PSObject.Properties[$CmName]) {throw "A custom miner named $($CmName) exists already"}
                            if ($ConfigActual.PSObject.Properties[$CmOld]) {[void]$ConfigActual.PSObject.Properties.Remove($CmOld)}
                        }
                        $ConfigActual | Add-Member $CmName $CmData -Force
                    }

                    $Sorted = [PSCustomObject]@{}
                    $ConfigActual.PSObject.Properties.Name | Sort-Object | Foreach-Object {$Sorted | Add-Member $_ $ConfigActual.$_ -Force}
                    $Success = Set-ContentJson -PathToFile $Session.ConfigFiles["CustomMiners"].Path -Data $Sorted -MD5hash $ChangeTag
                    if (-not $Success) {throw "Could not write customminers.config.txt"}

                    # optional: create or update the userpool that came with a flight sheet (matched by name and currency)
                    if ("$($Parameters.Userpool)" -ne "" -and (Test-Config "Userpools" -Exists)) {
                        if (Test-ConfigManagedByServer "userpools") {
                            $UpWarning = "userpools.config.txt is managed by the server $($Session.Config.ServerName), the pool was not saved"
                        } else {
                            try {
                                $UpEntry = ConvertTo-UserpoolEntry -Data ($Parameters.Userpool | ConvertFrom-Json -ErrorAction Stop) -Entries @(Get-UserpoolEntries)
                                [void](Set-UserpoolEntry -Action add -Entry $UpEntry -MatchExisting)
                                Set-PoolsConfigDefault -Force > $null
                            } catch {
                                $UpWarning = "The userpool was not saved: $($_.Exception.Message)"
                            }
                        }
                    }
                } catch {
                    $Success = $false
                    $ErrMsg = "$($_.Exception.Message)"
                    Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Error saving custom miner: $($_.Exception.Message)" -Append -Timestamp
                }
            }
            $Data = ConvertTo-Json ([PSCustomObject]@{Success=$Success;Error=$ErrMsg;Warning="$UpWarning"}) -Depth 10
            $CmAction = $CmName = $CmOld = $CmData = $CmVendors = $CmCommands = $ConfigActual = $ChangeTag = $Sorted = $UpEntry = $UpWarning = $Success = $ErrMsg = $null
            Break
        }
        "/userpools" {
            # raw entries of userpools.config.txt with array index, change tag and a status block
            $UpList = @()
            try {
                $UpEntries  = @(Get-UserpoolEntries)
                $UpPools    = if (Test-Config "Pools" -Exists) {Get-ConfigContent "Pools"} else {$null}
                $UpConfig   = if (Test-Config "Config" -Exists) {Get-ConfigContent "Config"} else {$null}
                $UpSelected = @(Get-ConfigPoolNames $UpConfig)
                $UpExcluded = @(Get-ConfigPoolNames $UpConfig -Field "ExcludePoolName")
                $UpHasDefaultWallet = "$($Session.Config.Wallet)" -ne ""
                for ($UpIx = 0; $UpIx -lt $UpEntries.Count; $UpIx++) {
                    $UpEntry = $UpEntries[$UpIx]
                    $UpName  = "$($UpEntry.Name)".Trim()
                    if ($UpName -eq "") {continue}
                    $UpCur   = $(if ("$($UpEntry.Currency)".Trim() -ne "") {"$($UpEntry.Currency)"} else {"$($UpEntry.CoinSymbol)"}).Trim().ToUpper()
                    $UpSym   = "$($UpEntry.CoinSymbol)".Trim().ToUpper()
                    $UpCoin  = if ($UpSym -ne "") {Get-Coin $UpSym} else {$null}
                    $UpAlgo  = if ($UpCoin -ne $null) {"$($UpCoin.Algo)"} elseif ("$($UpEntry.Algorithm)".Trim() -ne "") {Get-Algorithm "$($UpEntry.Algorithm)".Trim()} else {""}
                    $UpSection = if ($UpPools -ne $null -and $UpPools -isnot [string] -and $UpPools.PSObject.Properties[$UpName]) {$UpPools.$UpName} else {$null}
                    $UpWallet  = if ($UpSection -ne $null -and $UpCur -ne "" -and $UpSection.PSObject.Properties[$UpCur]) {"$($UpSection.$UpCur)".Trim()} else {""}
                    $UpOut = [PSCustomObject]@{Index = $UpIx; Tag = Get-ContentDataMD5hash($UpEntry)}
                    $UpEntry.PSObject.Properties | Foreach-Object {$UpOut | Add-Member $_.Name $_.Value -Force}
                    $UpOut | Add-Member Status ([PSCustomObject]@{
                        Valid      = Test-UserpoolName $UpName
                        Enabled    = Get-Yes $UpEntry.Enable
                        Complete   = ($UpCur -ne "" -and "$($UpEntry.Host)".Trim() -ne "")
                        Currency   = $UpCur
                        CoinKnown  = ($UpCoin -ne $null)
                        CoinName   = "$(if ($UpCoin -ne $null) {$UpCoin.Name} else {$UpEntry.CoinName})"
                        Algorithm  = "$UpAlgo"
                        Region     = $(if ("$($UpEntry.Region)".Trim() -ne "") {"$(Get-Region "$($UpEntry.Region)".Trim())"} else {"US"})
                        HasSection = ($UpSection -ne $null)
                        Wallet     = $UpWallet
                        HasWallet  = ($UpWallet -ne "" -and (-not $UpWallet.StartsWith('$') -or $UpHasDefaultWallet))
                        Selected   = (-not $UpSelected.Count -or $UpSelected -icontains $UpName)
                        Excluded   = [bool]($UpExcluded -icontains $UpName)
                    }) -Force
                    $UpList += $UpOut
                }
            } catch {
                Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Error reading userpools: $($_.Exception.Message)" -Append -Timestamp
            }
            $Data = ConvertTo-Json @($UpList) -Depth 10
            $UpList = $UpEntries = $UpPools = $UpConfig = $UpSelected = $UpExcluded = $UpHasDefaultWallet = $UpIx = $UpEntry = $UpName = $UpCur = $UpSym = $UpCoin = $UpAlgo = $UpSection = $UpWallet = $UpOut = $null
            Break
        }
        "/userpoolinfo" {
            # lookups for the User Pools form (cached per data file version) plus the live config.txt state
            $UpCacheTime = (Get-Date).ToUniversalTime()
            $UpLwt = @(@("coinsdb","algorithms","regions") | Foreach-Object {(Get-ChildItem ".\Data\$($_).json" -ErrorAction Ignore).LastWriteTimeUtc.Ticks}) -join "-"
            if (-not $APICacheDB.ContainsKey("userpoolinfo") -or $APICacheDB["userpoolinfo"].LastWrite -ne $UpLwt) {
                Get-CoinsDB -Silent
                $UpCoins = [ordered]@{}
                foreach ($UpSym in @($Session.GlobalCoinsDB.Keys | Sort-Object)) {
                    $UpCoins[$UpSym] = [ordered]@{Algo = "$($Session.GlobalCoinsDB[$UpSym].Algo)"; Name = "$($Session.GlobalCoinsDB[$UpSym].Name)"}
                }
                $UpStatic = [ordered]@{
                    Algorithms   = @(Get-Algorithms -Values)
                    Coins        = $UpCoins
                    Regions      = @((Get-Regions -AsHash).Values | Sort-Object -Unique)
                    EthModes     = @("","ethproxy","ethstratumnh","qtminer","minerproxy","stratum")
                    BuiltinPools = @(Get-ChildItem ".\Pools\*.ps1" -File -ErrorAction Ignore | Select-Object -ExpandProperty BaseName | Sort-Object)
                }
                $APICacheDB["userpoolinfo"] = [PSCustomObject]@{LastWrite = $UpLwt; LastAccess = $UpCacheTime; Data = (ConvertTo-Json $UpStatic -Depth 10 -Compress)}
            }
            $APICacheDB["userpoolinfo"].LastAccess = $UpCacheTime
            $UpConfig = if (Test-Config "Config" -Exists) {Get-ConfigContent "Config"} else {$null}
            $UpLive = [ordered]@{
                PoolName          = @(Get-ConfigPoolNames $UpConfig)
                PoolNameIsDefault = ("$($UpConfig.PoolName)".Trim() -eq "`$PoolName")
                ExcludePoolName   = @(Get-ConfigPoolNames $UpConfig -Field "ExcludePoolName")
                Managed           = [ordered]@{Userpools = (Test-ConfigManagedByServer "userpools"); Pools = (Test-ConfigManagedByServer "pools"); Config = (Test-ConfigManagedByServer "config")}
                ServerName        = "$($Session.Config.ServerName)"
                WorkerName        = "$($Session.Config.WorkerName)"
                HasDefaultWallet  = ("$($Session.Config.Wallet)" -ne "")
            }
            # splice the live block into the cached static json object
            $Data = $APICacheDB["userpoolinfo"].Data
            $Data = $Data.Substring(0, $Data.Length - 1) + "," + (ConvertTo-Json $UpLive -Depth 10 -Compress).Substring(1)
            $UpCacheTime = $UpLwt = $UpCoins = $UpSym = $UpStatic = $UpConfig = $UpLive = $null
            Break
        }
        "/saveuserpool" {
            # POST Action=add|update|delete|poolname|wallet, [Index], [Tag], [Data=<entry json>], [SetWallet=1, Wallet=<wallet>], [AddToPoolName=1], [Name, Currency (poolname and wallet only)]
            $Success = $false
            $ErrMsg  = ""
            $UpWarn  = @()
            $UpIndex = -1
            $UpName  = ""
            $UpCur   = ""
            if ($API.LockConfig) {
                $ErrMsg = "The configuration is locked (APIlockConfig in config.txt)"
            } else {
                try {
                    $UpAction = "$($Parameters.Action)".Trim().ToLower()
                    if ($UpAction -notin @("add","update","delete","poolname","wallet")) {throw "Unknown action"}
                    # server-managed entries with local pools/config files: wallet and poolname stay possible
                    if ($UpAction -in @("add","update","delete") -and (Test-ConfigManagedByServer "userpools")) {throw "userpools.config.txt is managed by the server $($Session.Config.ServerName)"}
                    if ($UpAction -eq "poolname" -and (Test-ConfigManagedByServer "config")) {throw "config.txt is managed by the server $($Session.Config.ServerName)"}
                    if ($UpAction -eq "wallet" -and (Test-ConfigManagedByServer "pools")) {throw "pools.config.txt is managed by the server $($Session.Config.ServerName)"}
                    if ($UpAction -eq "poolname") {
                        $UpName = "$($Parameters.Name)".Trim()
                        if (-not (Test-UserpoolName $UpName)) {throw "Invalid pool name"}
                    } elseif ($UpAction -eq "wallet") {
                        $UpName = "$($Parameters.Name)".Trim()
                        $UpCur  = "$($Parameters.Currency)".Trim().ToUpper()
                        if (-not (Test-UserpoolName $UpName)) {throw "Invalid pool name"}
                        if ($UpCur -notmatch "^[A-Z0-9\-]+$") {throw "Invalid currency"}
                        $UpMatch = @(Get-UserpoolEntries | Where-Object {"$($_.Name)" -ieq $UpName} | Select-Object -First 1)
                        if (-not $UpMatch.Count) {throw "There is no user pool named $($UpName)"}
                        $UpName = "$($UpMatch[0].Name)"
                        Set-UserpoolWallet -Name $UpName -Currency $UpCur -Wallet "$($Parameters.Wallet)".Trim()
                    } elseif ($UpAction -eq "delete") {
                        if ("$($Parameters.Index)" -notmatch "^\d+$") {throw "No entry selected"}
                        $UpIndex = Set-UserpoolEntry -Action delete -Index ([int]"$($Parameters.Index)") -Tag "$($Parameters.Tag)"
                    } else {
                        if ("$($Parameters.Data)" -eq "") {throw "No data received"}
                        $UpEntry = ConvertTo-UserpoolEntry -Data ($Parameters.Data | ConvertFrom-Json -ErrorAction Stop) -Entries @(Get-UserpoolEntries)
                        $UpName  = $UpEntry.Name
                        $UpCur   = $UpEntry.Currency
                        if ($UpAction -eq "update") {
                            if ("$($Parameters.Index)" -notmatch "^\d+$") {throw "No entry selected"}
                            $UpIndex = Set-UserpoolEntry -Action update -Entry $UpEntry -Index ([int]"$($Parameters.Index)") -Tag "$($Parameters.Tag)"
                        } else {
                            $UpIndex = Set-UserpoolEntry -Action add -Entry $UpEntry
                        }
                        # create the pools.config.txt section now, the wallet only on request
                        if (Test-ConfigManagedByServer "pools") {
                            if (Get-Yes $Parameters.SetWallet) {$UpWarn += "pools.config.txt is managed by the server $($Session.Config.ServerName), the wallet was not written"}
                        } elseif (Get-Yes $Parameters.SetWallet) {
                            Set-UserpoolWallet -Name $UpName -Currency $UpCur -Wallet "$($Parameters.Wallet)".Trim()
                        } else {
                            Set-PoolsConfigDefault -Force > $null
                        }
                    }
                    if ($UpAction -ne "delete") {
                        if (Get-Yes $Parameters.AddToPoolName) {
                            if (Test-ConfigManagedByServer "config") {
                                $UpWarn += "config.txt is managed by the server $($Session.Config.ServerName), PoolName was not changed"
                            } else {
                                Add-ConfigPoolName -Name $UpName > $null
                            }
                        }
                        if (@(Get-ConfigPoolNames -Field "ExcludePoolName") -icontains $UpName) {$UpWarn += "$($UpName) is listed in ExcludePoolName, the pool will not be used"}
                    }
                    $Success = $true
                } catch {
                    $Success = $false
                    $ErrMsg = "$($_.Exception.Message)"
                    Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Error saving userpool: $($_.Exception.Message)" -Append -Timestamp
                }
            }
            $Data = ConvertTo-Json ([PSCustomObject]@{Success=$Success;Error=$ErrMsg;Index=$UpIndex;Name=$UpName;Currency=$UpCur;Warnings=@($UpWarn)}) -Depth 10
            $Success = $ErrMsg = $UpWarn = $UpIndex = $UpName = $UpCur = $UpAction = $UpEntry = $UpMatch = $null
            Break
        }
        default {
            # Set index page
            if ($Path -eq "/") {
                $Path = "/index.html"
            }

            # Check if there is a file with the requested path
            $Filename = Join-Path $BasePath $Path
            if (Test-Path $Filename -PathType Leaf) {
                # If the file is a powershell script, execute it and return the output. A $Parameters parameter is sent built from the query string
                # Otherwise, just return the contents of the file
                $File = Get-ChildItem $Filename -ErrorAction Ignore

                # caching: /vendor/ is versioned (forever), own assets short + Last-Modified,
                # HTML is assembled from includes (no-cache), .ps1 endpoints never
                if ($File.Extension -eq ".ps1") {
                    $CacheControl = "no-store"
                } elseif ($Path -match '^/vendor/') {
                    $CacheControl = "public, max-age=31536000, immutable"
                } elseif ($File.Extension -match '^\.(js|css|png|jpe?g|gif|svg|ico|woff2?|json)$') {
                    $CacheControl = "public, max-age=300"
                    $LastModified = $File.LastWriteTimeUtc
                } else {
                    $CacheControl = "no-cache"
                }

                if ($LastModified -and ($IfModifiedSince = $Request.Headers["If-Modified-Since"])) {
                    try {
                        # compare at whole-second precision (http dates have no milliseconds)
                        if ([DateTime]::Parse($IfModifiedSince).ToUniversalTime() -ge [DateTime]::Parse($LastModified.ToString("R")).ToUniversalTime()) {
                            $Data        = ""
                            $StatusCode  = [System.Net.HttpStatusCode]::NotModified
                        }
                    } catch {}
                }

                if ($StatusCode -ne [System.Net.HttpStatusCode]::NotModified) {
                    If ($File.Extension -eq ".ps1") {
                        $Data = (& $File.FullName -Parameters $Parameters) -join "`r`n"
                    } elseif (@(".html",".css",".js",".json",".xml",".txt") -icontains $File.Extension) {
                        $Data = Get-ContentByStreamReader $Filename

                        if ($Data -and $File.Extension -match "htm") {
                            # Process server side includes for html files
                            # Includes are in the traditional '<!-- #include file="/path/filename.html" -->' format used by many web servers
                            $IncludeRegex = [regex]'<!-- *#include *file="(.*?)" *-->'
                            $IncludeRegex.Matches($Data) | Foreach-Object {
                                $IncludeFile = Join-Path $BasePath $_.Groups[1].Value
                                If (Test-Path $IncludeFile -PathType Leaf) {
                                    $IncludeData = Get-ContentByStreamReader $IncludeFile
                                    $Data = $Data -Replace $_.Value, $IncludeData
                                }
                            }
                        }
                    } else {
                        $Data = [System.IO.File]::ReadAllBytes($File.FullName)
                    }
                }

                $ContentType = Get-MimeType $File.Extension
            } else {
                $Data        = "URI '$Path' is not a valid resource."
                $StatusCode  = [System.Net.HttpStatusCode]::NotFound
                $ContentType = "text/html"
            }
        }
    }
    }

    # If $Data is null, the API will just return whatever data was in the previous request.  Instead, show an error
    # This happens if the script just started and hasn't filled all the properties in yet.
    If ($Data -eq $null) {
        $Data        = "API data not (yet) available"
        $StatusCode  = [System.Net.HttpStatusCode]::NotFound
        $ContentType = "text/html"
    }

    try {
        if ($ContentFileName -ne "") {
            [void]$Response.Headers.Add("Content-Disposition", "attachment; filename=$($ContentFileName)")
        }

        # live API data defaults to no-cache
        [void]$Response.Headers.Add("Cache-Control", $(if ($CacheControl) {$CacheControl} else {"no-cache"}))
        if ($LastModified) {
            [void]$Response.Headers.Add("Last-Modified", $LastModified.ToString("R"))
        }

        $Response.ContentType = $ContentType
        $Response.StatusCode  = $StatusCode

        if ($Data -is [string]) {
            $Utf8NoBomEncoding = [System.Text.UTF8Encoding]::new($false)
            $ResponseStream = [System.IO.StreamWriter]::new($Response.OutputStream, $Utf8NoBomEncoding)
        
            try {
                $ResponseStream.Write($Data)
                $ResponseStream.Flush()
            } catch {
            } finally {
                $ResponseStream.Dispose()
            }
        } else {
            $Response.ContentLength64 = $Data.Length
            $Response.OutputStream.Write($Data, 0, $Data.Length)
        }
    } catch {
        if ($Session.Config.LogLevel -ne "Silent") {
            Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Response to $($Path) not sent: $($_.Exception.Message)" -Append -Timestamp
        }
    } finally {
        if ($Response -ne $null) {
            try {
                $Response.Close()
            } catch {
                if ($Session.Config.LogLevel -ne "Silent") {
                    Write-ToFile -FilePath "Logs\errors_$(Get-Date -Format "yyyy-MM-dd").api.txt" -Message "[$ThreadID] Close response to $($Path) failed: $($_.Exception.Message)" -Append -Timestamp
                }
            }
        }
    }

    if ($Global:Error.Count) {
        if ($Session.LogLevel -ne "Silent") {
            $logDate = Get-Date -Format "yyyy-MM-dd"
            foreach ($err in $Global:Error) {
                if ($err.Exception.Message) {
                    Write-ToFile -FilePath "Logs\errors_$logDate.api.txt" -Message "[$ThreadID] Error during $($Path): $($err.Exception.Message)" -Append -Timestamp
                }
            }
        }
        $Global:Error.Clear()
    }

    if ($task -ne $null) {
        $task.Dispose()
    }

    $Data = $null
    $Parameters = $null
    $Utf8NoBomEncoding = $null
    $ResponseStream = $null
    $Response = $null
    $InputStream = $null
    $ContentEncoding = $null
    $Request = $null
    $Context = $null
    $task = $null

    $CacheDate = (Get-Date).AddMinutes(-30).ToUniversalTime()
    foreach ($key in @($APICacheDB.Keys)) {
        if ($APICacheDB.ContainsKey($key) -and $APICacheDB[$key].LastAccess -lt $CacheDate) {
            [void]$APICacheDB.Remove($key)
        }
    }
    $CacheDate = $null
    $key = $null

    if ($GCStopWatch.Elapsed.TotalSeconds -gt 120) {
        $GCRuns++
        if ($GCRuns -ge 10) {
            # compact the large object heap now and then against fragmentation
            [System.Runtime.GCSettings]::LargeObjectHeapCompactionMode = [System.Runtime.GCLargeObjectHeapCompactionMode]::CompactOnce
            $GCRuns = 0
        }
        [System.GC]::Collect()
        $GCStopWatch.Restart()
    }
}

if ($API.Debug) {Stop-Transcript}