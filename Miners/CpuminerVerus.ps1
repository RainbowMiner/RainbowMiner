using module ..\Modules\Include.psm1

param(
    [String]$Name,
    [PSCustomObject]$Pools,
    [Bool]$InfoOnly
)

if (-not $IsWindows -and -not $IsLinux) {return}
if (-not $Global:DeviceCache.DevicesByTypes.CPU -and -not $InfoOnly) {return} # No CPU present in system

$Path = $null

if ($IsLinux) {
    if ($Global:GlobalCPUInfo.Vendor -eq "ARM" -or $Global:GlobalCPUInfo.Features.ARM) {
        # VerusHash (Haraka) uses the AES crypto extension unconditionally, the build dies on ARM CPUs without it (e.g. Raspberry Pi 4)
        if (-not $Global:GlobalCPUInfo.Features.aes) {return}
        $Path = ".\Bin\CPU-CcminerVerus\ccminer"
        $Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v3.8.4-ccminerverus/ccminerverus23-3.8.4-cpu-arm.7z"
    } else {
        # the avx2 build links against glibc 2.38 and libcrypto.so.3
        $Path = ".\Bin\CPU-CcminerVerus\ccminer$(if ($Global:GlobalCPUInfo.Features.avx2 -and $Global:GlobalCPUInfo.Features.aes -and $Session.LibCVersion -and $Session.LibCVersion -ge (Get-Version '2.38')) {'-avx2'})"
        $Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v3.8.4-ccminerverus/ccminerverus23-3.8.4-cpu-linux.7z"
    }
} else {
    $Path = ".\Bin\CPU-CcminerVerus\ccminer$(if ($Global:GlobalCPUInfo.Features.avx2 -and $Global:GlobalCPUInfo.Features.aes) {'-avx2'}).exe"
    $Uri = "https://github.com/RainbowMiner/miner-binaries/releases/download/v3.8.4-ccminerverus/ccminerverus23-3.8.4-cpu-win.7z"
}

if ($Path -eq $null) {return}

$ManualUri = "https://github.com/Oink70/ccminer-verus/releases"
$Port = "235{0:d2}"
$DevFee = 0.0
$Version = "3.8.4"

$Commands = [PSCustomObject[]]@(
    [PSCustomObject]@{MainAlgorithm = "verus"; Params = ""} #VerusHash
)

Invoke-MinerFamily -Name $Name -Pools $Pools -InfoOnly $InfoOnly -Setup @{
    Vendor = "CPU"
    SuffixMode = "ListCPU"
    CheckSSL = $true
    CpuParams = $true
    ExtendDefault = 2
    InfoTypes = @("CPU","ARMCPU")
    Path = $Path; ManualUri = $ManualUri; Port = $Port; DevFee = $DevFee; Version = $Version
    Uri = $Uri
    Commands = $Commands
    MakeArgs = { "-N 1 -R 2 -r 10 -b `$mport -a $($_.MainAlgorithm) -o stratum+tcp://$($Pools.$Algorithm_Norm.Host):$($Pools.$Algorithm_Norm.Port) -u $($Pools.$Algorithm_Norm.User)$(if ($Pools.$Algorithm_Norm.Pass) {" -p $($Pools.$Algorithm_Norm.Pass)"})$($DeviceParams) $($_.Params)" }
}
