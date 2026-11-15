project_open tic4p
create_timing_netlist
read_sdc
update_timing_netlist
set n 0
foreach_in_collection oc [get_available_operating_conditions] {
  set_operating_conditions $oc
  update_timing_netlist
  set name [string map {" " _} [get_operating_conditions_info $oc -display_name]]
  for {set i 0} {$i < 4} {incr i} {
    foreach k {0 1 2 3} {
      report_timing -from [get_ports "tin\[$i\]"] -to [get_registers "g_ch\[$i\].u_cap|q$k"] -setup -npaths 1 -detail full_path -file "rpt/${name}__${i}_${k}.rpt"
    }
  }
}
project_close
