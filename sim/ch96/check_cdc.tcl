project_open MacPlus_ch96 -revision MacPlus_ch96
create_timing_netlist
read_sdc
update_timing_netlist
set errors 0
set base "sys_top:sys_top|emu:emu"
proc check_stages {name} {
    global errors
    set from [get_registers -nowarn "$name\[0\]"]
    set to   [get_registers -nowarn "$name\[1\]"]
    if {![get_collection_size $from] || ![get_collection_size $to]} {
        puts "MISSING $name"
        incr errors
        return
    }
    foreach_in_collection reg [get_registers -nowarn "$name\[*\]"] {
        puts "CDC [get_node_info -name $reg] [get_cell_info -location [get_node_info -cell $reg]]"
    }
    set p [get_timing_paths -setup -from $from -to $to -npaths 1]
    if {![get_collection_size $p]} {
        puts "NO TIMED PATH $name"
        incr errors
    } else {
        foreach_in_collection path $p {
            puts "CDC $name setup slack [get_path_info $path -slack] ns"
            if {[get_path_info $path -slack] < 0} {incr errors}
        }
    }
}
check_stages "$base|online"
foreach client {mac_main_memory:main_mem mac_disk_memory:disk_mem} {
    foreach sync {req_sync ack_sync} {
        check_stages "$base|$client|mac_psram_port:port|$sync"
    }
}
project_close
if {$errors} {qexit -error}
puts "PASS all five synchronizers have two fitted stages with positive setup slack"
