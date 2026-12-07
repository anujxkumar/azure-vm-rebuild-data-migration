<#
.SYNOPSIS
  Build a clean Windows Server target VM for a rebuild migration: Trusted Launch, no public IP,
  static private IP, accelerated networking, Premium SSD data disk, boot diagnostics.

.EXAMPLE
  .\New-TargetVM.ps1 -ResourceGroup rg-prod-files -Location eastus -VMName vm-fs01 -SubnetId <subnetResourceId> -PrivateIp 10.1.2.10 -DataDiskGB 1024
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $Location,
    [Parameter(Mandatory)] [string] $VMName,
    [Parameter(Mandatory)] [string] $SubnetId,
    [Parameter(Mandatory)] [string] $PrivateIp,
    [string] $Size       = 'Standard_D4s_v5',
    [string] $ImageSku   = '2022-datacenter-azure-edition',
    [int]    $DataDiskGB = 512,
    [ValidateSet('Premium_LRS','StandardSSD_LRS','PremiumV2_LRS')] [string] $DataDiskType = 'Premium_LRS',
    [string] $Zone       = '1'
)
$ErrorActionPreference = 'Stop'
$cred = Get-Credential -Message 'Local administrator for the new VM'

New-AzResourceGroup -Name $ResourceGroup -Location $Location -Force | Out-Null

$nicParams = @{
    Name                        = "nic-$VMName"
    ResourceGroupName           = $ResourceGroup
    Location                    = $Location
    SubnetId                    = $SubnetId
    PrivateIpAddress            = $PrivateIp
    EnableAcceleratedNetworking = $true
}
$nic = New-AzNetworkInterface @nicParams

$vm = New-AzVMConfig -VMName $VMName -VMSize $Size -Zone $Zone -SecurityType TrustedLaunch
$vm = Set-AzVMOperatingSystem -VM $vm -Windows -ComputerName $VMName -Credential $cred -ProvisionVMAgent -EnableAutoUpdate
$vm = Set-AzVMSourceImage -VM $vm -PublisherName 'MicrosoftWindowsServer' -Offer 'WindowsServer' -Skus $ImageSku -Version 'latest'
$vm = Set-AzVMUefi -VM $vm -EnableVtpm $true -EnableSecureBoot $true
$vm = Set-AzVMOSDisk -VM $vm -Name "osdisk-$VMName" -CreateOption FromImage -StorageAccountType Premium_LRS
$vm = Add-AzVMDataDisk -VM $vm -Name "datadisk-$VMName-01" -CreateOption Empty -DiskSizeInGB $DataDiskGB -Lun 0 -StorageAccountType $DataDiskType -Caching None
$vm = Add-AzVMNetworkInterface -VM $vm -Id $nic.Id
$vm = Set-AzVMBootDiagnostic -VM $vm -Enable

New-AzVM -ResourceGroupName $ResourceGroup -Location $Location -VM $vm | Out-Null
Write-Host "VM $VMName created at $PrivateIp (no public IP). Next: domain join, format the data disk, install roles." -ForegroundColor Green

# Optional: initialise the data disk via Run Command (64 KB allocation unit for file servers)
$script = 'Get-Disk | Where-Object PartitionStyle -eq RAW | Initialize-Disk -PartitionStyle GPT -PassThru | New-Partition -DriveLetter D -UseMaximumSize | Format-Volume -FileSystem NTFS -AllocationUnitSize 65536 -NewFileSystemLabel Data -Confirm:$false'
Invoke-AzVMRunCommand -ResourceGroupName $ResourceGroup -VMName $VMName -CommandId 'RunPowerShellScript' -ScriptString $script | Out-Null
Write-Host 'Data disk initialised as D: (check that D: is not the temp disk on this VM size).'
