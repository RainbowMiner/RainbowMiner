using module ..\Modules\Include.psm1

param(
    [String]$Name,
    [PSCustomObject]$Pools,
    [Bool]$InfoOnly
)

if (-not $IsWindows -and -not $IsLinux) {return}
if ($IsLinux -and ($Global:GlobalCPUInfo.Vendor -eq "ARM" -or $Global:GlobalCPUInfo.Features.ARM)) {return} # No ARM binaries available
if (-not $Global:DeviceCache.DevicesByTypes.NVIDIA -and -not $InfoOnly) {return} # No NVIDIA present in system

$ManualUri = "https://github.com/ocminer/suprminer/releases"
$Port = "107{0:d2}"
$DevFee = 0.0
$Version = "1.10.2"
$Cuda = "13.0"

if ($IsLinux) {
    $Path = ".\Bin\NVIDIA-Suprminer\suprminer-neptune"
    $Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v1.10.2-suprminer/suprminer-1.10.2-linux-x86_64.tar.gz"
} else {
    $Path = ".\Bin\NVIDIA-Suprminer\suprminer-neptune.exe"
    $Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v1.10.2-suprminer/suprminer-neptune-1.10.2-windows-x86_64.zip"
}

# the miner runs on Turing and newer (sm_75+); IncludeArch adds older architectures to single algorithms,
# ExcludeArch narrows single algorithms further
# LinuxOnly: the Windows build drops the stratum connection while waiting for a job (os error 10060)
# Quantus: SuprNova only, the miner rejects the job format of other pools ("unsupported Quantus job algorithm")
# MinMemGb is checked against usable VRAM (a 12 GB card counts as ~10.4 GB on Windows), XNT needs a 12 GB+ card
# PearlHash: Blackwell only, the fast FP8 kernel needs it. Older cards fall back to a path that is several times slower
#            than other PearlHash miners and keeps most of a CPU core busy per card, enough to stall a small CPU
# PlainUrl: the miner takes the pool as host:port only, any url scheme is refused, so SSL pools are skipped
# XelisHashV3: the miner help says "XelisHash v2", but it mines v3 (job algorithm "xel/v3"). unMineable sends "xel/3" jobs.
#              LinuxOnly, because the Windows build has not been run on real hardware yet
$Commands = [PSCustomObject[]]@(
    [PSCustomObject]@{MainAlgorithm = "bc3hash";      Params = "-a sha3t";     ExtendInterval = 2; LinuxOnly = $true} #BC3Hash/BC3
    [PSCustomObject]@{MainAlgorithm = "blake3decred"; Params = "-a decred";    ExtendInterval = 2} #Blake3Decred/DCR
    [PSCustomObject]@{MainAlgorithm = "gapsearch";    Params = "-a gap";       ExtendInterval = 2} #GapSearch/GAP
    [PSCustomObject]@{MainAlgorithm = "groestl";      Params = "-a groestl";   ExtendInterval = 2; LinuxOnly = $true} #Groestl/GRS
    [PSCustomObject]@{MainAlgorithm = "kryptohash";   Params = "-a qbq";       ExtendInterval = 2; MinMemGb = 3; IncludeArch = @("Pascal","Volta")} #KryptoHash/QBQ, 4 GB+ cards, Pascal and newer
    [PSCustomObject]@{MainAlgorithm = "machinahash";  Params = "-a powm";      ExtendInterval = 2; MinMemGb = 2; IncludeArch = @("Pascal","Volta")} #MachinaHash/POWM, GPU lane, about 2 GB free VRAM, Pascal and newer
    [PSCustomObject]@{MainAlgorithm = "mercahashv2";  Params = "-a mca";       ExtendInterval = 2} #MercaHashV2/MCA
    [PSCustomObject]@{MainAlgorithm = "nebhash";      Params = "-a neb";       ExtendInterval = 3} #NebHash/NEB
    [PSCustomObject]@{MainAlgorithm = "neoscrypt";    Params = "-a neoscrypt"; ExtendInterval = 2; LinuxOnly = $true} #NeoScrypt/PXC
    [PSCustomObject]@{MainAlgorithm = "pearlhash";    Params = "-a pearl";     ExtendInterval = 2; ExcludeArch = @("Turing","Ampere","Ada"); ExcludePoolName = "^Pearlhash"} #PearlHash/PRL, Blackwell only
    [PSCustomObject]@{MainAlgorithm = "poseidon2b";   Params = "-a noid";      ExtendInterval = 2; ExcludeArch = @("Turing")} #Poseidon2b/NOID+TAPE, Ampere and newer
    [PSCustomObject]@{MainAlgorithm = "qhash";        Params = "-a qhash";     ExtendInterval = 2; LinuxOnly = $true} #Qhash/QTC
    [PSCustomObject]@{MainAlgorithm = "quantus";      Params = "-a quantus";   ExtendInterval = 2; ExcludePoolName = "^(?!.*suprnova)"} #Quantus/QUAN
    [PSCustomObject]@{MainAlgorithm = "qubit";        Params = "-a qubit";     ExtendInterval = 2; LinuxOnly = $true} #Qubit/DGB
    [PSCustomObject]@{MainAlgorithm = "sha256mem";    Params = "-a sha256mem"; ExtendInterval = 2} #SHA256mem/FAIR
    [PSCustomObject]@{MainAlgorithm = "tenq";         Params = "-a tenrai";    ExtendInterval = 2; MinMemGb = 4; IncludeArch = @("Pascal","Volta")} #TenQ/TRAI, about 4 GB free VRAM, Pascal and newer
    [PSCustomObject]@{MainAlgorithm = "smw";          Params = "-a svy";       ExtendInterval = 2; ExcludeArch = @("Turing")} #SMW/SVY, Ampere and newer
    [PSCustomObject]@{MainAlgorithm = "tip5npt";      Params = "-a npt";       ExtendInterval = 2; ExcludeArch = @("Turing")} #Tip5Npt/NPT, Ampere and newer
    [PSCustomObject]@{MainAlgorithm = "tip5xnt";      Params = "-a xnt";       ExtendInterval = 2; ExcludeArch = @("Turing"); MinMemGb = 10} #Tip5Xnt/XNT, Ampere and newer, 12 GB+ cards
    [PSCustomObject]@{MainAlgorithm = "xelishashv3";  Params = "-a xelis";     ExtendInterval = 3; MinMemGb = 2; LinuxOnly = $true; PlainUrl = $true; ExcludePoolName = "unMineable"} #XelisHashV3/XEL
)

