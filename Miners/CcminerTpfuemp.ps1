using module ..\Modules\Include.psm1

param(
    [String]$Name,
    [PSCustomObject]$Pools,
    [Bool]$InfoOnly
)

if (-not $IsWindows -and -not $IsLinux) {return}
if ($IsLinux -and ($Global:GlobalCPUInfo.Vendor -eq "ARM" -or $Global:GlobalCPUInfo.Features.ARM)) {return} # No ARM binaries available
if (-not $Global:DeviceCache.DevicesByTypes.NVIDIA -and -not $InfoOnly) {return} # No NVIDIA present in system

$ManualUri = "https://github.com/tpfuemp/ccminer-tpfuemp/releases"
$Port = "147{0:d2}"
$DevFee = 0.0
$Cuda = "11.8"
$Version = "2026.12.1"

if ($IsLinux) {
    $Path = ".\Bin\NVIDIA-CcminerTpfuemp\ccminer"
    $Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v2026.12.1-ccminertpfuemp/ccminer-tpfuemp-2026.12.1-linux-x64.tar.gz"
} else {
    $Path = ".\Bin\NVIDIA-CcminerTpfuemp\ccminer.exe"
    $Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v2026.12.1-ccminertpfuemp/ccminer-tpfuemp-2026.12.1-windows-x64.zip"
}

