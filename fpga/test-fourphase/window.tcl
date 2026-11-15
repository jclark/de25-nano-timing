# For rising input edges: per sampler, setup and hold check, from which the window centre.
project_open tic4p
create_timing_netlist
read_sdc
update_timing_netlist
file mkdir rptw
foreach_in_collection oc [get_available_operating_conditions] {
  set_operating_conditions $oc
  update_timing_netlist
  set name [string map {" " _} [get_operating_conditions_info $oc -display_name]]
  for {set i 0} {$i < 4} {incr i} {
    foreach k {0 1 2 3} {
      foreach t {setup hold} {
        report_timing -rise_from [get_ports "tin\[$i\]"] -to [get_registers "g_ch\[$i\].u_cap|q$k"] -$t -npaths 1 -detail full_path -file "rptw/${name}__${i}_${k}_$t.rpt"
      }
    }
  }
}
project_close
