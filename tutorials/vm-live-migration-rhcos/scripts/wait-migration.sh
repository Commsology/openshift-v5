#!/bin/sh
# Wait until mig-demo holds <count> VirtualMachineInstanceMigrations and all of them have Succeeded.
# Usage: scripts/wait-migration.sh <count>
want=$(yes Succeeded | head -n "$1" | tr '\n' ' ' | sed 's/ $//')
until [ "$(oc get vmim -n mig-demo -o jsonpath='{.items[*].status.phase}')" = "$want" ]; do sleep 1; done
oc get vmim -n mig-demo -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,START:.status.migrationState.startTimestamp,END:.status.migrationState.endTimestamp