$Commands = [PSCustomObject[]]@(
    [PSCustomObject]@{MainAlgorithm = "allium"; Params = "-a allium"; ExtendInterval = 2} #Allium/GRLC
    [PSCustomObject]@{MainAlgorithm = "argon2d1000"; Params = "-a argon2d1000"; ExtendInterval = 2} #Argon2D1000/0DYNC
    [PSCustomObject]@{MainAlgorithm = "argon2d16000"; Params = "-a argon2d16000"; ExtendInterval = 2} #Argon2d16000/ADOT
    [PSCustomObject]@{MainAlgorithm = "balloon"; Params = "-a balloon"; ExtendInterval = 2} #Balloon/DEFT
    [PSCustomObject]@{MainAlgorithm = "bc3hash"; Params = "-a bc3hash"; ExtendInterval = 2} #BC3Hash/BC3
    [PSCustomObject]@{MainAlgorithm = "blake2s"; Params = "-a blake2s"; ExtendInterval = 2} #Blake2s/KDA
    [PSCustomObject]@{MainAlgorithm = "blake3decred"; Params = "-a decred"; ExtendInterval = 2} #Blake3Decred/DCR
    [PSCustomObject]@{MainAlgorithm = "curvehash"; Params = "-a curvehash"; ExtendInterval = 2} #CurveHash/CURVE
    [PSCustomObject]@{MainAlgorithm = "evohash"; Params = "-a evohash"; ExtendInterval = 2} #Evohash/EVOAI
    [PSCustomObject]@{MainAlgorithm = "flex"; Params = "-a flex"; ExtendInterval = 3; FaultTolerance = 8} #Flex/KCN
    [PSCustomObject]@{MainAlgorithm = "homescrypt"; Params = "-a homescrypt"; ExtendInterval = 2} #HomeScrypt/LMT
    [PSCustomObject]@{MainAlgorithm = "hoohash"; Params = "-a hoosat"; ExtendInterval = 2} #Hoohash/HTN
    [PSCustomObject]@{MainAlgorithm = "hoohashpepew"; Params = "-a hoohash"; ExtendInterval = 2} #HoohashPepeW/PEPEW
    [PSCustomObject]@{MainAlgorithm = "lyra2v2"; Params = "-a lyra2v2"; ExtendInterval = 2} #Lyra2RE2/ABS
    [PSCustomObject]@{MainAlgorithm = "lyra2z330"; Params = "-a lyra2z330"; ExtendInterval = 2} #Lyra2z330/GXX
    [PSCustomObject]@{MainAlgorithm = "mike"; Params = "-a mike"; ExtendInterval = 3; FaultTolerance = 8} #Mike/VKAX
    [PSCustomObject]@{MainAlgorithm = "minotaurx"; Params = "-a minotaurx"; ExtendInterval = 2} #MinotaurX/AVN
    [PSCustomObject]@{MainAlgorithm = "nebhash"; Params = "-a nebhash"; ExtendInterval = 3; ExcludePoolName = "SuprNova|HeroMiners"} #NebHash/NEB (neb-pool/1 stratum only, SuprNova and HeroMiners answer in classic stratum form)
    [PSCustomObject]@{MainAlgorithm = "neoscryptxaya"; Params = "-a neoscrypt-xaya"; ExtendInterval = 2} #NeoScryptXaya/CHI
    [PSCustomObject]@{MainAlgorithm = "odocrypt"; Params = "-a odocrypt"; ExtendInterval = 2} #Odocrypt/DGB
    [PSCustomObject]@{MainAlgorithm = "pearlhash"; Params = "-a pearlhash"; ExtendInterval = 2; ExcludePoolName = "^Pearlhash"} #PearlHash/PRL
    [PSCustomObject]@{MainAlgorithm = "power2b"; Params = "-a power2b"; ExtendInterval = 2} #Yespower2b/MBC
    [PSCustomObject]@{MainAlgorithm = "progpowz"; MinMemGb = 3; Params = "-a progpowz"; ExtendInterval = 2} #ProgPowZ/ZANO (EthProxy)
    [PSCustomObject]@{MainAlgorithm = "rinhash"; Params = "-a rinhash"; ExtendInterval = 2} #Rinhash/RIN
    [PSCustomObject]@{MainAlgorithm = "sha3t"; Params = "-a sha3t"; ExtendInterval = 2} #SHA3t/FJAR
    [PSCustomObject]@{MainAlgorithm = "skydoge"; Params = "-a skydoge"; ExtendInterval = 2} #SkyDoge/SKYDOGE
    [PSCustomObject]@{MainAlgorithm = "soterg"; Params = "-a soterg"; ExtendInterval = 2} #SoterG/SOTER
    [PSCustomObject]@{MainAlgorithm = "verus"; Params = "-a verus"; ExtendInterval = 2} #VerusHash/VRSC
    [PSCustomObject]@{MainAlgorithm = "whirlpoolx2"; Params = "-a whirlpoolx2"; ExtendInterval = 2} #WhirlpoolX2/CAP
    [PSCustomObject]@{MainAlgorithm = "x16rt"; Params = "-a x16rt"; ExtendInterval = 2} #X16rt/GIN
    [PSCustomObject]@{MainAlgorithm = "x25x"; Params = "-a x25x"; ExtendInterval = 2} #X25x/SIN
    [PSCustomObject]@{MainAlgorithm = "xhash"; MinMemGb = 3; Params = "-a xhash"; ExtendInterval = 2} #Xhash/LAX
    [PSCustomObject]@{MainAlgorithm = "yescrypt"; Params = "-a yescrypt"; ExtendInterval = 2} #Yescrypt/BSTY
    [PSCustomObject]@{MainAlgorithm = "yescryptr8"; Params = "-a yescryptr8"; ExtendInterval = 2} #YescryptR8/ZNY
    [PSCustomObject]@{MainAlgorithm = "yescryptr16"; Params = "-a yescryptr16"; ExtendInterval = 2} #YescryptR16/GOLD
    [PSCustomObject]@{MainAlgorithm = "yescryptr32"; Params = "-a yescryptr32"; ExtendInterval = 2} #YescryptR32/LBTC
    [PSCustomObject]@{MainAlgorithm = "yespower"; Params = "-a yespower"; ExtendInterval = 2} #Yespower/BELL
    [PSCustomObject]@{MainAlgorithm = "yespoweradvc"; Params = "-a yespoweradvc"; ExtendInterval = 2} #YespowerADVC/ADVC
    [PSCustomObject]@{MainAlgorithm = "yespowerarwn"; Params = "-a yespowerarwn"; ExtendInterval = 2} #YespowerARWN/ARWN
    [PSCustomObject]@{MainAlgorithm = "yespowereqpay"; Params = "-a yespowereqpay"; ExtendInterval = 2} #YespowerEQPAY/EQPAY
    [PSCustomObject]@{MainAlgorithm = "yespoweric"; Params = "-a yespoweric"; ExtendInterval = 2} #YespowerIC/ISO
    [PSCustomObject]@{MainAlgorithm = "yespoweriots"; Params = "-a yespoweriots"; ExtendInterval = 2} #YespowerIOTS/IOTS
    [PSCustomObject]@{MainAlgorithm = "yespowerlitb"; Params = "-a yespowerlitb"; ExtendInterval = 2} #YespowerLITB/LITB
    [PSCustomObject]@{MainAlgorithm = "yespowerltncg"; Params = "-a yespowerltncg"; ExtendInterval = 2} #YespowerLTNCG/LTNCG
    [PSCustomObject]@{MainAlgorithm = "yespowermgpc"; Params = "-a yespowermgpc"; ExtendInterval = 2} #YespowerMGPC/MGPC
    [PSCustomObject]@{MainAlgorithm = "yespowerr16"; Params = "-a yespowerr16"; ExtendInterval = 2} #YespowerR16/YTN
    [PSCustomObject]@{MainAlgorithm = "yespowersmt"; Params = "-a yespowersmt"; ExtendInterval = 2} #YespowerSMT/SMT
    [PSCustomObject]@{MainAlgorithm = "yespowersugar"; Params = "-a yespowersugar"; ExtendInterval = 2} #YespowerSUGAR/SUGAR
    [PSCustomObject]@{MainAlgorithm = "yespowertide"; Params = "-a yespowertide"; ExtendInterval = 2} #YespowerTIDE/TDC
    [PSCustomObject]@{MainAlgorithm = "yespowerurx"; Params = "-a yespowerurx"; ExtendInterval = 2} #YespowerURX/URX
)

