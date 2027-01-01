#!/bin/bash
set -u
Q=$HOME/altera/26.3/quartus/bin
cd "$(dirname "$(readlink -f "$0")")"
$HOME/altera/26.3/qsys/bin/ip-deploy --family="Agilex 5" --part=A5EB013BB23BE4SCS --component-name=altera_iopll \
  --output-name=pll10 --component-parameter=gui_reference_clock_frequency=10.0 \
  --component-parameter=gui_number_of_clocks=1 --component-parameter=gui_output_clock_frequency0=400.0 \
  --component-parameter=gui_use_locked=true > ip_deploy.log 2>&1 || { echo "ip_deploy failed"; tail -20 ip_deploy.log; exit 1; }
cat > refclk.qsf <<Q
set_global_assignment -name FAMILY "Agilex 5"
set_global_assignment -name DEVICE A5EB013BB23BE4SCS
set_global_assignment -name TOP_LEVEL_ENTITY refclk
set_global_assignment -name SYSTEMVERILOG_FILE refclk.sv
set_global_assignment -name IP_FILE pll10.ip
set_global_assignment -name SDC_FILE refclk.sdc
set_location_assignment PIN_BV14 -to ref_jp2_1
set_location_assignment PIN_H16 -to ref_jp1_1
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to ref_jp2_1
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to ref_jp1_1
set_location_assignment PIN_CV16 -to out_a
set_location_assignment PIN_H4 -to out_b
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to out_a
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to out_b
Q
echo 'PROJECT_REVISION = "refclk"' > refclk.qpf
$Q/quartus_ipgenerate --run_default_mode_op refclk > ipgen.log 2>&1 || { echo "ipgenerate failed"; tail -20 ipgen.log; exit 1; }
$Q/quartus_sh --flow compile refclk > compile.log 2>&1 || { echo "compile failed"; grep -m10 ^Error compile.log; exit 1; }
grep -A10 "; Clocks" refclk.sta.rpt | grep -E "outclk|ref_jp"
grep -A6 "; Setup Summary" refclk.sta.rpt | tail -3
echo done
