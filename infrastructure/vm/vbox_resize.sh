#!/usr/bin/env bash

# Usage: ./vbox_resize.sh <cpus> <memory_gb>
#   C1: 1 2   C2: 2 2   C3: 1 4   C4: 2 4
#
# Resizes the VirtualBox VM of the VM arm: clean ACPI shutdown, wait until it
# is powered off, set CPUs and memory, start it headless.
# VM name: VM_NAME [g7-ai-vm]. Exits 1 on any failure.

set -euo pipefail

CPU="${1:?usage: vbox_resize.sh <cpus> <memory_gb>}"
MEMGB="${2:?usage: vbox_resize.sh <cpus> <memory_gb>}"
VM="${VM_NAME:-g7-ai-vm}"

case "$CPU" in 1|2) ;; *) echo "cpus must be 1 or 2" >&2; exit 1 ;; esac
case "$MEMGB" in 2|4) ;; *) echo "memory_gb must be 2 or 4" >&2; exit 1 ;; esac

vm_state() {
    VBoxManage showvminfo "$VM" --machinereadable | sed -n 's/^VMState="\(.*\)"$/\1/p'
}

if [ "$(vm_state)" != "poweroff" ]; then
    echo ">> Shutting down $VM"
    VBoxManage controlvm "$VM" acpipowerbutton

    for i in $(seq 1 60); do
        [ "$(vm_state)" = "poweroff" ] && break
        if [ "$i" -eq 60 ]; then
            echo "$VM did not power off within 120 s" >&2
            exit 1
        fi
        sleep 2
    done
fi

VBoxManage modifyvm "$VM" --cpus "$CPU" --memory $((MEMGB * 1024))
VBoxManage startvm "$VM" --type headless

echo ">> $VM: $(VBoxManage showvminfo "$VM" --machinereadable | grep -E '^(cpus|memory)=' | tr '\n' ' ')"
echo ">> Check inside the guest: nproc and free -m"
