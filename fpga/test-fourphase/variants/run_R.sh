#!/bin/bash
set -u
Q=$HOME/altera/26.3/quartus/bin
cd "$(dirname "$(readlink -f "$0")")"
rm -rf qdb dni pll pll.ip *.rpt *.summary *.log
$HOME/altera/26.3/qsys/bin/ip-deploy --family="Agilex 5" --part=A5EB013BB23BE4SCS --component-name=altera_iopll \
  --output-name=pll --component-parameter=gui_reference_clock_frequency=50.0 \
  --component-parameter=gui_number_of_clocks=6 \
  --component-parameter=gui_output_clock_frequency0=400.0 --component-parameter=gui_output_clock_frequency1=400.0 \
  --component-parameter=gui_output_clock_frequency2=400.0 --component-parameter=gui_output_clock_frequency3=400.0 \
  --component-parameter=gui_ps_units0=ps --component-parameter=gui_phase_shift0=0.0 \
  --component-parameter=gui_ps_units1=ps --component-parameter=gui_phase_shift1=625.0 \
  --component-parameter=gui_ps_units2=ps --component-parameter=gui_phase_shift2=0.0 \
  --component-parameter=gui_ps_units3=ps --component-parameter=gui_phase_shift3=625.0 \
  --component-parameter=gui_output_clock_frequency4=400.0 --component-parameter=gui_output_clock_frequency5=400.0 \
  --component-parameter=gui_ps_units4=ps --component-parameter=gui_phase_shift4=1250.0 \
  --component-parameter=gui_ps_units5=ps --component-parameter=gui_phase_shift5=1875.0 \
  --component-parameter=gui_use_locked=true > ip_deploy.log 2>&1 || { echo "ip_deploy failed"; tail -20 ip_deploy.log; exit 1; }
cat > tic4p.qsf <<Q
set_global_assignment -name FAMILY "Agilex 5"
set_global_assignment -name DEVICE A5EB013BB23BE4SCS
set_global_assignment -name TOP_LEVEL_ENTITY tic4p
set_global_assignment -name SYSTEMVERILOG_FILE tic4p.sv
set_global_assignment -name IP_FILE pll.ip
set_global_assignment -name SDC_FILE tic4p.sdc
set_location_assignment PIN_DJ35 -to tic_clk50
set_instance_assignment -name IO_STANDARD "1.1-V" -to tic_clk50
set_location_assignment PIN_DF35 -to locked_led
set_instance_assignment -name IO_STANDARD "1.1-V" -to locked_led
set_location_assignment PIN_H4 -to tin[0]
set_location_assignment PIN_C6 -to tin[1]
set_location_assignment PIN_AE19 -to tin[2]
set_location_assignment PIN_CV16 -to tin[3]
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to tin[*]
set_instance_assignment -name PLACE_REGION "X119 Y49 X120 Y49" -to "g_ch[0].u_cap"
set_instance_assignment -name RESERVE_PLACE_REGION ON -to "g_ch[0].u_cap"
set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to "g_ch[0].u_cap"
set_instance_assignment -name PLACE_REGION "X119 Y48 X120 Y48" -to "g_ch[1].u_cap"
set_instance_assignment -name RESERVE_PLACE_REGION ON -to "g_ch[1].u_cap"
set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to "g_ch[1].u_cap"
set_instance_assignment -name PLACE_REGION "X119 Y47 X120 Y47" -to "g_ch[2].u_cap"
set_instance_assignment -name RESERVE_PLACE_REGION ON -to "g_ch[2].u_cap"
set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to "g_ch[2].u_cap"
set_instance_assignment -name PLACE_REGION "X119 Y9 X120 Y9" -to "g_ch[3].u_cap"
set_instance_assignment -name RESERVE_PLACE_REGION ON -to "g_ch[3].u_cap"
set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to "g_ch[3].u_cap"
Q
echo 'PROJECT_REVISION = "tic4p"' > tic4p.qpf
$Q/quartus_ipgenerate --run_default_mode_op tic4p > ipgen.log 2>&1 || { echo "ipgenerate failed"; tail -20 ipgen.log; exit 1; }
$Q/quartus_sh --flow compile tic4p > compile.log 2>&1 || { echo "compile failed"; grep -m20 ^Error compile.log; exit 1; }
grep -A8 "; Setup Summary" tic4p.sta.rpt | tail -6
grep -A8 "; Hold Summary" tic4p.sta.rpt | tail -6
echo done