if (-not $InfoOnly) {
    if (-not (Confirm-Cuda -ActualVersion $Session.Config.CUDAVersion -RequiredVersion $Cuda -Warning $Name)) {return}
    # nebhash needs the consensus-pinned NEB dataset file, the miner does not download it itself
    $NebDatasetFile = Join-Path $Session.MainPath "Bin\Common\neb-datasets-1.0.1.bin"
}

Invoke-MinerFamily -Name $Name -Pools $Pools -InfoOnly $InfoOnly -Setup @{
    Vendor = "NVIDIA"
    SuffixMode = "Keys"
    CheckSSL = $true
    PerEntryVRAM = $true
    FirstPerCmd = $true
    UseExcludePool = $true
    DevFeeZero = $true
    Path = $Path; ManualUri = $ManualUri; Port = $Port; DevFee = $DevFee; Version = $Version
    Uri = $Uri
    Vars = @{ NebDatasetFile = $NebDatasetFile }
    Commands = $Commands
    MakeArgs = { "-R 1 -b `$mport -d $($DeviceIDsAll) -q -o $($Pools.$Algorithm_Norm.Protocol)://$($Pools.$Algorithm_Norm.Host):$($Pool_Port) -u $($Pools.$Algorithm_Norm.User)$(if ($Pools.$Algorithm_Norm.Pass) {" -p $($Pools.$Algorithm_Norm.Pass)"}) $($_.Params)$($NebParams) --cuda-schedule 4" }
    PreKey = {
        $IsNebHash  = $Algorithm_Norm_0 -eq "NebHash"
        $NebParams  = if ($IsNebHash) {" --neb-dataset `"$NebDatasetFile`""} else {$null}
        $PrereqPath = if ($IsNebHash) {$NebDatasetFile} else {$null}
        $PrereqURI  = "$(if ($IsNebHash) {"https://github.com/RainbowMiner/miner-binaries/releases/download/v1.0.1-nebdatasets/neb-datasets-1.0.1.bin"})"
        $PrereqMsg  = "$(if ($IsNebHash) {"Downloading neb-datasets-1.0.1.bin (16MB) in the background, please wait!"})"
    }
}
