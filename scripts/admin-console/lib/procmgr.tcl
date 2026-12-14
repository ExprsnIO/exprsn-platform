# procmgr.tcl — start/stop/restart for the gateway and the queue workers.
#
# Managed processes are launched detached (nohup) so they outlive the console,
# with a pidfile + log under <root>/.run/. A process started some other way
# (npm start in a terminal, nodemon, another session) is still detected — the
# gateway by its listening HTTPS port, a worker by its script path + cwd — and
# shown as "external"; it can be stopped, but the console never adopts it.

namespace eval ::pm {
    variable services    ;# id -> dict {label kind argv script}
    variable order {}    ;# display order of ids
    variable state       ;# id -> dict {status pid etime external}
    variable cwdCache    ;# pid -> cwd
    variable stopping    ;# id -> after-id while a stop is in flight
    variable prefs
    array set services {}
    array set state {}
    array set cwdCache {}
    array set stopping {}
    array set prefs {devInsecureLoopbackTls 1}
}

# Discover services: the gateway plus every worker:* alias in package.json.
proc ::pm::load {} {
    variable services
    variable order
    variable state
    array unset services
    array unset state
    set order {gateway}
    set services(gateway) [dict create label "Platform gateway" kind gateway \
        argv {node src/index.js} script src/index.js npm start]
    set pkg [::xa::json2dict [::xa::readFile [::xa::path package.json]]]
    set scripts [dict get $pkg scripts]
    foreach name [lsort [dict keys $scripts]] {
        if {![string match worker:* $name]} continue
        set argv [scriptArgv [dict get $scripts $name]]
        if {$argv eq ""} continue
        set id [string range $name 7 end]
        lappend order $id
        set services($id) [dict create label "$id worker" kind worker argv $argv \
            script [lindex $argv end] npm $name]
    }
    foreach id $order { set state($id) [dict create status unknown pid "" etime "" external 0] }
}

