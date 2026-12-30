# place-multiphase: for each channel's samplers (PHASES in the environment), the setup and hold checks of a rising edge from
# its pin, at every corner, into rptw/. Parse with window-multiphase.py.
project_open tic4p
create_timing_netlist
read_sdc
update_timing_netlist
file mkdir rptw
foreach_in_collection oc [get_available_operating_conditions] {
  set_operating_conditions $oc
  update_timing_netlist
  set name [string map {" " _} [get_operating_conditions_info $oc -display_name]]
  for {set i 0} {$i < 16} {incr i} {
    if {$i < 8} { set reg "u_cap_a|r\[%d\]\[$i\]" } else { set reg "u_cap_b|r\[%d\]\[[expr {$i - 8}]\]" }
    for {set k 0} {$k < $::env(PHASES)} {incr k} {
      foreach t {setup hold} {
        report_timing -rise_from [get_ports "tin\[$i\]"] -to [get_registers [format $reg $k]] -$t \
          -npaths 1 -detail full_path -file "rptw/${name}__${i}_${k}_$t.rpt"
      }
    }
  }
}
project_close
