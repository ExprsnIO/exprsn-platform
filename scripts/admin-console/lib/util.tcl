# util.tcl — shared helpers for the Exprsn Platform Manager (TASK-082).
#
# Everything that shells out goes through here so the UI never blocks:
# `::xa::run` is a non-blocking pipe runner with a timeout watchdog (the Docker
# daemon on dev machines is known to hang — see docs/runbooks/admin-console.md).

namespace eval ::xa {
    variable root ""          ;# platform repo root (contains package.json)
    variable rundir ""        ;# <root>/.run — pidfiles + logs for managed processes
    variable jobseq 0
    variable jobs
    array set jobs {}
}

# Make Homebrew / /usr/local tools reachable when launched from Finder/Dock,
# where PATH is the bare launchd default.
proc ::xa::fixPath {} {
    set extra {/opt/homebrew/bin /usr/local/bin /usr/bin /bin /usr/sbin /sbin}
    set cur [expr {[info exists ::env(PATH)] ? [split $::env(PATH) :] : {}}]
    foreach p [lreverse $extra] {
        if {$p ni $cur} { set cur [linsert $cur 0 $p] }
    }
    set ::env(PATH) [join $cur :]
}

proc ::xa::setRoot {dir} {
    variable root
    variable rundir
    set dir [file normalize $dir]
    if {![file exists [file join $dir package.json]] ||
        ![file exists [file join $dir src modules registry.js]]} {
        error "$dir is not an Exprsn platform checkout (no src/modules/registry.js)"
    }
    set root $dir
    set rundir [file join $root .run]
    file mkdir [file join $rundir logs]
    cd $root
}

proc ::xa::path {args} {
    variable root
    return [file join $root {*}$args]
}

# POSIX single-quote a string for sh -c.
proc ::xa::shq {s} {
    return "'[string map {' '\\''} $s]'"
}

proc ::xa::readFile {path} {
    set fh [open $path r]
    fconfigure $fh -encoding utf-8
    catch {fconfigure $fh -profile replace}   ;# Tcl 9: don't die on bad bytes
    set data [read $fh]
    close $fh
    return $data
}

proc ::xa::writeFile {path data} {
    set fh [open $path w]
    fconfigure $fh -encoding utf-8 -translation lf
    puts -nonewline $fh $data
    close $fh
}

proc ::xa::have {cmd} {
    return [expr {[auto_execok $cmd] ne ""}]
}

# Synchronous exec for quick local commands (ps, kill, openssl). Returns
# {code output}; never throws.
proc ::xa::execq {args} {
    if {[catch {exec {*}$args </dev/null 2>@1} out opts]} {
        set ec [dict get $opts -errorcode]
        set code [expr {[lindex $ec 0] eq "CHILDSTATUS" ? [lindex $ec 2] : 1}]
        return [list $code $out]
    }
    return [list 0 $out]
}

# Non-blocking command runner.
#   argv    — command as a list (no shell)
#   onDone  — command prefix, called with {code output}
#   -line   — command prefix called per output line
#   -timeout ms — kill the job (and report code 124) if it outlives this
# Returns a job id.
proc ::xa::run {argv onDone args} {
    variable jobseq
    variable jobs
    set opt [dict merge {-line {} -timeout 0} $args]
    set fh [open |[concat $argv [list </dev/null 2>@1]] r]
    fconfigure $fh -blocking 0 -buffering line -encoding utf-8
    catch {fconfigure $fh -profile replace}
    set id [incr jobseq]
    set jobs($id) [dict create fh $fh out "" done $onDone line [dict get $opt -line] \
        timer "" timedout 0]
    if {[dict get $opt -timeout] > 0} {
        dict set jobs($id) timer [after [dict get $opt -timeout] [list ::xa::_timeout $id]]
    }
    fileevent $fh readable [list ::xa::_readable $id]
    return $id
}

proc ::xa::_readable {id} {
    variable jobs
    if {![info exists jobs($id)]} return
    set fh [dict get $jobs($id) fh]
    while {[gets $fh line] >= 0} {
        dict append jobs($id) out "$line\n"
        set cb [dict get $jobs($id) line]
        if {$cb ne ""} { catch {{*}$cb $line} }
    }
    if {![eof $fh]} return
    set job $jobs($id)
    unset jobs($id)
    after cancel [dict get $job timer]
    fconfigure $fh -blocking 1
    set code 0
    if {[catch {close $fh} err opts]} {
        set ec [dict get $opts -errorcode]
        set code [expr {[lindex $ec 0] eq "CHILDSTATUS" ? [lindex $ec 2] : 1}]
    }
    if {[dict get $job timedout]} { set code 124 }
    {*}[dict get $job done] $code [dict get $job out]
}

proc ::xa::_timeout {id} {
    variable jobs
    if {![info exists jobs($id)]} return
    dict set jobs($id) timedout 1
    dict append jobs($id) out "\n(timed out — process killed)\n"
    foreach p [pid [dict get $jobs($id) fh]] { catch {exec kill -9 $p} }
}

proc ::xa::busy {} {
    variable jobs
    return [array size jobs]
}

# --- JSON -------------------------------------------------------------------

proc ::xa::json2dict {text} {
    return [::json::json2dict $text]
}

# GET a URL with curl (Tcl has no built-in TLS); -k because the dev edge cert
# is self-signed. onDone receives {ok httpStatus body}.
proc ::xa::httpGet {url onDone {timeoutSec 6}} {
    set argv [list curl -sk --max-time $timeoutSec -H {Accept: application/json} \
        -w "\n%{http_code}" $url]
    run $argv [list ::xa::_httpDone $onDone] -timeout [expr {($timeoutSec + 2) * 1000}]
}

proc ::xa::_httpDone {onDone code out} {
    set out [string trimright $out "\n"]
    set nl [string last "\n" $out]
    set status [string range $out [expr {$nl + 1}] end]
    set body [string range $out 0 [expr {$nl - 1}]]
    if {$nl < 0} { set body ""; set status $out }
    set ok [expr {$code == 0 && [string is integer -strict $status] && $status > 0}]
    {*}$onDone $ok $status $body
}

# Open a URL or file with the desktop's default handler.
proc ::xa::openExternal {target} {
    switch -- $::tcl_platform(os) {
        Darwin  { set opener open }
        Windows { set opener {cmd /c start ""} }
        default { set opener xdg-open }
    }
    catch {exec {*}$opener $target &}
}

proc ::xa::fmtDuration {secs} {
    if {![string is integer -strict $secs]} { return "" }
    set d [expr {$secs / 86400}]; set h [expr {($secs % 86400) / 3600}]
    set m [expr {($secs % 3600) / 60}]; set s [expr {$secs % 60}]
    if {$d} { return "${d}d ${h}h" }
    if {$h} { return "${h}h ${m}m" }
    if {$m} { return "${m}m ${s}s" }
    return "${s}s"
}

proc ::xa::timestamp {} {
    return [clock format [clock seconds] -format %Y%m%d-%H%M%S]
}
