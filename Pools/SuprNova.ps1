using module ..\Modules\Include.psm1

param(
    [String]$Name,
    [PSCustomObject]$Wallets,
    [alias("WorkerName")]
    [String]$Worker, 
    [TimeSpan]$StatSpan,
    [String]$DataWindow = "estimate_current",
    [Bool]$InfoOnly = $false,
    [Bool]$AllowZero = $false,
    [String]$StatAverage = "Minute_10",
    [String]$StatAverageStable = "Week"
)

# $Name = Get-Item $MyInvocation.MyCommand.Path | Select-Object -ExpandProperty BaseName

$Pool_Fee_Percent = 1.0

$Pool_Request = [PSCustomObject]@{}

try {
    $Pool_Request = Invoke-RestMethodAsync "https://www.suprnova.cc/api.php" -tag $Name -cycletime 120 -delay 750 -timeout 30
}
catch {
    Write-Log -Level Warn "Pool API ($Name) has failed. "
    return
}

if ($Pool_Request.status -ne "ok") {
    Write-Log -Level Warn "Pool API ($Name) returned nothing. "
    return
}


$Pools_Region_Stratums = @{
    "us-east" = "stratum-us"
    "asia"    = "stratum-apac"
}

[hashtable]$Pool_RegionsTable = @{}

$Pool_Regions = @("eu","us-west","us-east","asia")
$Pool_Regions | Foreach-Object {$Pool_RegionsTable.$_ = Get-Region $_}

# A coin with several mining lanes has one row per lane: algo overrides the algorithm of
# the coin, hashrate names the poolStats field that holds the hashrate of that lane.
$Pools_Data = @(
    [PSCustomObject]@{symbol = "BC3"    ; port = @(7701,7704)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "BLOZ"   ; port = @(7304)                                        ; regions = @("eu")}
    [PSCustomObject]@{symbol = "C64"    ; port = @(6464,6469)                                   ; regions = @("eu","us-east","asia")}
    [PSCustomObject]@{symbol = "DCR"    ; port = @(9332,9336)                                   ; regions = @("eu","us-east","asia")}
    [PSCustomObject]@{symbol = "DGB";   ; port = @(8531)                                        ; regions = @("eu")}
    [PSCustomObject]@{symbol = "FAIR"   ; port = @(3833,3834)                                   ; regions = @("eu","asia")}
	[PSCustomObject]@{symbol = "GAP"    ; port = @(2433)                                        ; regions = @("eu")}
	[PSCustomObject]@{symbol = "GRS"    ; port = @(5544)                                        ; regions = @("eu","us-east")}
    [PSCustomObject]@{symbol = "JUNO"   ; port = @(8383)                                        ; regions = @("eu","us-east")}
    [PSCustomObject]@{symbol = "KRX"    ; port = @([PSCustomObject]@{CPU=@(4401);GPU=@(4404)})  ; regions = @("eu","us-east")}
    [PSCustomObject]@{symbol = "LPEPE"  ; port = @(3633,3634)                                   ; regions = @("eu","asia")}
    [PSCustomObject]@{symbol = "MCA"    ; port = @([PSCustomObject]@{CPU=@(8493);GPU=@(8494)},[PSCustomObject]@{CPU=@(8495);GPU=@(8495)}) ; regions = @("eu")}
    [PSCustomObject]@{symbol = "NEB"    ; port = @(7801,7804)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "NOID"   ; port = @(3337)                                        ; regions = @("eu","us-east")}
    [PSCustomObject]@{symbol = "NPT"    ; port = @(6453,6456)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "POWM"   ; port = @(7712,7714)                                   ; regions = @("eu"); algo = "MachinaHash"}
    [PSCustomObject]@{symbol = "POWM"   ; port = @(7711,7714)                                   ; regions = @("eu"); algo = "RandomMachina"; hashrate = "poolHashrateC"}
    [PSCustomObject]@{symbol = "PXC"    ; port = @(2026,2027)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "QBQ"    ; port = @(8984,8986)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "QTC"    ; port = @(5555,5557)                                   ; regions = @("eu","us-east","asia")}
    [PSCustomObject]@{symbol = "QUAN"   ; port = @(7072,7074)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "PRL"    ; port = @(3373,3374)                                   ; regions = @("eu","us-east","asia")}
    [PSCustomObject]@{symbol = "PROX"   ; port = @(3355)                                        ; regions = @("eu","asia")}
	[PSCustomObject]@{symbol = "RIC"    ; port = @(5000)                                        ; regions = @("eu")}
    [PSCustomObject]@{symbol = "RTM"    ; port = @(6273)                                        ; regions = @("eu")}
    [PSCustomObject]@{symbol = "RVN"    ; port = @(8888,8889)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "SVY"    ; port = @(8484,8485)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "TAPE"   ; port = @(3351)                                        ; regions = @("eu")}
    [PSCustomObject]@{symbol = "TCSH"   ; port = @([PSCustomObject]@{CPU=@(8583);GPU=@(8584)},[PSCustomObject]@{CPU=@(8586);GPU=@(8586)}) ; regions = @("eu")}
    [PSCustomObject]@{symbol = "TRAI"   ; port = @(8684,8686)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "TSC"    ; port = @(3309)                                        ; regions = @("eu")}
    [PSCustomObject]@{symbol = "VELA"   ; port = @(7601,7604)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "VTC"    ; port = @(1777,1780)                                   ; regions = @("eu")}
    [PSCustomObject]@{symbol = "XEL"    ; port = @(3333)                                        ; regions = @("eu","us-east","asia")}
    [PSCustomObject]@{symbol = "XNT"    ; port = @(6471,6476)                                   ; regions = @("eu")}
	[PSCustomObject]@{symbol = "ZEC"    ; port = @(3732)                                        ; regions = @("eu")}
    [PSCustomObject]@{symbol = "XMR"    ; port = @(6665,6666)                                   ; regions = @("eu","us-east")}
    [PSCustomObject]@{symbol = "ZMR"    ; port = @(8394)                                        ; regions = @("eu")}
)