# the CUDA 13 builds need NVIDIA driver 580 or newer
if (-not $InfoOnly -and -not (Confirm-Cuda -ActualVersion $Session.Config.CUDAVersion -RequiredVersion $Cuda -Warning $Name)) {return}

# $Name = Get-Item $MyInvocation.MyCommand.Path | Select-Object -ExpandProperty BaseName

Invoke-MinerFamily -Name $Name -Pools $Pools -InfoOnly $InfoOnly -Setup @{
    Vendor = "NVIDIA"
    SuffixMode = "Keys"
    FirstPerCmd = $true
    UseExcludePool = $true
    CmdFilter = $true
    ArchNotIn = @("Pascal","Volta")
    MiningPriority = -1
    Path = $Path; ManualUri = $ManualUri; Port = $Port; DevFee = $DevFee; Version = $Version
    Uri = $Uri
    Commands = $Commands
    MakeArgs = { "-b `$mport -d $($DeviceIDsAll) -o $(if (-not $_.PlainUrl) {if ($Pools.$Algorithm_Norm.SSL) {"stratum+ssl://"} else {"stratum+tcp://"}})$($Pools.$Algorithm_Norm.Host):$($Pool_Port) -u $($Pools.$Algorithm_Norm.User)$(if ($Pools.$Algorithm_Norm.Pass) {" -p $($Pools.$Algorithm_Norm.Pass)"}) --no-cpu --no-discover $($_.Params)" }
    PreKey = {
        $IncludeArch  = $_.IncludeArch
        $ExcludeArch  = $_.ExcludeArch
        $CmdMinMemGb  = $_.MinMemGb
        $Cmd_Device   = $Miner_Device_All | Where-Object {($_.OpenCL.Architecture -notin @("Pascal","Volta") -or ($IncludeArch -and $_.OpenCL.Architecture -in $IncludeArch)) -and (-not $ExcludeArch -or $_.OpenCL.Architecture -notin $ExcludeArch) -and (-not $CmdMinMemGb -or (Test-VRAM $_ $CmdMinMemGb))}
    }
    PerKey = { $Miner_Device = if ($_.PlainUrl -and $Pools.$Algorithm_Norm.SSL) {$null} else {$Cmd_Device} }
}
