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

$Pools_Data = @(
    [PSCustomObject]@{symbol = "XCB";   port = 3118; fee = 0.9; rpc = "corecoin";   user = "{wallet}{=diff}.{worker}"; pass="x"}
    [PSCustomObject]@{symbol = "CSD";   port = 8760; fee = 0.9; rpc = "csd";        user = "{wallet}.{worker}";        pass="x"}
    [PSCustomObject]@{symbol = "MDS";   port = 8960; fee = 1.0; rpc = "midstate";   user = "{wallet}.{worker}";        pass="x"}
    [PSCustomObject]@{symbol = "NEB";   port = 3370; fee = 1.0; rpc = "neb";        user = "{wallet}{=diff}.{worker}"; pass="x"}
    [PSCustomObject]@{symbol = "NOID";  port = 3338; fee = 1.0; rpc = "noid";       user = "{wallet}.{worker}";        pass="x"}
    [PSCustomObject]@{symbol = "PRL";   port = 3360; fee = 0.9; rpc = "pearl";      user = "{wallet}";                 pass="x"}
    [PSCustomObject]@{symbol = "PROX";  port = 9701; fee = 1.0; rpc = "proxima";    user = "{wallet}.{worker}";        pass="x"}
    [PSCustomObject]@{symbol = "QTC";   port = 8610; fee = 0.9; rpc = "qtc";        user = "{wallet}{=diff}.{worker}"; pass="x"}
    [PSCustomObject]@{symbol = "QUAN";  port = 5660; fee = 1.0; rpc = "quantus";    user = "{wallet}.{worker}";        pass="x"}
    [PSCustomObject]@{symbol = "XTM";   port = 3110; fee = 0.9; rpc = "taric29";    user = "{wallet}{=diff}.{worker}"; pass="x"; algorithm = "Cuckaroo29"}
    [PSCustomObject]@{symbol = "XTM";   port = 9118; fee = 0.9; rpc = "tarirx";     user = "{wallet}{=diff}.{worker}"; pass="x"; algorithm = "RandomX"}
    [PSCustomObject]@{symbol = "XTM";   port = 6118; fee = 0.9; rpc = "tari";       user = "{wallet}{=diff}.{worker}"; pass="x"; algorithm = "SHA3x"}
    [PSCustomObject]@{symbol = "ZANO";  port = 8877; fee = 0.9; rpc = "zano";       user = "{wallet}.{worker}";        pass="x{diff}"}

    #[PSCustomObject]@{symbol = "ALP";   port = 4260; fee = 0.9; rpc = "alp";        user = "{wallet}.{worker}";        pass="x"}
    #[PSCustomObject]@{symbol = "ALPHA"; port = 2100; fee = 0.9; rpc = "unicity";    user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "BTXCHAIN"; port = 8665; fee = 0.9; rpc = "btx";     user = "{wallet}";                 pass="x"}
    #[PSCustomObject]@{symbol = "CRB";   port = 8560; fee = 0.9; rpc = "cereblix";   user = "{wallet}.{worker}";        pass="LP01"}
    #[PSCustomObject]@{symbol = "CLC";   port = 5118; fee = 0.9; rpc = "clc";        user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "EXFER"; port = 3335; fee = 0.9; rpc = "exfer";      user = "{wallet}.{worker}";        pass="LP01"}
    #[PSCustomObject]@{symbol = "FAIR";  port = 4138; fee = 0.9; rpc = "fair";       user = "{wallet}.{worker}";        pass="x"}
    #[PSCustomObject]@{symbol = "LAX";   port = 2200; fee = 0.9; rpc = "parallax";   user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "LBRT";  port = 4118; fee = 0.9; rpc = "liberty";    user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "MCM";   port = 3338; fee = 0.9; rpc = "mochimo";    user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "NIR";   port = 3377; fee = 0.9; rpc = "nirmata";    user = "{wallet}.{worker}{.diff}"; pass="x"}
    #[PSCustomObject]@{symbol = "OGG";   port = 8360; fee = 0.9; rpc = "ogg";        user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "QUAI";  port = 3333; fee = 0.9; rpc = "quai";       user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "SNAP";  port = 5110; fee = 0.9; rpc = "snap";       user = "{wallet}.{worker}";        pass="x"}
    #[PSCustomObject]@{symbol = "R5";    port = 2118; fee = 0.9; rpc = "r5";         user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "TSC";   port = 4160; fee = 3.0; rpc = "tensorcash"; user = "{wallet}.{worker}";        pass="x"}
    #[PSCustomObject]@{symbol = "XCC";   port = 4481; fee = 0.9; rpc = "cyberchain"; user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "XE";    port = 3381; fee = 0.9; rpc = "xechain";    user = "{wallet}{=diff}.{worker}"; pass="x"}
    #[PSCustomObject]@{symbol = "XEL";   port = 2666; fee = 0.9; rpc = "xelis";      user = "{wallet}{=diff}.{worker}"; pass="x"}
)

