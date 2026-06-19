# pretest_commands.sh
# Standalone pre-test validation script (independent of Terraform)
# Copy and paste commands from this file to verify infrastructure before running resilience tests

#!/bin/bash
# Pre-Test Validation Commands for Resilience Testing

echo "=== PRE-TEST VALIDATION CHECKLIST ==="
echo ""
echo "Lab Infrastructure Reference:"
echo "  Resource Group: rg-ailab-savitha"
echo "  Location: eastus"
echo "  VM-App IP: 10.0.1.10"
echo "  VM-DB IP: 10.0.2.10"
echo "  VM-Win IP: 10.0.1.20"
echo ""
echo "Execute these commands to validate infrastructure before tests:"
echo ""

echo "Step 1: Verify Resource Group"
echo '  az group list --query "[?name==`rg-ailab-savitha`].{name:name,location:location}" -o table'
echo ""

echo "Step 2: Verify VMs are Running"
echo '  az vm list --resource-group rg-ailab-savitha --query "[].{name:name,state:powerState,size:hardwareProfile.vmSize}" -o table'
echo ""

echo "Step 3: Test SSH to VM-App"
echo '  ssh -i ~/.ssh/id_rsa labadmin@10.0.1.10'
echo '  # Once connected:'
echo '  # top -b -n 1 | head -5    # verify CPU baseline <10%'
echo '  # df -h / | tail -1        # verify >20GB free'
echo ""

echo "Step 4: Test SSH to VM-DB"
echo '  ssh -i ~/.ssh/id_rsa labadmin@10.0.2.10'
echo '  # Once connected:'
echo '  # psql -U labuser -d labdb -c "SELECT NOW();"  # verify DB working'
echo ""

echo "Step 5: Test SSH to VM-App and Check DB Connectivity"
echo '  ssh labadmin@10.0.1.10'
echo '  # From vm-app:'
echo '  # psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT NOW();"  # verify app can reach DB'
echo ""

echo "Step 6: Verify NSG Rules"
echo '  az network nsg rule list --resource-group rg-ailab-savitha --nsg-name nsg-app -o table'
echo '  az network nsg rule list --resource-group rg-ailab-savitha --nsg-name nsg-db -o table'
echo ""

echo "Step 7: Test RDP to VM-Win via Bastion"
echo '  # Use Azure Portal > Bastion > VM-Win > RDP'
echo '  # OR: az network bastion rdp --name bastion-ailab --resource-group rg-ailab-savitha --target-vm-id /subscriptions/{ID}/resourceGroups/rg-ailab-savitha/providers/Microsoft.Compute/virtualMachines/vm-win'
echo ""

echo "Step 8: Open Monitoring Dashboard"
echo '  # Azure Portal > Application Insights > Logs'
echo '  # Copy queries from MONITORING_QUERIES.md'
echo ""

echo "=== IF ALL STEPS PASS: READY FOR RESILIENCE TESTS ==="