# "A=1 B=2 node path/to/x.js" -> {env A=1 B=2 node path/to/x.js}. Returns ""
# for anything needing a real shell (pipes, &&, quoting) — those are skipped.
proc ::pm::scriptArgv {cmd} {
    if {[regexp {[|&;<>()$`"'\\]} $cmd]} { return "" }
    set words [regexp -all -inline {\S+} $cmd]
    set envs {}
    while {[llength $words] && [regexp {^[A-Za-z_][A-Za-z0-9_]*=} [lindex $words 0]]} {
        lappend envs [lindex $words 0]
        set words [lrange $words 1 end]
    }
    if {[lindex $words 0] ne "node" || [llength $words] < 2} { return "" }
    if {[llength $envs]} { return [list env {*}$envs {*}$words] }
    return $words
}

proc ::pm::pidFile {id} { return [file join $::xa::rundir $id.pid] }
proc ::pm::logFile {id} { return [file join $::xa::rundir logs $id.log] }

proc ::pm::readPid {id} {
    set f [pidFile $id]
    if {![file exists $f]} { return "" }
    set p [string trim [::xa::readFile $f]]
    return [expr {[string is integer -strict $p] ? $p : ""}]
}

proc ::pm::gatewayPort {} {
    set p [::cfg::effective HTTPS_PORT]
    return [expr {[string is integer -strict $p] ? $p : 8443}]
}

# Full launch argv for a service, including the dev-only loopback TLS opt-out
# the gateway needs to accept its own self-signed cert (see local-infra notes).
proc ::pm::launchArgv {id} {
    variable services
    variable prefs
    set argv [dict get $services($id) argv]
    if {$id eq "gateway" && $prefs(devInsecureLoopbackTls)
        && [::cfg::effective NODE_ENV] ne "production"} {
        set argv [list env NODE_TLS_REJECT_UNAUTHORIZED=0 {*}$argv]
    }
    return $argv
}

proc ::pm::start {id} {
    variable state
    set st [dict get $state($id) status]
    if {$st in {running starting stopping}} {
        error "$id is already $st (pid [dict get $state($id) pid])"
    }
    if {$id eq "gateway" && [::cfg::effective CORTEX_ASYNC_ROLE] ne ""} {
        error "CORTEX_ASYNC_ROLE is set in .env — the gateway refuses to boot with it. Remove it first."
    }
    set log [logFile $id]
    set argv [launchArgv $id]
    set fh [open $log a]
    puts $fh "\n==== [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S}] start: [join $argv] ===="
    close $fh
    set inner "exec [join [lmap a $argv {::xa::shq $a}]] >> [::xa::shq $log] 2>&1 < /dev/null"
    set pid [string trim [exec sh -c "nohup sh -c [::xa::shq $inner] > /dev/null 2>&1 & echo \$!"]]
    ::xa::writeFile [pidFile $id] "$pid\n"
    dict set state($id) status starting
    dict set state($id) pid $pid
    dict set state($id) external 0
    ::ui::log "started $id (pid $pid) — log: [file tail $log]"
    return $pid
}

proc ::pm::alive {pid} {
    return [expr {$pid ne "" && ![catch {exec kill -0 $pid 2>/dev/null}]}]
}

# Graceful stop: SIGTERM the process (and its direct children, e.g. ffmpeg),
# wait up to 15s, then report. onDone is called with {id stoppedCleanly}.
proc ::pm::stop {id onDone} {
    variable state
    variable stopping
    set pid [dict get $state($id) pid]
    if {$pid eq "" || ![alive $pid]} {
        file delete -force [pidFile $id]
        dict set state($id) status stopped
        {*}$onDone $id 1
        return
    }
    catch {exec pkill -TERM -P $pid}
    catch {exec kill -TERM $pid}
    dict set state($id) status stopping
    ::ui::log "stopping $id (pid $pid, SIGTERM)…"
    set stopping($id) [after 500 [list ::pm::_waitStop $id $pid [clock milliseconds] $onDone]]
}

proc ::pm::_waitStop {id pid t0 onDone} {
    variable state
    variable stopping
    if {![alive $pid]} {
        unset -nocomplain stopping($id)
        if {[readPid $id] eq $pid} { file delete -force [pidFile $id] }
        dict set state($id) status stopped
        dict set state($id) pid ""
        ::ui::log "$id stopped"
        {*}$onDone $id 1
        return
    }
    if {[clock milliseconds] - $t0 > 15000} {
        unset -nocomplain stopping($id)
        {*}$onDone $id 0
        return
    }
    set stopping($id) [after 500 [list ::pm::_waitStop $id $pid $t0 $onDone]]
}

proc ::pm::kill9 {id} {
    variable state
    set pid [dict get $state($id) pid]
    if {$pid eq ""} return
    catch {exec pkill -KILL -P $pid}
    catch {exec kill -KILL $pid}
    file delete -force [pidFile $id]
    ::ui::log "$id force-killed (pid $pid)"
}

proc ::pm::restart {id onDone} {
    ::pm::stop $id [list ::pm::_restartAfterStop $onDone]
}

proc ::pm::_restartAfterStop {onDone id ok} {
    if {!$ok} { {*}$onDone $id 0 "did not stop within 15s"; return }
    if {[catch {::pm::start $id} err]} { {*}$onDone $id 0 $err; return }
    {*}$onDone $id 1 ""
}

# --- status polling ---------------------------------------------------------

# One async snapshot of the process table + the gateway's listening socket.
proc ::pm::refresh {onDone} {
    variable inflight
    if {[info exists inflight] && $inflight} return
    set inflight 1
    set port [gatewayPort]
    set cmd "ps -axo pid=,etime=,command=; echo @@LSOF@@; lsof -nP -iTCP:$port -sTCP:LISTEN -t 2>/dev/null; true"
    ::xa::run [list sh -c $cmd] [list ::pm::_refreshed $onDone] -timeout 8000
}

proc ::pm::_refreshed {onDone code out} {
    variable inflight
    set inflight 0
    variable services
    variable order
    variable state
    variable stopping
    set psPart $out
    set listeners {}
    # `string last`: this very sh -c command line (marker included) shows up
    # in the ps listing, so only the final marker is the real separator.
    set i [string last "@@LSOF@@" $out]
    if {$i >= 0} {
        set psPart [string range $out 0 [expr {$i - 1}]]
        set listeners [regexp -all -inline {\d+} [string range $out [expr {$i + 8}] end]]
    }
    set procs [dict create]
    foreach line [split $psPart \n] {
        if {[regexp {^\s*(\d+)\s+(\S+)\s+(.*)$} $line -> p et c]} {
            dict set procs $p [dict create etime $et cmd $c]
        }
    }
    foreach id $order {
        if {[info exists stopping($id)]} continue   ;# a stop owns this row
        set svc $services($id)
        set pid [readPid $id]
        set mine [expr {$pid ne "" && [dict exists $procs $pid]
            && [string first [dict get $svc script] [dict get $procs $pid cmd]] >= 0}]
        if {!$mine && $pid ne ""} { file delete -force [pidFile $id]; set pid "" }
        set st [dict create status stopped pid "" etime "" external 0]
        if {$id eq "gateway"} {
            if {$mine && $pid in $listeners} {
                set st [dict create status running pid $pid external 0]
            } elseif {$mine} {
                set st [dict create status starting pid $pid external 0]
            } elseif {[llength $listeners]} {
                set st [dict create status running pid [lindex $listeners 0] external 1]
            }
        } elseif {$mine} {
            set st [dict create status running pid $pid external 0]
        } else {
            foreach p [dict keys $procs] {
                if {[string match "*node*[dict get $svc script]*" [dict get $procs $p cmd]]
                    && [cwdOf $p] eq $::xa::root} {
                    set st [dict create status running pid $p external 1]
                    break
                }
            }
        }
        set p [dict get $st pid]
        dict set st etime [expr {$p ne "" && [dict exists $procs $p] ? [dict get $procs $p etime] : ""}]
        set state($id) $st
    }
    {*}$onDone
}

proc ::pm::cwdOf {pid} {
    variable cwdCache
    if {![info exists cwdCache($pid)]} {
        set cwdCache($pid) ""
        lassign [::xa::execq lsof -a -d cwd -p $pid -Fn] code out
        if {[regexp -line {^n(.+)$} $out -> cwd]} { set cwdCache($pid) [file normalize $cwd] }
    }
    return $cwdCache($pid)
}

proc ::pm::status {id} {
    variable state
    return [dict get $state($id) status]
}

proc ::pm::statusText {id} {
    variable state
    set s $state($id)
    set t [string totitle [dict get $s status]]
    if {[dict get $s pid] ne ""} { append t " (pid [dict get $s pid])" }
    if {[dict get $s external]} { append t " — external" }
    return $t
}

# Tail the last N bytes of a managed log.
proc ::pm::tail {id {bytes 65536}} {
    set f [logFile $id]
    if {![file exists $f]} { return "" }
    set fh [open $f r]
    fconfigure $fh -encoding utf-8
    catch {fconfigure $fh -profile replace}
    set size [file size $f]
    if {$size > $bytes} { seek $fh [expr {$size - $bytes}]; gets $fh }
    set data [read $fh]
    close $fh
    return $data
}
