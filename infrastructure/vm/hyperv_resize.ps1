<#
.SYNOPSIS
    Resizes the Hyper-V VM of the VM arm to a configuration C1-C4.

.DESCRIPTION
    Stops the VM, sets the number of virtual processors and a static memory
    size (dynamic memory disabled), then starts it again.
    C1: -Cpu 1 -MemGB 2   C2: -Cpu 2 -MemGB 2   C3: -Cpu 1 -MemGB 4   C4: -Cpu 2 -MemGB 4
    Run from an administrator PowerShell. Stops with an error on any failure.

.EXAMPLE
    .\hyperv_resize.ps1 -Cpu 2 -MemGB 4
#>

#Requires -RunAsAdministrator
#Requires -Modules Hyper-V

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet(1, 2)]
    [int]$Cpu,

    [Parameter(Mandatory = $true)]
    [ValidateSet(2, 4)]
    [int]$MemGB,

    [string]$VMName = "g7-ai-vm"
)

$ErrorActionPreference = "Stop"

$vm = Get-VM -Name $VMName

if ($vm.State -ne "Off") {
    Write-Host ">> Stopping $VMName"
    Stop-VM -Name $VMName -Force
}

Set-VMProcessor -VMName $VMName -Count $Cpu
Set-VMMemory -VMName $VMName -DynamicMemoryEnabled $false -StartupBytes ($MemGB * 1GB)

Start-VM -Name $VMName

$vm = Get-VM -Name $VMName
$mem = Get-VMMemory -VMName $VMName
Write-Host (">> {0}: {1} vCPU, {2} GB static memory (dynamic: {3}), state {4}" -f `
    $VMName, $vm.ProcessorCount, ($mem.Startup / 1GB), $mem.DynamicMemoryEnabled, $vm.State)
Write-Host ">> Check inside the guest: nproc and free -m"