$Pools_Data | Where-Object {$Wallets."$($_.symbol)" -or $InfoOnly} | ForEach-Object {
    $Pool_Coin          = Get-Coin $_.symbol -Algorithm $_.algorithm
    $Pool_Currency      = $_.symbol
    $Pool_Fee           = $_.fee
    $Pool_RpcPath       = $_.rpc
    $Pool_Divisor       = if ($_.divisor) {$_.divisor} else {1}

    if (-not $Pool_Coin.Algo) {
         Write-Log -Level Warn "$($Name): $($_.symbol) not found in CoinsDB"
         return   
    }

    $Pool_Algorithm_Norm = $Pool_Coin.Algo

    $Pool_EthProxy = if ($Pool_Algorithm_Norm -match $Global:RegexAlgoHasEthproxy) {"ethproxy"} elseif ($Pool_Algorithm_Norm -match $Global:RegexAlgoIsProgPow) {"stratum"} else {$null}

    $Pool_Request = [PSCustomObject]@{}

    try {
        $Pool_Request = Invoke-RestMethodAsync "https://$($Pool_RpcPath).luckypool.io/api/stats" -tag $Name -timeout 15 -cycletime 120 -fixbigint
    }
    catch {
        Write-Log -Level Warn "Pool API ($Name) for $Pool_Currency has failed. "
        $ok = $false
    }

    if ($Pool_Request.config.stratum -and -not $InfoOnly) {
        $Pool_Fee = $Pool_Request.config.fee

        $timestamp  = Get-UnixTimestamp

        # a coin listed with several algorithms (XTM) gets one profit stat per algorithm
        $Pool_StatFn = "$($Name)_$($Pool_Currency)$(if ($_.algorithm) {"_$($Pool_Algorithm_Norm)"})_Profit"
        $Pool_Reward = "Live"

        $networkHashrate = [decimal]$Pool_Request.network.hashrate
        $blockTime       = [decimal]$Pool_Request.network.blockTime
        $reward          = [decimal]$Pool_Request.network.reward
        $coinUnits       = if ($Pool_Request.config.coinUnits) {[decimal]$Pool_Request.config.coinUnits} else {1}

        if ($networkHashrate -and $blockTime -and $reward) {
            $amountLive   = 86400 / $blockTime * $reward / $networkHashrate / $coinUnits

            # price in satoshi per coin like Get-PoolDataFromRequest, Set-Stat below divides by 1e8 for both paths
            $lastSatPrice = if ($Global:Rates.$Pool_Currency) {
                1 / $Global:Rates.$Pool_Currency * 1e8
            } elseif ($Pool_Request.markets.btc -and $Pool_Request.markets.price) {
                1e8 * [decimal]$Pool_Request.markets.price / [decimal]$Pool_Request.markets.btc
            } else {0}

            $rewardLive = $amountLive * $lastSatPrice

            $Pool_Data = [PSCustomObject]@{
                Live    = @{reward = $rewardLive; hashrate = $Pool_Request.pool.hashrate}
                Day     = @{reward = $rewardLive; hashrate = $Pool_Request.pool.hashrate}
                Workers = if ($Pool_Request.pool.workers) {$Pool_Request.pool.workers} else {$Pool_Request.pool.miners}
                BLK     = 0
                TSL     = 0
            }

            $blocks = $Pool_Request.pool.blocks | Where-Object {$_ -match '^.*?\:(\d+?)\:'} | ForEach-Object {$Matches[1]} | Sort-Object -Descending
            $blocks_measure = $blocks | Where-Object {$_ -gt ($timestamp - 86400)} | Measure-Object -Minimum -Maximum
            $Pool_Data.BLK = [int]$($(if ($blocks_measure.Count -gt 1 -and ($blocks_measure.Maximum - $blocks_measure.Minimum)) {86400/($blocks_measure.Maximum - $blocks_measure.Minimum)} else {1})*$blocks_measure.Count)
            $Pool_Data.TSL = if ($blocks.Count) {$timestamp - $blocks[0]}

        } else {
            $Pool_Data = Get-PoolDataFromRequest $Pool_Request -Currency $Pool_Currency -Divisor $Pool_Divisor -Timestamp $timestamp -addBlockData
        }

        $Pool_WTM = -not $Pool_Data.$Pool_Reward.reward

        $Stat = Set-Stat -Name $Pool_StatFn -Value ($Pool_Data.$Pool_Reward.reward/1e8) -Duration $StatSpan -HashRate $Pool_Data.$Pool_Reward.hashrate -BlockRate $Pool_Data.BLK -ChangeDetection $false -Quiet
        if (-not $Stat.HashRate_Live -and -not $AllowZero) {return}
    }
    
    if ($Pool_Request.config.stratum -or $InfoOnly) {
        $Pool_User = $_.user -replace "{wallet}","$($Wallets.$Pool_Currency)" -replace "{worker}","{workername:$Worker}" -replace "{=diff}","{diff:=`$difficulty}" -replace "{\.diff}","{diff:.`$difficulty}"
        $Pool_Pass = $_.pass -replace "{diff}","{diff:,`$difficulty}"
        $Port_Check = @{"tcp"=$false;"ssl"=$false}
        foreach ($Pool_Port in $Pool_Request.config.ports) {
            # a port may serve plain TCP and TLS at once, emit both so the SSL preference can choose
            $Protocols = @(if ($Pool_Port.tcp -or -not $Pool_Port.tls) {"tcp"}; if ($Pool_Port.tls) {"ssl"})
            foreach ($Proto in $Protocols) {
                if ($Port_Check[$Proto]) {
                    continue
                }

                $Port_Check[$Proto] = $true

                foreach ($Pool_Stratum in $Pool_Request.config.stratum) {
                    [PSCustomObject]@{
                        Algorithm     = $Pool_Algorithm_Norm
                        Algorithm0    = $Pool_Algorithm_Norm
                        CoinName      = $Pool_Coin.Name
                        CoinSymbol    = $Pool_Currency
                        Currency      = $Pool_Currency
                        Price         = $Stat.$StatAverage #instead of .Live
                        StablePrice   = $Stat.$StatAverageStable
                        MarginOfError = $Stat.Week_Fluctuation
                        Protocol      = "stratum+$($Proto)"
                        Host          = "$(if ($Pool_Stratum.server) {$Pool_Stratum.server} else {$Pool_Stratum})"
                        Port          = $Pool_Port.port
                        User          = $Pool_User
                        Pass          = $Pool_Pass
                        Region        = Get-Region "$(if ($Pool_Stratum.flag) {$Pool_Stratum.flag} else {"eu"})"
                        SSL           = ($Proto -eq "ssl")
                        SSLSelfSigned = ($Proto -eq "ssl")
                        Updated       = $Stat.Updated
                        PoolFee       = $Pool_Fee
                        Workers       = $Pool_Data.Workers
                        Hashrate      = $Stat.HashRate_Live
                        TSL           = $Pool_Data.TSL
                        BLK           = $Stat.BlockRate_Average
                        WTM           = $Pool_WTM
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
    }
}
