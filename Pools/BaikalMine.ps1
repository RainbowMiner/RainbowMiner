using module ..\Modules\Include.psm1

param(
    [String]$Name,
    [PSCustomObject]$Wallets,
    [PSCustomObject]$Params,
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

$Pool_Type = "pplns"
$Pool_Fee  = 0.5

[hashtable]$Pool_RegionsTable = @{}
@("Netherlands","France","Moscow") | Foreach-Object {$Pool_RegionsTable.$_ = Get-Region $_}

$Pool_Request = [PSCustomObject]@{}

try {
    $Pool_Request = Invoke-RestMethodAsync "https://baikalmine.com/api/Pool/GetEntities" -tag "BaikalMine" -body '{"props":["_id","api","active","maintenance","type._id","type.name","type.identifier","coin.symbol","coin.name","coin.identifier","ports"]}' -cycletime 3600 -retry 5 -retrywait 250
}
catch {
    Write-Log -Level Warn "Pool API ($Name) has failed. "
    return
}

if (-not $Pool_Request.entities) {
    Write-Log -Level Warn "Pool API ($Name) returned nothing. "
    return
}

[hashtable]$PoolCoins = @{}
foreach($d in $Pool_Request.entities) {
    $PoolCoins[$d.coin.symbol] = $d.coin.symbol
}
if ($PoolCoins.ContainsKey("PEARL")) {
    $PoolCoins["PEARL"] = "PRL"
}

# A coin with several mining lanes on one port has one row per lane: algo names the
# algorithm of the lane, lane the key of the per-lane fields in the pool stats.
[hashtable]$Pool_Lanes = @{
    "POWM" = @([PSCustomObject]@{algo = "MachinaHash"; lane = "gpu"},[PSCustomObject]@{algo = "RandomMachina"; lane = "cpu"})
}

$Pool_Request.entities | Where-Object {$_.type.identifier -eq $Pool_Type -and $_.active -and -not $_.maintenance -and ($Wallets."$($PoolCoins[$_.coin.symbol])" -or $InfoOnly)} | ForEach-Object {
    $Pool_Currency = $PoolCoins[$_.coin.symbol]

    $Pool_MultiAlgo = if ($Pool_Currency -eq "KRGN") {if ($_.coin.algorithm) {$_.coin.algorithm} else {"KawPow"}} else {$null}

    $Pool_LaneRows = if ($Pool_Lanes.ContainsKey($Pool_Currency)) {$Pool_Lanes[$Pool_Currency]} else {@([PSCustomObject]@{algo = $Pool_MultiAlgo; lane = $null})}

    $PoolInfo_Request = $null

    foreach($Pool_LaneRow in $Pool_LaneRows) {
        $Pool_Lane = $Pool_LaneRow.lane

        if ($Pool_Coin = Get-Coin $Pool_Currency -Algorithm $Pool_LaneRow.algo) {
            $Pool_Algorithm_Norm = $Pool_Coin.Algo
        } else {
            Write-Log -Level Warn "Pool $($Name): missing coin $($Pool_Currency) in db"
            continue
        }

        $Pool_EthProxy = if ($Pool_Algorithm_Norm -match $Global:RegexAlgoHasEthproxy) {"qtminer"} elseif ($Pool_Algorithm_Norm -match $Global:RegexAlgoIsProgPow) {"stratum"} else {$null}

        if ($PoolInfo_Request -eq $null) {
            try {
                $PoolInfo_Request   = Invoke-RestMethodAsync "https://baikalmine.com/api/Engines/GetPoolStats"  -tag $Name -body "{`"type`":`"$Pool_Type`",`"coin`":`"$($_.coin.identifier)`"}" -cycletime 120 -delay 250
            }
            catch {
                Write-Log -Level Warn "Pool $($Name): Info API for $($Pool_Currency) has failed. "
                break
            }
        }

        if (-not $PoolInfo_Request.entity) {
            Write-Log -Level Warn "Pool $($Name): Info API for $($Pool_Currency) has failed. "
            break
        }

        $Pool_Hashrate = $null
        $Pool_Workers  = $null
        $Pool_TSL      = $null
        $Pool_BLK      = $null

        if (-not $InfoOnly) {
            $Pool_Workers  = $PoolInfo_Request.entity.miners
            if ($Pool_Lane) {
                # the block time covers all lanes together, the lanes are assumed to share the blocks evenly
                $Pool_Hashrate    = $PoolInfo_Request.entity.hashrate.poolByLane.$Pool_Lane
                $Pool_NetHashrate = $PoolInfo_Request.entity.hashrate.networkByLane.$Pool_Lane
                $Pool_LastBlock   = $PoolInfo_Request.entity.roundsByLane.$Pool_Lane.lastBlockFound
                $Pool_BlockTime   = $PoolInfo_Request.entity.blocktime * $Pool_LaneRows.Count
                $Pool_StatName    = "$($Name)_$($Pool_Algorithm_Norm)_$($Pool_Currency)_Profit"
            } else {
                $Pool_Hashrate    = $PoolInfo_Request.entity.hashrate.pool
                $Pool_NetHashrate = $PoolInfo_Request.entity.hashrate.network
                $Pool_LastBlock   = $PoolInfo_Request.entity.lastBlock
                $Pool_BlockTime   = $PoolInfo_Request.entity.blocktime
                $Pool_StatName    = "$($Name)_$($Pool_Currency)_Profit"
            }
            $Pool_TSL      = if ($Pool_LastBlock) {(Get-UnixTimestamp) - $Pool_LastBlock} else {$null}
            $Pool_BLK      = if ($Pool_BlockTime -and $Pool_NetHashrate) {86400/$Pool_BlockTime*$Pool_Hashrate/$Pool_NetHashrate} else {0}

            $Stat = Set-Stat -Name $Pool_StatName -Value 0 -Duration $StatSpan -ChangeDetection $false -HashRate $Pool_Hashrate -BlockRate $Pool_BLK -Quiet
            if (-not $Stat.HashRate_Live -and -not $AllowZero) {continue}
        }

        foreach($Pool_Info in @($_.ports | Where-Object {-not $_.asic})) {
            $Pool_Region = $Pool_RegionsTable.Keys | Where-Object {$Pool_Info.location -match $_} | Select-Object -First 1
            if (-not $Pool_Region) {$Pool_Region = "Moscow"}
            [PSCustomObject]@{
                Algorithm     = $Pool_Algorithm_Norm
                Algorithm0    = $Pool_Algorithm_Norm
                CoinName      = $Pool_Coin.Name
                CoinSymbol    = $Pool_Currency
                Currency      = $Pool_Currency
                Price         = 0
                StablePrice   = 0
                MarginOfError = 0
                Protocol      = "stratum+$(if ($Pool_Info.ssl) {"ssl"} else {"tcp"})"
                Host          = $Pool_Info.ip
                Port          = $Pool_Info.port
                User          = "$($Wallets.$Pool_Currency).{workername:$Worker}"
                Pass          = "x"
                Region        = $Pool_RegionsTable.$Pool_Region
                SSL           = $Pool_Info.ssl
                Updated       = (Get-Date).ToUniversalTime()
                PoolFee       = $Pool_Fee
                Workers       = $Pool_Workers
                Hashrate      = $Stat.HashRate_Live
                TSL           = $Pool_TSL
                BLK           = $Stat.BlockRate_Average
                WTM           = $true
                Mallob        = if ($Pool_Info.additionally -match "(http.+?)$") {$Matches[1]} else {$null}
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
        }
    }
}
