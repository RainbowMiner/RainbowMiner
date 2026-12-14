using module ..\Modules\Include.psm1

param(
    [String]$Name,
    [PSCustomObject]$Wallets,
    [PSCustomObject]$Params,
    [alias("WorkerName")]
    [String]$Worker,
    [TimeSpan]$StatSpan,
    [String]$DataWindow = "avg",
    [Bool]$InfoOnly = $false,
    [Bool]$AllowZero = $false,
    [String]$StatAverage = "Minute_10",
    [String]$StatAverageStable = "Week"
)

$Pool_Currency = "XMR"

if (-not $Wallets.$Pool_Currency -and -not $InfoOnly) {return}

$Pool_Request = [PSCustomObject]@{}

try {
    $Pool_Request = Invoke-RestMethodAsync "https://pool.mach.engineering/api/stats" -tag $Name -cycletime 120
}
catch {
}

if (-not $Pool_Request.pool) {
    Write-Log -Level Warn "Pool API ($Name) has failed. "
    return
}

$Timestamp = Get-UnixTimestamp
$Timestamp24h = $Timestamp - 86400

$Pool_Coin = Get-Coin $Pool_Currency
$Pool_Port = 3333
$Pool_Algorithm_Norm = $Pool_Coin.Algo
$Pool_PoolFee = if ($null -ne $Pool_Request.config.fee) {[double]$Pool_Request.config.fee} else {0.0}
$Pool_User = $Wallets.$Pool_Currency

$Pool_BlockTimes = @($Pool_Request.pool.blocks | ForEach-Object {if ($_.ts) {[int64]$_.ts} elseif ($_.timestamp) {[int64]$_.timestamp}} | Where-Object {$_ -ge $Timestamp24h})
$Pool_BLK = if ($Pool_BlockTimes.Count -gt 1) {
    $Span = ($Pool_BlockTimes | Measure-Object -Maximum -Minimum)
    if ($Span.Maximum -gt $Span.Minimum) {[int](86400 / ($Span.Maximum - $Span.Minimum) * $Pool_BlockTimes.Count)} else {$null}
} else {
    $null
}
$Pool_TSL = if ($Pool_Request.pool.stats.lastBlockFound -and [int64]$Pool_Request.pool.stats.lastBlockFound -gt 0) {$Timestamp - [int64]($Pool_Request.pool.stats.lastBlockFound)} else {$null}

if (-not $InfoOnly) {
    $Stat = if ($null -ne $Pool_BLK) {
        Set-Stat -Name "$($Name)_XMR_Profit" -Value 0 -Duration $StatSpan -ChangeDetection $false -HashRate $Pool_Request.pool.hashrate -BlockRate $Pool_BLK -Quiet
    } else {
        Set-Stat -Name "$($Name)_XMR_Profit" -Value 0 -Duration $StatSpan -ChangeDetection $false -HashRate $Pool_Request.pool.hashrate -Quiet
    }
    if (-not $Stat.HashRate_Live -and -not $AllowZero) {return}
}

[PSCustomObject]@{
    Algorithm     = $Pool_Algorithm_Norm
    Algorithm0    = $Pool_Algorithm_Norm
    CoinName      = $Pool_Coin.Name
    CoinSymbol    = $Pool_Currency
    Currency      = $Pool_Currency
    Price         = $Stat.$StatAverage
    StablePrice   = $Stat.$StatAverageStable
    MarginOfError = $Stat.Week_Fluctuation
    Protocol      = "stratum+tcp"
    Host          = "mine.mach.engineering"
    Port          = $Pool_Port
    User          = "$($Pool_User){diff:+`$difficulty}"
    Pass          = "{workername:$Worker}"
    Region        = Get-Region "eu"
    SSL           = $false
    Updated       = $Stat.Updated
    PoolFee       = $Pool_PoolFee
    DataWindow    = $DataWindow
    Workers       = $Pool_Request.pool.miners
    Hashrate      = $Stat.HashRate_Live
    BLK           = if ($null -ne $Pool_BLK) {$Stat.BlockRate_Average} else {$null}
    TSL           = $Pool_TSL
    WTM           = $true
    ErrorRatio    = $Stat.ErrorRatio
    EthMode       = "stratum"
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