# The api reports Qubitcoin and Quantus both with symbol QTC, so the symbol alone
# cannot identify the coin. Translate the unique pool id into our own symbol.
[hashtable]$Pools_Xlat = @{
    "quantus" = "QUAN"
}

$Pool_Request.pools | Where-Object {-not $_.coming_soon} | ForEach-Object {
    $Pool_Symbol = if ($_.id -and $Pools_Xlat[$_.id]) {$Pools_Xlat[$_.id]} else {$_.coin.symbol}

    if (-not $Wallets."$($Pool_Symbol)" -and -not $InfoOnly) {return}

    $Pool_Fee  = if ($_.mining.pool_fee_percent -eq $null) {$Pool_Fee_Percent} else {[double]$_.mining.pool_fee_percent}

    if (-not ($Pool_Coin = Get-Coin $Pool_Symbol -Algorithm $_.coin.algorithm)) {
        Write-Log -Level Warn "Pool $($Name): missing coin $($Pool_Symbol) in db"
        return
    }

    $Pool_Currency = $Pool_Coin.Symbol
    $Pool_Algorithm_Norm = $Pool_Coin.Algo

    if (-not ($Pool_DataRows = @($Pools_Data | Where-Object {$_.symbol -eq $Pool_Currency}))) {
        Write-Log -Level Warn "Pool $($Name): missing coindata $($Pool_Currency)"
        return
    }

    $Pool_EthProxy = if ($Pool_Algorithm_Norm -match $Global:RegexAlgoHasEthproxy) {"ethproxy"} elseif ($Pool_Algorithm_Norm -match $Global:RegexAlgoIsProgPow) {"stratum"} else {$null}

    $Pool_Hashrate = $_.stats.hashrate.pool
    $Pool_Workers  = $_.stats.workers
    $Pool_TSL      = $null
    $Pool_SubRequest = $null

    if (-not $InfoOnly -and $_.urls.api) {
        try {
            $Pool_SubRequest = Invoke-RestMethodAsync "$($_.urls.api)" -tag $Name -cycletime 120 -delay 250 -timeout 30
            $lbf = $Pool_SubRequest.pool.lastBlockFound.foundAt
            if ($lbf -ne $null) {
                $Pool_TSL = [int]((Get-UnixTimestamp) - [int]$lbf)
            }
        }
        catch {
            Write-Log -Level Info "Pool API ($Name) has failed for pool $($_.id). "
        }
    }

    foreach ($Pool_Data in $Pool_DataRows) {
        $Pool_Data_Algorithm = if ($Pool_Data.algo) {$Pool_Data.algo} else {$Pool_Algorithm_Norm}
        $Pool_Data_Hashrate  = if ($Pool_Data.hashrate) {$Pool_SubRequest.pool.poolStats."$($Pool_Data.hashrate)"} else {$Pool_Hashrate}

        foreach ($Pool_Region in $Pool_Data.regions) {
            $Pool_Stratum = "$(if ($Pools_Region_Stratums[$Pool_Region]) {$Pools_Region_Stratums[$Pool_Region]} else {$_.id}).suprnova.cc"
            $Pool_SSL = $false
            foreach ($Port in @($Pool_Data.port | Select-Object)) {
                [PSCustomObject]@{
                    Algorithm     = $Pool_Data_Algorithm
                    Algorithm0    = $Pool_Data_Algorithm
                    CoinName      = $Pool_Coin.Name
                    CoinSymbol    = $Pool_Currency 
                    Currency      = $Pool_Currency
                    Price         = 0
                    StablePrice   = 0
                    MarginOfError = 0
                    Protocol      = if ($Pool_SSL) {"ssl"} else {"stratum+tcp"}
                    Host          = $Pool_Stratum
                    Port          = if ($Port.CPU) {$Port.CPU} else {$Port}
                    Ports         = if ($Port.CPU) {$Port} else {$null}
                    User          = "$($Wallets.$Pool_Currency).{workername:$Worker}"
                    Pass          = "x"
                    Region        = $Pool_RegionsTable[$Pool_Region]
                    SSL           = $Pool_SSL
                    Updated       = (Get-Date).ToUniversalTime()
                    PoolFee       = $Pool_Fee
                    Workers       = $Pool_Workers
                    Hashrate      = $Pool_Data_Hashrate
                    DataWindow    = $DataWindow
                    TSL           = $Pool_TSL
                    WTM           = $true
                    EthMode       = $Pool_EthProxy
                    Name          = $Name
                    Penalty       = 0
                    PenaltyFactor = 1
                    Disabled      = $false
                    HasMinerExclusions = $false
                    Price_0       = 0.0
                    Price_Bias    = 0.0
                    Price_Unbias  = 0.0
                    Wallet        = $Wallets.$Pool_Currency
                    Worker        = "{workername:$Worker}"
                    Email         = $Email
                }
                $Pool_SSL = $true
            }
        }
    }
}
