using module ..\Modules\Include.psm1

param(
    [String]$Name,
    [PSCustomObject]$Pools,
    [Bool]$InfoOnly
)

if (-not $IsLinux) {return} # AMD build is Linux only
if ($Global:GlobalCPUInfo.Vendor -eq "ARM" -or $Global:GlobalCPUInfo.Features.ARM) {return} # No ARM binaries available
if (-not $Global:DeviceCache.DevicesByTypes.AMD -and -not $InfoOnly) {return} # No AMD present in system

$ManualUri = "https://github.com/ocminer/suprminer/releases"
$Port = "422{0:d2}"
$DevFee = 0.0
$Version = "1.10.1"

$Path = ".\Bin\AMD-Suprminer\suprminer-neptune"
$Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v1.10.1-suprminer/suprminer-1.10.1-linux-amd-x86_64.tar.gz"

# OpenCL build without CUDA: -d takes the OpenCL device index
# Quantus: SuprNova only, the miner rejects the job format of other pools ("unsupported Quantus job algorithm")
$Commands = [PSCustomObject[]]@(
    [PSCustomObject]@{MainAlgorithm = "kryptohash";   Params = "-a qbq";       ExtendInterval = 2; MinMemGb = 3} #KryptoHash/QBQ, 4 GB+ cards
    [PSCustomObject]@{MainAlgorithm = "machinahash";  Params = "-a powm";      ExtendInterval = 2; MinMemGb = 2} #MachinaHash/POWM, GPU lane, about 2 GB free VRAM
    [PSCustomObject]@{MainAlgorithm = "mercahashv2";  Params = "-a mca";       ExtendInterval = 2} #MercaHashV2/MCA
    [PSCustomObject]@{MainAlgorithm = "nebhash";      Params = "-a neb";       ExtendInterval = 3} #NebHash/NEB
    [PSCustomObject]@{MainAlgorithm = "quantus";      Params = "-a quantus";   ExtendInterval = 2; ExcludePoolName = "^(?!.*suprnova)"} #Quantus/QUAN
    [PSCustomObject]@{MainAlgorithm = "tenq";         Params = "-a tenrai";    ExtendInterval = 2; MinMemGb = 4} #TenQ/TRAI, about 4 GB free VRAM
)

# $Name = Get-Item $MyInvocation.MyCommand.Path | Select-Object -ExpandProperty BaseName

Invoke-MinerFamily -Name $Name -Pools $Pools -InfoOnly $InfoOnly -Setup @{
    Vendor = "AMD"
    SuffixMode = "Keys"
    FirstPerCmd = $true
    PerEntryVRAM = $true
    UseExcludePool = $true
    NeedsPlatformId = $true
    DevIdProp = "Type_PlatformId_Index"
    MiningPriority = -1
    Path = $Path; ManualUri = $ManualUri; Port = $Port; DevFee = $DevFee; Version = $Version
    Uri = $Uri
    Commands = $Commands
    MakeArgs = { "-b `$mport -d $($DeviceIDsAll) -o $(if ($Pools.$Algorithm_Norm.SSL) {"stratum+ssl"} else {"stratum+tcp"})://$($Pools.$Algorithm_Norm.Host):$($Pool_Port) -u $($Pools.$Algorithm_Norm.User)$(if ($Pools.$Algorithm_Norm.Pass) {" -p $($Pools.$Algorithm_Norm.Pass)"}) --no-cpu --no-discover $($_.Params)" }
}
