# =============================================================================
# run_random.tcl - Simula varios programas en el pipeline con UN solo Vivado.
#
# Solo simula y guarda los resultados. NO decide PASS/FAIL (eso lo hace run_random.py).
# Lo lanza run_random.py, que le pasa la configuracion por variables de entorno
# (PROJ, OUT, SIMSET, TB, PROG_DIR, RUNTIME, RELAUNCH).
#
# Entrada : $OUT/seeds.txt (una semilla por linea) y $OUT/seed_N/machine_code.txt
# Por cada semilla copia el programa a $PROG_DIR (donde lo lee el TB), simula y guarda
# en $OUT/seed_N/ los rtl_state.txt y rtl_clocks.txt que escribio el TB, y status.txt.
# Al final escribe $OUT/done.txt.
# =============================================================================

proc env_or {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}

set proj      [env_or PROJ ""]
set out       [env_or OUT rand_results]
set simset    [env_or SIMSET sim_1]
set tb        [env_or TB pipeline_from_file_tb]
set prog_dir  [env_or PROG_DIR ""]
set runtime   [env_or RUNTIME -all]
set relaunch  [env_or RELAUNCH 0]          ;# 1 = relanzar la simulacion en cada programa (mas lento)

# --- 1. Abrir el proyecto y fijar el testbench ---------------------------------
if {[llength [get_projects -quiet]] == 0} {
    open_project $proj
}
set proj_dir  [get_property DIRECTORY [current_project]]
set proj_name [get_property NAME [current_project]]
set sim_dir   "$proj_dir/$proj_name.sim/$simset/behav/xsim"

set_property top        $tb            [get_filesets $simset]
set_property top_lib    xil_defaultlib [get_filesets $simset]
set_property -name xsim.simulate.runtime -value $runtime -objects [get_filesets $simset]
update_compile_order -fileset $simset

set fh [open $out/seeds.txt r]
set seeds [split [string trim [read $fh]] \n]
close $fh

# --- 2. Una simulacion por programa ---------------------------------------------
set sim_open    0
set use_restart [expr {$relaunch ? 0 : 1}]
set out_files   {rtl_state.txt rtl_clocks.txt}

proc write_status {seed text} {
    global out
    set fh [open $out/seed_$seed/status.txt w]
    puts $fh $text
    close $fh
}

proc prepare {seed} {
    global out prog_dir out_files
    file copy -force $out/seed_$seed/machine_code.txt $prog_dir/machine_code.txt
    foreach f $out_files { catch {file delete -force $prog_dir/$f} }   ;# que no quede el de otro programa
}

proc outputs_ready {} {
    global prog_dir out_files
    foreach f $out_files {
        if {![file exists $prog_dir/$f]} { return 0 }
    }
    return 1
}

# Devuelve "" si simulo bien, o el texto del error.
proc simulate {seed} {
    global sim_open use_restart simset
    set probar_restart 0
    if {$sim_open && $use_restart} {
        # camino rapido: el TB se vuelve a ejecutar desde cero y relee el archivo
        if {[catch {restart; run -all} err]} {
            puts "\[rand\] restart fallo ($err): se relanza la simulacion en cada programa"
            set use_restart 0
        } elseif {[outputs_ready]} {
            return ""
        } else {
            set probar_restart 1      ;# sin salida: puede ser el restart o el programa; lo decide el relanzamiento
        }
    }
    catch {close_sim}
    set sim_open 0
    if {[catch {launch_simulation -simset $simset} err]} { return $err }
    set sim_open 1
    if {$probar_restart && [outputs_ready]} {
        puts "\[rand\] restart no genero salida pero relanzar si: se relanza la simulacion en cada programa"
        set use_restart 0
    }
    return ""
}

set n 0
set total [llength $seeds]
foreach seed $seeds {
    incr n
    puts "\[rand\] semilla $seed ($n/$total)"
    set status OK
    if {[catch {
        prepare $seed
        set err [simulate $seed]
        if {$err ne ""} {
            set status "Vivado fallo: $err"
        } elseif {![outputs_ready]} {
            set status "el testbench no genero rtl_state.txt / rtl_clocks.txt (no llego al final, o las RUTA_* del TB no apuntan a $prog_dir)"
        } else {
            foreach f $out_files { file copy -force $prog_dir/$f $out/seed_$seed/$f }
        }
    } err]} {
        set status "error del script: $err"
    }
    write_status $seed [string map [list \n " "] $status]
}

catch {close_sim}
catch {file copy -force $sim_dir/simulate.log $out/simulate.log}
set fh [open $out/done.txt w]
puts $fh "ok $total"
close $fh