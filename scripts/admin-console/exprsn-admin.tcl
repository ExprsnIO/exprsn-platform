#!/usr/bin/env wish
# Exprsn Platform Manager — Tcl/Tk administration console (TASK-082).
#
# An IIS-Manager-style GUI over the unified platform: start/stop/restart the
# gateway and workers, manage the Docker infrastructure, edit .env, flip module
# feature flags, and watch health, certificates, database tasks and logs.
#
#   npm run admin                  # via scripts/admin-console/launch.sh
#   wish scripts/admin-console/exprsn-admin.tcl ?--root <platform-checkout>?
#
# Needs Tk 8.6+ (Tk 9 for SVG icons) and tcllib's json package.
# See docs/runbooks/admin-console.md.

package require Tk 8.6-
if {[catch {package require json}]} {
    tk_messageBox -icon error -title "Missing tcllib" -message \
        "The tcllib 'json' package is required." -detail \
        "macOS: brew install tcl-tk (bundles tcllib)\nDebian/Ubuntu: apt install tcllib"
    exit 1
}

set here [file dirname [file normalize [info script]]]
foreach f {util envfile platform procmgr icons ui} {
    source -encoding utf-8 [file join $here lib $f.tcl]
}

::xa::fixPath

set root [file normalize [file join $here .. ..]]
for {set i 0} {$i < [llength $argv]} {incr i} {
    switch -- [lindex $argv $i] {
        --root { set root [lindex $argv [incr i]] }
        --page { set startPage [lindex $argv [incr i]] }
    }
}
if {[info exists ::env(EXPRSN_ROOT)] && $::env(EXPRSN_ROOT) ne ""} { set root $::env(EXPRSN_ROOT) }

if {[catch {::xa::setRoot $root} err]} {
    tk_messageBox -icon error -title "Exprsn Platform Manager" -message $err
    exit 1
}

::ui::build
::ui::boot
if {[info exists startPage]} { after 500 [list ::ui::go $startPage] }
