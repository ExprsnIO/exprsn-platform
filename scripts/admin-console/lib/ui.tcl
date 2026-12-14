# ui.tcl — the Exprsn Platform Manager window, modelled on IIS Manager:
#
#   ┌ toolbar: ◀ ▶  address-bar breadcrumb                         ⟳ ┐
#   ├ Connections ─┬ <node> Home / page ───────────────┬ Actions ─────┤
#   │ tree of      │ feature tiles grouped by area, or │ context verbs │
#   │ server/      │ a list/detail/editor page         │ (Start, Stop, │
#   │ gateway/...  │                                   │ Restart, …)   │
#   ├ Output ──────┴───────────────────────────────────┴───────────────┤
#   └ status bar ──────────────────────────────────────────────────────┘

namespace eval ::ui {
    variable current ""        ;# node id of the page on screen
    variable back {}
    variable fwd {}
    variable pageUpdate ""     ;# called after each status poll while page is up
    variable pageLeave ""      ;# called when navigating away
    variable actionsSpec ""
    variable lastHealth ""     ;# last parsed /health dict (or "")
    variable healthAt 0
    variable tasks             ;# label -> job id for running long tasks
    variable c                 ;# palette
    variable pollId ""
    variable dkTick 0
    variable cfgSection 0
    variable cfgFilter ""
    variable showSecrets 0
    variable logSource gateway
    variable logFollow 1
    variable gatewayWait ""
    variable cfgKeyWidget
    variable treeQuiet 0
    variable address ""
    variable statusMsg "Ready"
    variable statusRight ""
    variable logFilter ""
    array set tasks {}
    array set cfgKeyWidget {}
    array set c {}
}

# ---------------------------------------------------------------------------
# Look & feel
# ---------------------------------------------------------------------------
proc ::ui::palette {} {
    variable c
    set dark 0
    catch {set dark [::tk::unsupported::MacWindowStyle isdark .]}
    array set c [expr {$dark ? {
        link #6ea8ff muted #9ca3af head #e5e7eb ok #34d399 warn #fbbf24 bad #f87171
        info #22d3ee tileHover #2b3440 consoleBg #111827 consoleFg #e5e7eb dirty #fbbf24
    } : {
        link #0052cc muted #6b7280 head #1f2937 ok #059669 warn #b45309 bad #dc2626
        info #0891b2 tileHover #e8f0fe consoleBg #fbfbfd consoleFg #111827 dirty #b45309
    }}]
    set c(dark) $dark
}

proc ::ui::styles {} {
    variable c
    if {[tk windowingsystem] ne "aqua"} { catch {ttk::style theme use clam} }
    set base [font actual TkDefaultFont]
    font create XaTitle {*}$base -size 20 -weight bold
    font create XaH2 {*}$base -size 13 -weight bold
    font create XaBold {*}$base -weight bold
    font create XaSmall {*}$base -size [expr {max(9, [dict get $base -size] - 2)}]
    font create XaLink {*}$base
    font create XaLinkU {*}$base -underline 1
    ttk::style configure Muted.TLabel -foreground $c(muted)
    ttk::style configure Small.TLabel -foreground $c(muted) -font XaSmall
    ttk::style configure Title.TLabel -font XaTitle
    ttk::style configure H2.TLabel -font XaH2
    ttk::style configure Bold.TLabel -font XaBold
    ttk::style configure Link.TLabel -foreground $c(link) -font XaLink
    ttk::style configure LinkHover.TLabel -foreground $c(link) -font XaLinkU
    ttk::style configure LinkOff.TLabel -foreground $c(muted) -font XaLink
    ttk::style configure Tile.TLabel -padding {8 6} -anchor center -justify center
    ttk::style configure TileHover.TLabel -padding {8 6} -anchor center -justify center \
        -background $c(tileHover)
    foreach s {ok warn bad info} { ttk::style configure Status$s.TLabel -foreground $c($s) -font XaBold }
    ttk::style configure Dirty.TLabel -foreground $c(dirty) -font XaBold
    ttk::style configure Treeview -rowheight 22
}

# ---------------------------------------------------------------------------
# Window construction
# ---------------------------------------------------------------------------
proc ::ui::build {} {
    variable c
    palette
    styles
    wm title . "Exprsn Platform Manager"
    wm geometry . 1280x820
    wm minsize . 960 600
    if {[set ic [::icons::get server 64]] ne ""} { catch {wm iconphoto . -default $ic} }

    buildMenu

    # Toolbar / address bar
    ttk::frame .tb -padding {6 4}
    ttk::button .tb.back -text "◀" -width 3 -command ::ui::goBack -takefocus 0
    ttk::button .tb.fwd -text "▶" -width 3 -command ::ui::goForward -takefocus 0
    ttk::label .tb.addr -textvariable ::ui::address -padding {8 2} -relief sunken -anchor w
    ttk::button .tb.refresh -image [::icons::get refresh 16] -text Refresh -compound left \
        -command ::ui::refreshAll -takefocus 0
    pack .tb.back .tb.fwd -side left
    pack .tb.refresh -side right
    pack .tb.addr -side left -fill x -expand 1 -padx 6

    # Status bar
    ttk::frame .sb -padding {8 3}
    ttk::label .sb.msg -textvariable ::ui::statusMsg -anchor w
    ttk::label .sb.right -textvariable ::ui::statusRight -anchor e -style Muted.TLabel
    pack .sb.msg -side left -fill x -expand 1
    pack .sb.right -side right

    # Vertical split: workspace above, Output console below.
    ttk::panedwindow .vp -orient vertical
    ttk::panedwindow .hp -orient horizontal

    ttk::labelframe .conn -text " Connections " -padding 4
    ttk::treeview .conn.tree -show tree -selectmode browse -yscrollcommand {.conn.sy set}
    ttk::scrollbar .conn.sy -orient vertical -command {.conn.tree yview}
    pack .conn.sy -side right -fill y
    pack .conn.tree -side left -fill both -expand 1
    bind .conn.tree <<TreeviewSelect>> ::ui::onTreeSelect

    ttk::frame .main -padding {14 10}
    ttk::frame .main.hdr
    ttk::label .main.hdr.icon
    ttk::label .main.hdr.title -style Title.TLabel
    ttk::label .main.hdr.sub -style Muted.TLabel
    grid .main.hdr.icon -row 0 -column 0 -rowspan 2 -padx {0 10}
    grid .main.hdr.title -row 0 -column 1 -sticky w
    grid .main.hdr.sub -row 1 -column 1 -sticky w
    ttk::separator .main.sep
    ttk::frame .main.body
    pack .main.hdr -fill x
    pack .main.sep -fill x -pady 8
    pack .main.body -fill both -expand 1

    ttk::labelframe .act -text " Actions " -padding {10 6}
    ttk::frame .act.f
    pack .act.f -fill both -expand 1

    .hp add .conn -weight 0
    .hp add .main -weight 1
    .hp add .act -weight 0

    ttk::labelframe .out -text " Output " -padding 2
    text .out.t -height 7 -wrap word -font TkFixedFont -relief flat -borderwidth 0 \
        -yscrollcommand {.out.sy set} -background $c(consoleBg) -foreground $c(consoleFg) \
        -highlightthickness 0
    ttk::scrollbar .out.sy -orient vertical -command {.out.t yview}
    pack .out.sy -side right -fill y
    pack .out.t -fill both -expand 1
    .out.t tag configure cmd -foreground $c(link) -font XaBold
    .out.t tag configure err -foreground $c(bad)
    .out.t tag configure ok -foreground $c(ok)
    .out.t tag configure ts -foreground $c(muted)
    .out.t configure -state disabled

    .vp add .hp -weight 1
    .vp add .out -weight 0

    pack .tb -side top -fill x
    pack .sb -side bottom -fill x
    pack .vp -fill both -expand 1

    # Initial pane sizes can only be set once the panes have real geometry.
    bind .hp <Configure> ::ui::_initSashes

    set mod [expr {[tk windowingsystem] eq "aqua" ? "Command" : "Control"}]
    bind . <F5> ::ui::refreshAll
    bind . <$mod-r> ::ui::refreshAll
    bind . <$mod-s> {::ui::configApply}
    wm protocol . WM_DELETE_WINDOW ::ui::quit
    if {[tk windowingsystem] eq "aqua"} {
        proc ::tk::mac::Quit {} { ::ui::quit }
        proc ::tk::mac::ShowPreferences {} { ::ui::go feat:config }
    }
}

proc ::ui::_initSashes {} {
    if {[winfo width .hp] < 600 || [winfo height .vp] < 300} return
    bind .hp <Configure> {}
    .hp sashpos 0 260
    .hp sashpos 1 [expr {[winfo width .hp] - 270}]
    .vp sashpos 0 [expr {[winfo height .vp] - 140}]
}

proc ::ui::buildMenu {} {
    menu .mb
    . configure -menu .mb
    if {[tk windowingsystem] eq "aqua"} {
        menu .mb.apple -tearoff 0
        .mb add cascade -menu .mb.apple
        .mb.apple add command -label "About Exprsn Platform Manager" -command ::ui::about
    }
    menu .mb.file -tearoff 0
    .mb add cascade -label File -menu .mb.file
    .mb.file add command -label "Open Platform Folder…" -command ::ui::chooseRoot
    .mb.file add command -label "Open .env in Editor" -command {::xa::openExternal [::xa::path .env]}
    .mb.file add command -label "Reveal Platform Folder" -command {::xa::openExternal $::xa::root}
    if {[tk windowingsystem] ne "aqua"} {
        .mb.file add separator
        .mb.file add command -label Exit -command ::ui::quit
    }
    menu .mb.view -tearoff 0
    .mb add cascade -label View -menu .mb.view
    .mb.view add command -label Refresh -accelerator F5 -command ::ui::refreshAll
    .mb.view add separator
    foreach {lbl node} {"Server Home" server "Gateway" gateway "Modules" modules
                        "Workers" workers "Infrastructure" infra "Configuration Editor" feat:config
                        "Feature Flags" feat:flags "Health Monitor" feat:health
                        "TLS Certificates" feat:certs "Database" feat:db "Logs" feat:logs} {
        .mb.view add command -label $lbl -command [list ::ui::go $node]
    }
    .mb.view add separator
    .mb.view add command -label "Clear Output" -command ::ui::clearOutput
    menu .mb.action -tearoff 0
    .mb add cascade -label Action -menu .mb.action
    .mb.action add command -label "Start Gateway" -command {::ui::svcStart gateway}
    .mb.action add command -label "Stop Gateway" -command {::ui::svcStop gateway}
    .mb.action add command -label "Restart Gateway" -command {::ui::svcRestart gateway}
    .mb.action add separator
    .mb.action add command -label "Start Platform (infra + gateway)" -command ::ui::startPlatform
    .mb.action add command -label "Stop Gateway + Workers" -command ::ui::stopPlatform
    .mb.action add separator
    .mb.action add checkbutton -label "Dev: accept self-signed loopback TLS" \
        -variable ::pm::prefs(devInsecureLoopbackTls)
    menu .mb.help -tearoff 0
    .mb add cascade -label Help -menu .mb.help
    .mb.help add command -label "Admin Console Runbook" \
        -command {::xa::openExternal [::xa::path docs runbooks admin-console.md]}
    .mb.help add command -label "STATUS.md (punch list)" -command {::xa::openExternal [::xa::path STATUS.md]}
    .mb.help add command -label "API_SURFACE.md" -command {::xa::openExternal [::xa::path API_SURFACE.md]}
    if {[tk windowingsystem] ne "aqua"} {
        .mb.help add separator
        .mb.help add command -label About -command ::ui::about
    }
}

proc ::ui::about {} {
    tk_messageBox -parent . -title "About" -icon info -message "Exprsn Platform Manager" -detail \
"A Tcl/Tk administration console for the unified Exprsn platform.

Platform: $::xa::root
Tcl/Tk: [info patchlevel]

Processes started here run detached — they keep running after this window closes. Pidfiles and logs live in .run/."
}

proc ::ui::chooseRoot {} {
    set d [tk_chooseDirectory -parent . -initialdir $::xa::root -title "Exprsn platform checkout"]
    if {$d eq ""} return
    if {[catch {::xa::setRoot $d} err]} {
        tk_messageBox -parent . -icon error -title "Not a platform folder" -message $err
        return
    }
    ::ui::boot
}

proc ::ui::quit {} {
    if {[dict size [::cfg::changes]]} {
        set a [tk_messageBox -parent . -icon warning -type yesnocancel -title "Unsaved changes" \
            -message "Apply your configuration changes before quitting?"]
        if {$a eq "cancel"} return
        if {$a eq "yes" && ![configApply 0]} return
    }
    exit 0
}

# ---------------------------------------------------------------------------
# Output console + status bar
# ---------------------------------------------------------------------------
proc ::ui::log {msg {tag ""}} {
    if {![winfo exists .out.t]} { puts $msg; return }
    .out.t configure -state normal
    .out.t insert end "[clock format [clock seconds] -format %H:%M:%S] " ts "$msg\n" $tag
    if {[.out.t count -lines 1.0 end] > 5000} { .out.t delete 1.0 1000.0 }
    .out.t see end
    .out.t configure -state disabled
}

proc ::ui::stripAnsi {s} {
    regsub -all {\x1b\[[0-9;?]*[A-Za-z]} $s {} s
    return $s
}

proc ::ui::logLine {line} {
    set line [stripAnsi $line]
    set tag ""
    if {[regexp -nocase {\m(error|err!|failed|fatal|exception)\M} $line]} { set tag err }
    log "  $line" $tag
}

proc ::ui::clearOutput {} {
    .out.t configure -state normal
    .out.t delete 1.0 end
    .out.t configure -state disabled
}

proc ::ui::status {msg} { set ::ui::statusMsg $msg }

# Run a long task (npm script, docker compose …) streaming into Output.
proc ::ui::runTask {label argv {onDone ""} {timeout 0}} {
    variable tasks
    if {[info exists tasks($label)]} {
        status "$label is already running"
        return
    }
    log "\$ [join $argv]" cmd
    status "$label…"
    set tasks($label) [::xa::run $argv [list ::ui::_taskDone $label $onDone] \
        -line ::ui::logLine -timeout $timeout]
    refreshActions
}

proc ::ui::_taskDone {label onDone code out} {
    variable tasks
    unset -nocomplain tasks($label)
    if {$code == 0} {
        log "$label — done" ok
        status "$label — done"
    } else {
        log "$label — failed (exit $code)" err
        status "$label — failed (exit $code)"
    }
    if {$onDone ne ""} { {*}$onDone $code $out }
    refreshActions
    pollNow
}

proc ::ui::taskRunning {label} {
    variable tasks
    return [info exists tasks($label)]
}

# ---------------------------------------------------------------------------
# Connections tree
# ---------------------------------------------------------------------------
proc ::ui::buildTree {} {
    variable treeQuiet
    set t .conn.tree
    set open {}
    foreach n {gateway modules workers infra} {
        if {[$t exists $n] && [$t item $n -open]} { lappend open $n }
    }
    set treeQuiet 1
    $t delete [$t children {}]
    set host [info hostname]
    $t insert {} end -id server -text " $host (exprsn-platform)" -image [::icons::get server] -open 1
    $t insert server end -id gateway -text " Gateway" -image [::icons::get gateway] -open 1
    $t insert gateway end -id modules -text " Modules" -image [::icons::get folder] -open 0
    foreach m $::reg::modules {
        set n [dict get $m name]
        $t insert modules end -id mod:$n -text " $n"
    }
    $t insert server end -id workers -text " Workers" -image [::icons::get folder] -open 0
    foreach id $::pm::order {
        if {$id eq "gateway"} continue
        $t insert workers end -id wk:$id -text " $id"
    }
    $t insert server end -id infra -text " Infrastructure" -image [::icons::get folder] -open 0
    foreach s $::dk::services { $t insert infra end -id dk:$s -text " $s" }
    foreach n $open { $t item $n -open 1 }
    if {$::ui::current ne "" && [$t exists $::ui::current]} {
        $t selection set $::ui::current
        $t see $::ui::current
    }
    updateTree
    after idle {set ::ui::treeQuiet 0}
}

proc ::ui::updateTree {} {
    set t .conn.tree
    if {![$t exists server]} return
    set g $::pm::state(gateway)
    $t item gateway -image [::icons::get [::icons::dot [dict get $g status] [dict get $g external]]] \
        -text " Gateway  :[::pm::gatewayPort]"
    foreach m $::reg::modules {
        set n [dict get $m name]
        $t item mod:$n -image [::icons::get [expr {[::reg::enabled $n] ? "module" : "moduleoff"}]]
    }
    set up 0
    foreach id $::pm::order {
        if {$id eq "gateway" || ![$t exists wk:$id]} continue
        set s $::pm::state($id)
        if {[dict get $s status] eq "running"} { incr up }
        $t item wk:$id -image [::icons::get [::icons::dot [dict get $s status] [dict get $s external]]]
    }
    $t item workers -text " Workers  ($up/[expr {[llength $::pm::order] - 1}])"
    set running 0
    foreach s $::dk::services {
        if {![$t exists dk:$s]} { $t insert infra end -id dk:$s -text " $s" }
        set st [::dk::stateOf $s]
        if {$st eq "running"} { incr running }
        set h ""
        if {[info exists ::dk::state($s)]} { set h [dict get $::dk::state($s) health] }
        $t item dk:$s -image [::icons::get [::icons::dot [expr {$h eq "unhealthy" ? "unhealthy" : $st}]]]
    }
    set dtxt [expr {$::dk::daemon eq "up" ? "$running/[llength $::dk::services]" : $::dk::daemon}]
    $t item infra -text " Infrastructure  ($dtxt)"
}

proc ::ui::onTreeSelect {} {
    if {$::ui::treeQuiet} return
    set sel [.conn.tree selection]
    if {$sel ne "" && $sel ne $::ui::current} { go $sel }
}

# ---------------------------------------------------------------------------
# Navigation
# ---------------------------------------------------------------------------
proc ::ui::go {node {push 1}} {
    variable current
    variable back
    variable fwd
    variable pageUpdate
    variable pageLeave
    if {$pageLeave ne ""} { catch {{*}$pageLeave} }
    if {$push && $current ne "" && $current ne $node} {
        lappend back $current
        set fwd {}
    }
    set current $node
    set pageUpdate ""
    set pageLeave ""
    set ::ui::treeQuiet 1
    if {[.conn.tree exists $node]} {
        .conn.tree selection set $node
        .conn.tree see $node
    } else {
        .conn.tree selection set {}
    }
    after idle {set ::ui::treeQuiet 0}
    foreach w [winfo children .main.body] { destroy $w }
    set ::ui::address [crumbs $node]
    if {[catch {page $node} err]} {
        log "page $node failed: $err" err
        puts stderr $::errorInfo
    }
    refreshActions
    .tb.back state [expr {[llength $back] ? "!disabled" : "disabled"}]
    .tb.fwd state [expr {[llength $fwd] ? "!disabled" : "disabled"}]
}

proc ::ui::goBack {} {
    variable back
    variable fwd
    variable current
    if {![llength $back]} return
    lappend fwd $current
    set n [lindex $back end]
    set back [lrange $back 0 end-1]
    go $n 0
}

proc ::ui::goForward {} {
    variable back
    variable fwd
    variable current
    if {![llength $fwd]} return
    lappend back $current
    set n [lindex $fwd end]
    set fwd [lrange $fwd 0 end-1]
    go $n 0
}

proc ::ui::crumbs {node} {
    set host [info hostname]
    set parts [list $host]
    switch -glob -- $node {
        gateway  { lappend parts Gateway }
        modules  { lappend parts Gateway Modules }
        mod:*    { lappend parts Gateway Modules [string range $node 4 end] }
        workers  { lappend parts Workers }
        wk:*     { lappend parts Workers [string range $node 3 end] }
        infra    { lappend parts Infrastructure }
        dk:*     { lappend parts Infrastructure [string range $node 3 end] }
        feat:*   { lappend parts [featureTitle [string range $node 5 end]] }
    }
    return [join $parts "  ▸  "]
}

proc ::ui::featureTitle {f} {
    return [dict get {config "Configuration Editor" flags "Feature Flags" health "Health Monitor"
        certs "TLS Certificates" db "Database" logs "Logs"} $f]
}

proc ::ui::header {icon title sub} {
    .main.hdr.icon configure -image [::icons::get $icon 40]
    .main.hdr.title configure -text $title
    .main.hdr.sub configure -text $sub
}

proc ::ui::page {node} {
    switch -glob -- $node {
        server   pageServer
        gateway  pageGateway
        modules  pageModules
        mod:*    { pageModule [string range $node 4 end] }
        workers  pageWorkers
        wk:*     { pageWorker [string range $node 3 end] }
        infra    pageInfra
        dk:*     { pageContainer [string range $node 3 end] }
        feat:config pageConfig
        feat:flags  pageFlags
        feat:health pageHealth
        feat:certs  pageCerts
        feat:db     pageDb
        feat:logs   pageLogs
    }
}

# ---------------------------------------------------------------------------
# Actions pane — rebuilt from a spec; only redrawn when the spec changes.
#   spec: list of {sectionTitle {{icon label command ?enabled?} ...}}
# ---------------------------------------------------------------------------
proc ::ui::refreshActions {} {
    variable current
    variable actionsSpec
    if {$current eq ""} return
    set spec [actionsFor $current]
    if {$spec eq $actionsSpec} return
    set actionsSpec $spec
    set f .act.f
    foreach w [winfo children $f] { destroy $w }
    set i 0
    foreach {title items} $spec {
        ttk::label $f.h$i -text $title -style Bold.TLabel
        pack $f.h$i -anchor w -pady [expr {$i ? {12 3} : {2 3}}]
        set j 0
        foreach it $items {
            lassign $it icon label cmd enabled
            if {$enabled eq ""} { set enabled 1 }
            set w $f.a${i}_$j
            ttk::label $w -text " $label" -image [::icons::get $icon 16] -compound left \
                -style [expr {$enabled ? "Link.TLabel" : "LinkOff.TLabel"}] -cursor \
                [expr {$enabled ? "hand2" : ""}]
            if {$enabled} {
                bind $w <Enter> [list $w configure -style LinkHover.TLabel]
                bind $w <Leave> [list $w configure -style Link.TLabel]
                bind $w <ButtonRelease-1> [list after idle $cmd]
            }
            pack $w -anchor w -padx {6 0} -pady 2
            incr j
        }
        incr i
    }
}

proc ::ui::svcActions {id} {
    set st [::pm::status $id]
    set busy [expr {$st in {starting stopping}}]
    return [list \
        [list start   Start   [list ::ui::svcStart $id]   [expr {$st eq "stopped"}]] \
        [list stop    Stop    [list ::ui::svcStop $id]    [expr {$st in {running starting}}]] \
        [list restart Restart [list ::ui::svcRestart $id] [expr {$st eq "running" && !$busy}]]]
}

proc ::ui::actionsFor {node} {
    set port [::pm::gatewayPort]
    set gwUp [expr {[::pm::status gateway] eq "running"}]
    set help [list "Help" [list [list help "Admin console runbook" \
        {::xa::openExternal [::xa::path docs runbooks admin-console.md]}]]]
    switch -glob -- $node {
        server {
            return [list \
                "Manage Platform" [list \
                    [list start "Start platform (infra + gateway)" ::ui::startPlatform \
                        [expr {![taskRunning "Start core infrastructure"]}]] \
                    [list stop "Stop gateway + workers" ::ui::stopPlatform] \
                    [list restart "Restart gateway" {::ui::svcRestart gateway} $gwUp]] \
                "Browse" [list \
                    [list browse "Browse https://localhost:$port/health" \
                        [list ::xa::openExternal "https://localhost:$port/health"]] \
                    [list browse "Browse web app (nginx :443)" {::xa::openExternal https://localhost/}]] \
                "Configure" [list \
                    [list config "Configuration Editor" {::ui::go feat:config}] \
                    [list edit "Open .env in editor" {::xa::openExternal [::xa::path .env]}] \
                    [list folder "Reveal platform folder" {::xa::openExternal $::xa::root}]] \
                {*}$help]
        }
        gateway {
            return [list \
                "Manage Gateway" [svcActions gateway] \
                "Browse Gateway" [list \
                    [list browse "Browse *:$port (https) /health" \
                        [list ::xa::openExternal "https://localhost:$port/health"]] \
                    [list browse "Browse /metrics" [list ::xa::openExternal "https://localhost:$port/metrics"]]] \
                "Configure" [list \
                    [list config "Configuration Editor" {::ui::go feat:config}] \
                    [list flag "Feature Flags" {::ui::go feat:flags}] \
                    [list cert "TLS Certificates" {::ui::go feat:certs}] \
                    [list logs "View gateway log" {::ui::showLog gateway}]] \
                {*}$help]
        }
        modules {
            return [list "Modules" [list \
                [list module "Open selected module" ::ui::modulesOpenSel] \
                [list flag "Feature Flags" {::ui::go feat:flags}] \
                [list restart "Restart gateway" {::ui::svcRestart gateway} $gwUp]] {*}$help]
        }
        mod:* {
            set n [string range $node 4 end]
            set m [::reg::get $n]
            set items [list [list browse "Browse $n ([dict get $m prefix])" \
                [list ::xa::openExternal "https://localhost:$port[dict get $m prefix]/"] $gwUp]]
            if {[dict get $m flag] ne ""} {
                if {[::reg::enabled $n]} {
                    lappend items [list stop "Disable module" [list ::ui::moduleToggle $n false]]
                } else {
                    lappend items [list start "Enable module" [list ::ui::moduleToggle $n true]]
                }
            }
            return [list "Module" $items "Configure" [list \
                [list config "Edit $n settings" [list ::ui::configSearch $n]] \
                [list folder "Reveal source folder" \
                    [list ::xa::openExternal [file dirname [file normalize [::xa::path src modules [dict get $m entry]]]]]]] \
                "Gateway" [svcActions gateway] {*}$help]
        }
        workers {
            set sel [workersSel]
            set items [expr {$sel eq "" ? {} : [svcActions $sel]}]
            return [list \
                [expr {$sel eq "" ? "Selected worker" : "Worker: $sel"}] $items \
                "All Workers" [list \
                    [list start "Start all workers" ::ui::workersStartAll] \
                    [list stop "Stop all workers" ::ui::workersStopAll]] {*}$help]
        }
        wk:* {
            set id [string range $node 3 end]
            return [list "Manage Worker" [svcActions $id] "Logs" [list \
                [list logs "Open log file" [list ::xa::openExternal [::pm::logFile $id]]] \
                [list cancel "Clear log file" [list ::ui::clearLog $id]]] {*}$help]
        }
        infra {
            set sel [infraSel]
            set items {}
            if {$sel ne ""} { set items [dkActions $sel] }
            return [list \
                [expr {$sel eq "" ? "Selected service" : "Service: $sel"}] $items \
                "All Services" [list \
                    [list start "Start core services" {::ui::dkAll up-core}] \
                    [list start "Start all (extras + optional)" {::ui::dkAll up-all}] \
                    [list stop "Stop all services" {::ui::dkAll stop}]] \
                "Docker" [list [list container "Open Docker Desktop" {catch {exec open -a Docker}}]] \
                {*}$help]
        }
        dk:* {
            set s [string range $node 3 end]
            return [list "Manage Service" [dkActions $s] "Logs" [list \
                [list refresh "Reload logs" [list ::ui::containerLogs $s]]] {*}$help]
        }
        feat:config {
            set n [dict size [::cfg::changes]]
            return [list "Configuration" [list \
                [list apply "Apply ($n pending)" {::ui::configApply} [expr {$n > 0}]] \
                [list cancel "Cancel" {::ui::configRevert} [expr {$n > 0}]] \
                [list key "[expr {$::ui::showSecrets ? {Hide} : {Show}}] secrets" ::ui::toggleSecrets] \
                [list edit "Open .env in editor" {::xa::openExternal [::xa::path .env]}] \
                [list refresh "Reload from disk" ::ui::configReload]] \
                "Gateway" [svcActions gateway] {*}$help]
        }
        feat:flags {
            set n [dict size [::cfg::changes]]
            return [list "Feature Flags" [list \
                [list apply "Apply ($n pending)" {::ui::configApply} [expr {$n > 0}]] \
                [list cancel "Cancel" {::ui::configRevert} [expr {$n > 0}]]] \
                "Gateway" [svcActions gateway] {*}$help]
        }
        feat:health {
            return [list "Health" [list \
                [list refresh "Refresh now" ::ui::healthFetch $gwUp] \
                [list browse "Open live dashboard" [list ::xa::openExternal "https://localhost:$port/health"]]] \
                "Gateway" [svcActions gateway] {*}$help]
        }
        feat:certs {
            return [list "Certificates" [list \
                [list cert "Regenerate dev certificate" ::ui::certRegen [expr {![taskRunning "Generate dev certificate"]}]] \
                [list key "Generate dev PKI" ::ui::pkiGen [expr {![taskRunning "Generate dev PKI"]}]] \
                [list folder "Reveal certs folder" {::xa::openExternal [::xa::path certs]}]] \
                "Gateway" [svcActions gateway] {*}$help]
        }
        feat:db {
            set items {}
            foreach {label script confirm} [dbTasks] {
                lappend items [list db $label [list ::ui::dbRun $label $script $confirm] \
                    [expr {![taskRunning $label]}]]
            }
            return [list "Database" $items {*}$help]
        }
        feat:logs {
            return [list "Logs" [list \
                [list refresh "Reload" ::ui::logsReload] \
                [list cancel "Clear view" {catch {.main.body.txt.t delete 1.0 end}}] \
                [list logs "Open log file" ::ui::logsOpenFile]] {*}$help]
        }
    }
    return {}
}

# ---------------------------------------------------------------------------
# Generic widgets
# ---------------------------------------------------------------------------

# Feature tiles grouped by area, IIS "Features View" style.
proc ::ui::tiles {parent groups} {
    set r 0
    foreach {area items} $groups {
        ttk::label $parent.g$r -text $area -style H2.TLabel
        grid $parent.g$r -row $r -column 0 -columnspan 6 -sticky w -pady {6 2}
        incr r
        ttk::separator $parent.s$r
        grid $parent.s$r -row $r -column 0 -columnspan 6 -sticky ew -pady {0 6}
        incr r
        set col 0
        foreach {icon label node} $items {
            set w $parent.t[string map {: _} $node]
            ttk::label $w -text $label -image [::icons::get $icon 40] -compound top \
                -style Tile.TLabel -width 12 -cursor hand2
            bind $w <Enter> [list $w configure -style TileHover.TLabel]
            bind $w <Leave> [list $w configure -style Tile.TLabel]
            bind $w <ButtonRelease-1> [list after idle [list ::ui::go $node]]
            grid $w -row $r -column $col -padx 4 -pady 4 -sticky nsew
            if {[incr col] >= 5} { set col 0; incr r }
        }
        if {$col} { incr r }
    }
}

# Key/value property grid; values may be "-style X" tagged via {text style}.
proc ::ui::props {parent rows} {
    ttk::frame $parent
    set r 0
    foreach {k v} $rows {
        set style ""
        if {![catch {llength $v} len] && $len == 2 && [string match *.TLabel [lindex $v 1]]} {
            lassign $v v style
        }
        ttk::label $parent.k$r -text "$k" -style Muted.TLabel
        ttk::label $parent.v$r -text $v -wraplength 620 -justify left
        if {$style ne ""} { $parent.v$r configure -style $style }
        grid $parent.k$r -row $r -column 0 -sticky nw -padx {0 16} -pady 2
        grid $parent.v$r -row $r -column 1 -sticky nw -pady 2
        incr r
    }
    return $parent
}

proc ::ui::statusStyle {status} {
    switch -- $status {
        running - ok - up - healthy { return Statusok.TLabel }
        starting - stopping - degraded - restarting { return Statuswarn.TLabel }
        down - unhealthy - dead - exited { return Statusbad.TLabel }
        default { return Muted.TLabel }
    }
}

# Treeview list with headings; columns = {id title width ?anchor?}.
proc ::ui::table {path columns {height 14}} {
    ttk::frame $path
    set ids [lmap c $columns {lindex $c 0}]
    ttk::treeview $path.tv -columns [lrange $ids 1 end] -height $height \
        -selectmode browse -yscrollcommand [list $path.sy set]
    ttk::scrollbar $path.sy -orient vertical -command [list $path.tv yview]
    foreach c $columns {
        lassign $c id title width anchor
        if {$anchor eq ""} { set anchor w }
        set col [expr {$id eq [lindex $ids 0] ? "#0" : $id}]
        $path.tv heading $col -text $title -anchor w
        $path.tv column $col -width $width -anchor $anchor -stretch [expr {$width > 200}]
    }
    pack $path.sy -side right -fill y
    pack $path.tv -fill both -expand 1
    return $path.tv
}

# Read-only scrolling text (logs, cert dumps).
proc ::ui::textBox {path {height 18}} {
    variable c
    ttk::frame $path
    text $path.t -height $height -wrap none -font TkFixedFont -relief flat -borderwidth 1 \
        -background $c(consoleBg) -foreground $c(consoleFg) -highlightthickness 0 \
        -yscrollcommand [list $path.sy set] -xscrollcommand [list $path.sx set]
    ttk::scrollbar $path.sy -orient vertical -command [list $path.t yview]
    ttk::scrollbar $path.sx -orient horizontal -command [list $path.t xview]
    $path.t tag configure err -foreground $c(bad)
    $path.t tag configure warn -foreground $c(warn)
    $path.t tag configure muted -foreground $c(muted)
    grid $path.t -row 0 -column 0 -sticky nsew
    grid $path.sy -row 0 -column 1 -sticky ns
    grid $path.sx -row 1 -column 0 -sticky ew
    grid rowconfigure $path 0 -weight 1
    grid columnconfigure $path 0 -weight 1
    return $path.t
}

proc ::ui::setText {t data {keepView 0}} {
    if {![winfo exists $t]} return
    set atEnd [expr {[lindex [$t yview] 1] >= 0.999}]
    $t configure -state normal
    $t delete 1.0 end
    foreach line [split [stripAnsi $data] \n] {
        set tag ""
        if {[regexp -nocase {\m(error|fatal|exception|err!)\M|"level":"error"} $line]} {
            set tag err
        } elseif {[regexp -nocase {\mwarn(ing)?\M|"level":"warn"} $line]} {
            set tag warn
        } elseif {[string match "====*" $line]} {
            set tag muted
        }
        $t insert end "$line\n" $tag
    }
    if {!$keepView || $atEnd} { $t see end }
    $t configure -state disabled
}

# Scrollable frame (canvas-hosted) for long forms.
proc ::ui::scrollFrame {path} {
    ttk::frame $path
    canvas $path.c -highlightthickness 0 -borderwidth 0 -yscrollcommand [list $path.sy set]
    catch {$path.c configure -background [ttk::style lookup TFrame -background]}
    ttk::scrollbar $path.sy -orient vertical -command [list $path.c yview]
    ttk::frame $path.c.f
    $path.c create window 0 0 -window $path.c.f -anchor nw -tags inner
    bind $path.c.f <Configure> [list $path.c configure -scrollregion [list 0 0 0 %h]]
    bind $path.c <Configure> [list $path.c itemconfigure inner -width %w]
    pack $path.sy -side right -fill y
    pack $path.c -side left -fill both -expand 1
    bind $path.c <Enter> [list ::ui::_wheelTarget $path.c]
    return $path.c.f
}

proc ::ui::_wheelTarget {canvas} {
    bind all <MouseWheel> [list ::ui::_wheel $canvas %D]
    bind all <Shift-MouseWheel> {}
}

proc ::ui::_wheel {canvas d} {
    if {![winfo exists $canvas]} { bind all <MouseWheel> {}; return }
    set w [winfo containing {*}[winfo pointerxy .]]
    if {$w eq "" || ![string match $canvas* $w]} return
    if {[tk windowingsystem] eq "aqua"} {
        $canvas yview scroll [expr {-$d}] units
    } else {
        $canvas yview scroll [expr {-$d / 120}] units
    }
}

# ---------------------------------------------------------------------------
# Pages
# ---------------------------------------------------------------------------
proc ::ui::pageServer {} {
    header server "[info hostname] Home" "Exprsn platform at $::xa::root"
    set b .main.body
    ttk::frame $b.sum
    pack $b.sum -fill x -pady {0 6}
    ttk::label $b.sum.gw
    ttk::label $b.sum.wk -style Muted.TLabel
    ttk::label $b.sum.dk -style Muted.TLabel
    pack $b.sum.gw $b.sum.wk $b.sum.dk -side left -padx {0 18}
    ttk::frame $b.tiles
    pack $b.tiles -fill both -expand 1 -anchor nw
    tiles $b.tiles {
        "Platform" {
            gateway "Gateway" gateway
            module "Modules" modules
            config "Configuration\nEditor" feat:config
            flag "Feature\nFlags" feat:flags
            cert "TLS\nCertificates" feat:certs
        }
        "Management" {
            health "Health\nMonitor" feat:health
            worker "Workers" workers
            container "Infrastructure" infra
            db "Database" feat:db
            logs "Logs" feat:logs
        }
    }
    set ::ui::pageUpdate ::ui::updateServer
    updateServer
}

proc ::ui::updateServer {} {
    set b .main.body.sum
    if {![winfo exists $b]} return
    set st [::pm::status gateway]
    $b.gw configure -text "Gateway: [::pm::statusText gateway]" -style [statusStyle $st]
    set up 0
    foreach id $::pm::order { if {$id ne "gateway" && [::pm::status $id] eq "running"} { incr up } }
    $b.wk configure -text "Workers running: $up of [expr {[llength $::pm::order] - 1}]"
    set run 0
    foreach s $::dk::services { if {[::dk::stateOf $s] eq "running"} { incr run } }
    $b.dk configure -text [expr {$::dk::daemon eq "up"
        ? "Containers running: $run of [llength $::dk::services]"
        : "Docker: $::dk::daemon"}]
}

proc ::ui::pageGateway {} {
    header gateway "Gateway" "Single HTTPS edge — all [llength $::reg::modules] modules mounted in one process"
    set b .main.body
    ttk::frame $b.p
    pack $b.p -fill x
    set ::ui::pageUpdate ::ui::updateGateway
    ttk::checkbutton $b.tls -text "Dev only: start with NODE_TLS_REJECT_UNAUTHORIZED=0 (self-signed CA loopback; ignored in production)" \
        -variable ::pm::prefs(devInsecureLoopbackTls)
    pack $b.tls -anchor w -pady {8 4}
    if {[::cfg::effective CA_BASE_URL] ni [list "https://localhost:[::pm::gatewayPort]/ca" \
            "https://127.0.0.1:[::pm::gatewayPort]/ca"]} {
        ttk::label $b.warn -style Statuswarn.TLabel -wraplength 700 -text \
            "CA_BASE_URL is \"[::cfg::effective CA_BASE_URL]\". Point it at the in-process gateway (https://localhost:[::pm::gatewayPort]/ca) or token validation fails platform-wide with CA_UNAVAILABLE (BUG-036/037)."
        pack $b.warn -anchor w -pady 4
    }
    ttk::frame $b.tiles
    pack $b.tiles -fill both -expand 1 -anchor nw -pady {8 0}
    tiles $b.tiles {
        "Gateway Features" {
            module "Modules" modules
            config "Configuration\nEditor" feat:config
            flag "Feature\nFlags" feat:flags
            cert "TLS\nCertificates" feat:certs
            health "Health\nMonitor" feat:health
            logs "Logs" feat:logs
        }
    }
    updateGateway
}

proc ::ui::updateGateway {} {
    set b .main.body
    if {![winfo exists $b.p]} return
    destroy $b.p.g
    set s $::pm::state(gateway)
    set port [::pm::gatewayPort]
    set st [dict get $s status]
    props $b.p.g [list \
        Status [list [::pm::statusText gateway] [statusStyle $st]] \
        Uptime [dict get $s etime] \
        Binding "https  *:$port  ([::cfg::effective PUBLIC_HOST])" \
        "HTTP redirect" [expr {[::cfg::effective HTTP_REDIRECT_PORT] in {"" 0} ? "off" : ":[::cfg::effective HTTP_REDIRECT_PORT] → https"}] \
        Environment [::cfg::effective NODE_ENV] \
        "TLS certificate" [::cfg::effective TLS_CERT_PATH] \
        Database "[::cfg::effective DB_USER]@[::cfg::effective DB_HOST]:[::cfg::effective DB_PORT]/[::cfg::effective DB_NAME]" \
        Redis "[::cfg::effective REDIS_HOST]:[::cfg::effective REDIS_PORT]" \
        "Log file" [expr {[dict get $s external] ? "(external process — not captured)" : [::pm::logFile gateway]}]]
    pack $b.p.g -anchor w
}

proc ::ui::pageModules {} {
    header module "Modules" "Canonical list from src/modules/registry.js — each mounted at its prefix on the one gateway"
    set tv [table .main.body.list {
        {name Module 110} {prefix Prefix 90} {schema Schema 90}
        {sockets "Socket.IO" 150} {flag "Feature flag" 175} {state State 80}
        {about Description 240}
    } 16]
    pack .main.body.list -fill both -expand 1
    foreach m $::reg::modules {
        set n [dict get $m name]
        $tv insert {} end -id $n -text " $n" -image [::icons::get module]
    }
    bind $tv <Double-1> ::ui::modulesOpenSel
    bind $tv <Return> ::ui::modulesOpenSel
    ttk::label .main.body.note -style Small.TLabel -wraplength 760 -justify left -text \
        "Modules are in-process: they start and stop with the gateway. Flag-gated modules (plugins, lowcode, cortex) load inert until their flag is true; toggling one rewrites .env and needs a gateway restart."
    pack .main.body.note -anchor w -pady {8 0}
    set ::ui::pageUpdate ::ui::updateModules
    updateModules
}

proc ::ui::updateModules {} {
    set tv .main.body.list.tv
    if {![winfo exists $tv]} return
    set mounted {}
    if {$::ui::lastHealth ne "" && [dict exists $::ui::lastHealth modules]} {
        set mounted [lmap m [dict get $::ui::lastHealth modules] {dict get $m name}]
    }
    set gwUp [expr {[::pm::status gateway] eq "running"}]
    foreach m $::reg::modules {
        set n [dict get $m name]
        set en [::reg::enabled $n]
        set flag [dict get $m flag]
        set state [expr {!$en ? "Disabled" : ($gwUp ? ($mounted eq "" || $n in $mounted ? "Started" : "Not mounted") : "Stopped")}]
        $tv item $n -image [::icons::get [expr {$en ? "module" : "moduleoff"}]] -values [list \
            [dict get $m prefix] [dict get $m schema] [join [dict get $m socketNs] ", "] \
            [expr {$flag eq "" ? "—" : "$flag=[expr {$en ? {true} : {false}}]"}] $state [::reg::about $n]]
    }
}

proc ::ui::modulesOpenSel {} {
    set tv .main.body.list.tv
    if {![winfo exists $tv]} return
    set sel [$tv selection]
    if {$sel ne ""} { go mod:$sel }
}

proc ::ui::pageModule {n} {
    set m [::reg::get $n]
    header [expr {[::reg::enabled $n] ? "module" : "moduleoff"}] "$n" [::reg::about $n]
    set ::ui::pageUpdate [list ::ui::updateModule $n]
    ttk::frame .main.body.p
    pack .main.body.p -fill x
    updateModule $n
}

proc ::ui::updateModule {n} {
    set b .main.body.p
    if {![winfo exists $b]} return
    destroy $b.g
    set m [::reg::get $n]
    set en [::reg::enabled $n]
    set gw [::pm::status gateway]
    set flag [dict get $m flag]
    props $b.g [list \
        State [list [expr {!$en ? "Disabled (flag off)" : ($gw eq "running" ? "Started (in gateway pid [dict get $::pm::state(gateway) pid])" : "Stopped (gateway not running)")}] \
            [statusStyle [expr {!$en ? "stopped" : ($gw eq "running" ? "running" : "stopped")}]]] \
        "Mount prefix" "https://localhost:[::pm::gatewayPort][dict get $m prefix]" \
        "Postgres schema" "[::cfg::effective DB_NAME].[dict get $m schema]" \
        "Socket.IO" [expr {[llength [dict get $m socketNs]] ? [join [dict get $m socketNs] ", "] : "—"}] \
        "Feature flag" [expr {$flag eq "" ? "— (always loaded)" : "$flag = [::cfg::effective $flag]"}] \
        "Entry" [file normalize [::xa::path src modules [dict get $m entry]]]]
    pack $b.g -anchor w
}

proc ::ui::moduleToggle {n value} {
    set flag [dict get [::reg::get $n] flag]
    if {[dict exists [::cfg::changes] $flag]} {
        tk_messageBox -parent . -icon warning -title "Pending edit" -message \
            "$flag has an unapplied edit in the Configuration Editor. Apply or cancel it first."
        return
    }
    set backup [::cfg::setNow $flag $value]
    log "$flag=$value written to .env[expr {$backup ne "" ? " (backup: [file tail $backup])" : ""}]" ok
    offerGatewayRestart "$n module [expr {$value ? "enabled" : "disabled"}]."
    go $::ui::current 0
}

proc ::ui::workersSel {} {
    set tv .main.body.list.tv
    if {$::ui::current ne "workers" || ![winfo exists $tv]} { return "" }
    return [$tv selection]
}

proc ::ui::pageWorkers {} {
    header worker "Workers" "Queue/background workers — separate processes, not part of the gateway (package.json worker:* aliases)"
    set tv [table .main.body.list {
        {name Worker 210} {status Status 170} {pid PID 70} {etime Uptime 90}
        {npm "npm alias" 220} {script Script 300}
    } 12]
    pack .main.body.list -fill both -expand 1
    foreach id $::pm::order {
        if {$id eq "gateway"} continue
        $tv insert {} end -id $id -text " $id"
    }
    bind $tv <<TreeviewSelect>> ::ui::refreshActions
    bind $tv <Double-1> {apply {{} { if {[set s [::ui::workersSel]] ne ""} { ::ui::go wk:$s } }}}
    ttk::label .main.body.note -style Small.TLabel -wraplength 760 -justify left -text \
        "Workers started here run detached with logs in .run/logs/. Async-moderation workers set CORTEX_ASYNC_ROLE=worker themselves — never put it in .env."
    pack .main.body.note -anchor w -pady {8 0}
    set ::ui::pageUpdate ::ui::updateWorkers
    updateWorkers
}

proc ::ui::updateWorkers {} {
    set tv .main.body.list.tv
    if {![winfo exists $tv]} return
    foreach id $::pm::order {
        if {$id eq "gateway"} continue
        set s $::pm::state($id)
        set svc $::pm::services($id)
        $tv item $id -image [::icons::get [::icons::dot [dict get $s status] [dict get $s external]]] -values [list \
            [::pm::statusText $id] [dict get $s pid] [dict get $s etime] \
            "npm run [dict get $svc npm]" [dict get $svc script]]
    }
    refreshActions
}

proc ::ui::workersStartAll {} {
    foreach id $::pm::order {
        if {$id ne "gateway" && [::pm::status $id] eq "stopped"} { svcStart $id 0 }
    }
    pollNow
}

proc ::ui::workersStopAll {} {
    if {[tk_messageBox -parent . -icon question -type okcancel -title "Stop workers" \
            -message "Stop every running worker?"] ne "ok"} return
    foreach id $::pm::order {
        if {$id ne "gateway" && [::pm::status $id] in {running starting}} { svcStop $id 0 }
    }
}

proc ::ui::pageWorker {id} {
    set svc $::pm::services($id)
    header worker "$id worker" "npm run [dict get $svc npm]   ·   [dict get $svc script]"
    ttk::frame .main.body.p
    pack .main.body.p -fill x
    ttk::label .main.body.lh -text "Log  (.run/logs/$id.log — refreshed every few seconds)" -style Bold.TLabel
    pack .main.body.lh -anchor w -pady {10 4}
    textBox .main.body.txt 16
    pack .main.body.txt -fill both -expand 1
    set ::ui::pageUpdate [list ::ui::updateWorker $id]
    updateWorker $id
}

proc ::ui::updateWorker {id} {
    set b .main.body.p
    if {![winfo exists $b]} return
    destroy $b.g
    set s $::pm::state($id)
    props $b.g [list \
        Status [list [::pm::statusText $id] [statusStyle [dict get $s status]]] \
        Uptime [dict get $s etime] \
        Command [join [::pm::launchArgv $id]]]
    pack $b.g -anchor w
    if {[dict get $s external]} {
        setText .main.body.txt.t "(started outside the console — its output isn't captured here)"
    } else {
        setText .main.body.txt.t [::pm::tail $id] 1
    }
}

proc ::ui::clearLog {id} {
    if {[tk_messageBox -parent . -icon question -type okcancel -title "Clear log" \
            -message "Truncate .run/logs/$id.log?"] ne "ok"} return
    close [open [::pm::logFile $id] w]
    pollNow
}

proc ::ui::infraSel {} {
    set tv .main.body.list.tv
    if {$::ui::current ne "infra" || ![winfo exists $tv]} { return "" }
    return [$tv selection]
}

proc ::ui::dkActions {s} {
    set st [::dk::stateOf $s]
    set busy [taskRunning "docker: $s"]
    set up [expr {$::dk::daemon eq "up" && !$busy}]
    return [list \
        [list start Start [list ::ui::dkDo start $s] [expr {$up && $st ne "running"}]] \
        [list stop Stop [list ::ui::dkDo stop $s] [expr {$up && $st eq "running"}]] \
        [list restart Restart [list ::ui::dkDo restart $s] [expr {$up && $st eq "running"}]] \
        [list logs "View logs" [list ::ui::go dk:$s] [expr {$::dk::daemon eq "up"}]]]
}

proc ::ui::pageInfra {} {
    header container "Infrastructure" "docker-compose.yml services — core + extras/optional/cortex profiles"
    ttk::label .main.body.daemon -wraplength 700 -justify left
    pack .main.body.daemon -anchor w -pady {0 6}
    set tv [table .main.body.list {
        {name Service 170} {state State 90} {health Health 80} {status Status 180}
        {ports Ports 200} {image Image 240}
    } 16]
    pack .main.body.list -fill both -expand 1
    bind $tv <<TreeviewSelect>> ::ui::refreshActions
    bind $tv <Double-1> {apply {{} { if {[set s [::ui::infraSel]] ne ""} { ::ui::go dk:$s } }}}
    set ::ui::pageUpdate ::ui::updateInfra
    updateInfra
}

proc ::ui::updateInfra {} {
    set tv .main.body.list.tv
    if {![winfo exists $tv]} return
    switch -- $::dk::daemon {
        up          { .main.body.daemon configure -text "Docker daemon: up" -style Statusok.TLabel }
        down        { .main.body.daemon configure -style Statusbad.TLabel -text \
                        "Docker daemon not responding. Open Docker Desktop and wait for it to come up (it is known to drop mid-session on this machine)." }
        unavailable { .main.body.daemon configure -text "docker CLI not found on PATH" -style Statusbad.TLabel }
        default     { .main.body.daemon configure -text "Docker: checking…" -style Muted.TLabel }
    }
    foreach s $::dk::services {
        if {![$tv exists $s]} { $tv insert {} end -id $s -text " $s" }
        set st [::dk::stateOf $s]
        set d [expr {[info exists ::dk::state($s)] ? $::dk::state($s) : [dict create health "" status "" ports "" image ""]}]
        set h [dict get $d health]
        $tv item $s -image [::icons::get [::icons::dot [expr {$h eq "unhealthy" ? "unhealthy" : $st}]]] \
            -values [list $st $h [dict get $d status] [join [dict get $d ports] "  "] [dict get $d image]]
    }
    refreshActions
}

proc ::ui::dkDo {verb s} {
    if {$verb eq "stop" && $s in {postgres redis} && [::pm::status gateway] eq "running"} {
        if {[tk_messageBox -parent . -icon warning -type okcancel -title "Stop $s" -message \
                "The gateway is running and needs $s. Stop it anyway?"] ne "ok"} return
    }
    set argv [expr {$verb eq "start" ? [::dk::compose up -d $s] : [::dk::compose $verb $s]}]
    runTask "docker: $s" $argv {} 180000
}

proc ::ui::dkAll {what} {
    switch -- $what {
        up-core { runTask "Start core infrastructure" {docker compose up -d} {} 600000 }
        up-all  { runTask "Start all infrastructure" \
                    {docker compose --profile extras --profile optional up -d} {} 900000 }
        stop {
            if {[tk_messageBox -parent . -icon warning -type okcancel -title "Stop all services" \
                    -message "Stop every compose service? (Containers are stopped, not removed; data volumes are untouched.)"] ne "ok"} return
            runTask "Stop all infrastructure" [::dk::compose stop] {} 300000
        }
    }
}

proc ::ui::pageContainer {s} {
    set d [expr {[info exists ::dk::state($s)] ? $::dk::state($s) : {}}]
    header container $s [expr {$d ne "" ? "[dict get $d container]  ·  [dict get $d image]" : "compose service"}]
    ttk::frame .main.body.p
    pack .main.body.p -fill x
    ttk::label .main.body.lh -text "Logs  (docker compose logs --tail 300)" -style Bold.TLabel
    pack .main.body.lh -anchor w -pady {10 4}
    textBox .main.body.txt 16
    pack .main.body.txt -fill both -expand 1
    set ::ui::pageUpdate [list ::ui::updateContainer $s]
    updateContainer $s
    containerLogs $s
}

proc ::ui::updateContainer {s} {
    set b .main.body.p
    if {![winfo exists $b]} return
    destroy $b.g
    set st [::dk::stateOf $s]
    set d [expr {[info exists ::dk::state($s)] ? $::dk::state($s) : [dict create status "" health "" ports ""]}]
    props $b.g [list State [list $st [statusStyle $st]] Status [dict get $d status] \
        Health [expr {[dict get $d health] eq "" ? "—" : [dict get $d health]}] \
        Ports [expr {[llength [dict get $d ports]] ? [join [dict get $d ports] "   "] : "—"}]]
    pack $b.g -anchor w
}

proc ::ui::containerLogs {s} {
    if {![winfo exists .main.body.txt.t]} return
    setText .main.body.txt.t "loading…"
    ::xa::run [::dk::compose logs --no-color --tail 300 $s] \
        [list apply {{s code out} {
            if {$::ui::current eq "dk:$s"} { ::ui::setText .main.body.txt.t $out }
        }} $s] -timeout 15000
}

# --- Configuration Editor ----------------------------------------------------

proc ::ui::pageConfig {} {
    variable cfgFilter
    set envp [::xa::path .env]
    header config "Configuration Editor" [expr {[file exists $envp]
        ? "$envp  ·  schema from .env.example ([array size ::cfg::fields] keys)"
        : "No .env yet — Apply creates one. Schema from .env.example."}]
    set b .main.body
    # (.pw is a plain frame: a nested panedwindow can't be sized before mapping.)
    ttk::frame $b.pw
    pack $b.pw -fill both -expand 1
    ttk::frame $b.pw.l -width 250
    ttk::entry $b.pw.l.search -textvariable ::ui::cfgFilter
    ttk::label $b.pw.l.sh -text "Search keys / descriptions" -style Small.TLabel
    listbox $b.pw.l.lb -activestyle none -exportselection 0 -borderwidth 0 -highlightthickness 0 \
        -yscrollcommand [list $b.pw.l.sy set]
    ttk::scrollbar $b.pw.l.sy -orient vertical -command [list $b.pw.l.lb yview]
    pack $b.pw.l.sh -anchor w
    pack $b.pw.l.search -fill x -pady {0 6}
    pack $b.pw.l.sy -side right -fill y
    pack $b.pw.l.lb -fill both -expand 1
    ttk::frame $b.pw.r -padding {12 0 0 0}
    grid $b.pw.l -row 0 -column 0 -sticky ns
    grid $b.pw.r -row 0 -column 1 -sticky nsew
    grid propagate $b.pw.l 0
    grid columnconfigure $b.pw 1 -weight 1
    grid rowconfigure $b.pw 0 -weight 1
    set i 0
    foreach s $::cfg::schema {
        $b.pw.l.lb insert end [dict get $s title]
        incr i
    }
    bind $b.pw.l.lb <<ListboxSelect>> {
        set sel [.main.body.pw.l.lb curselection]
        if {$sel ne ""} {
            set ::ui::cfgFilter ""
            set ::ui::cfgSection [lindex $sel 0]
            ::ui::configForm
        }
    }
    bind $b.pw.l.search <KeyRelease> { after cancel ::ui::configForm; after 250 ::ui::configForm }
    if {$cfgFilter eq ""} {
        $b.pw.l.lb selection set $::ui::cfgSection
        $b.pw.l.lb see $::ui::cfgSection
    }
    configForm
    set ::ui::pageUpdate ::ui::configMarkDirty
    set ::ui::pageLeave {bind all <MouseWheel> {}}
}

proc ::ui::configSearch {term} {
    set ::ui::cfgFilter $term
    go feat:config
}

proc ::ui::configForm {} {
    variable cfgFilter
    variable cfgSection
    set r .main.body.pw.r
    if {![winfo exists $r]} return
    foreach w [winfo children $r] { destroy $w }
    set f [scrollFrame $r.sf]
    pack $r.sf -fill both -expand 1
    set term [string trim $cfgFilter]
    set groups {}
    if {$term eq ""} {
        if {![string is integer -strict $cfgSection]} { set cfgSection 0 }
        set s [lindex $::cfg::schema $cfgSection]
        if {$s eq ""} return
        lappend groups [dict get $s title] [dict get $s desc] [dict get $s fields]
    } else {
        foreach s $::cfg::schema {
            set hits {}
            foreach fld [dict get $s fields] {
                if {[string match -nocase *$term* [dict get $fld key]]
                    || [string match -nocase *$term* [dict get $fld desc]]
                    || [string match -nocase *$term* [dict get $s title]]} {
                    lappend hits $fld
                }
            }
            if {[llength $hits]} { lappend groups [dict get $s title] "" $hits }
        }
        if {![llength $groups]} {
            ttk::label $f.none -text "No keys match \"$term\"." -style Muted.TLabel
            grid $f.none -sticky w
            return
        }
    }
    set row 0
    set n 0
    foreach {title desc fields} $groups {
        ttk::label $f.h$row -text $title -style H2.TLabel
        grid $f.h$row -row $row -column 0 -columnspan 3 -sticky w -pady {8 2}
        incr row
        if {$desc ne ""} {
            ttk::label $f.d$row -text $desc -style Small.TLabel -wraplength 640 -justify left
            grid $f.d$row -row $row -column 0 -columnspan 3 -sticky w -pady {0 6}
            incr row
        }
        foreach fld $fields {
            configField $f $row $fld [incr n]
            incr row 2
        }
    }
    grid columnconfigure $f 1 -weight 1
    configMarkDirty
}

proc ::ui::configField {f row fld n} {
    variable showSecrets
    set key [dict get $fld key]
    set type [dict get $fld type]
    set w $f.f$n
    ttk::label ${w}k -text $key -font TkFixedFont
    set ::ui::cfgKeyWidget($key) ${w}k
    switch -- $type {
        bool {
            ttk::combobox ${w}e -textvariable ::cfg::val($key) -values {true false} -width 10
        }
        secret {
            ttk::entry ${w}e -textvariable ::cfg::val($key) -show [expr {$showSecrets ? "" : "•"}] -width 44
        }
        default {
            ttk::entry ${w}e -textvariable ::cfg::val($key) -width 44
        }
    }
    if {$key in $::envfile::forbidden} { ${w}e state disabled }
    ttk::frame ${w}b
    if {$type eq "secret"} {
        ttk::button ${w}b.gen -text Generate -width 9 -takefocus 0 -command [list apply {{key} {
            if {$::cfg::val($key) ne "" && [tk_messageBox -parent . -icon question -type okcancel \
                    -title "Replace secret" -message "Replace the current $key with a new random value?"] ne "ok"} return
            set ::cfg::val($key) [::envfile::randomSecret 32]
            ::ui::configMarkDirty
        }} $key]
        pack ${w}b.gen -side left
    }
    ttk::button ${w}b.reset -text Unset -width 6 -takefocus 0 -command [list apply {{key} {
        set ::cfg::val($key) ""
        ::ui::configMarkDirty
    }} $key]
    pack ${w}b.reset -side left -padx {4 0}
    set d [dict get $fld desc]
    set def [dict get $fld default]
    set hint [expr {$def eq "" ? "" : ([dict get $fld optional] ? "example: $def" : "default: $def")}]
    if {$type eq "secret" && $def ne ""} { set hint "default: (placeholder)" }
    set note [string trim "$hint[expr {$hint ne "" && $d ne "" ? "  —  " : ""}]$d"]
    ttk::label ${w}d -text $note -style Small.TLabel -wraplength 620 -justify left
    grid ${w}k -row $row -column 0 -sticky w -padx {0 10} -pady {6 0}
    grid ${w}e -row $row -column 1 -sticky ew -pady {6 0}
    grid ${w}b -row $row -column 2 -sticky w -padx {6 0} -pady {6 0}
    grid ${w}d -row [expr {$row + 1}] -column 0 -columnspan 3 -sticky w
    bind ${w}e <KeyRelease> ::ui::configMarkDirty
    bind ${w}e <<ComboboxSelected>> ::ui::configMarkDirty
}

# Highlight edited keys and keep the Apply count current.
proc ::ui::configMarkDirty {} {
    variable cfgKeyWidget
    set ch [::cfg::changes]
    foreach key [array names cfgKeyWidget] {
        set w $cfgKeyWidget($key)
        if {![winfo exists $w]} { unset cfgKeyWidget($key); continue }
        if {[dict exists $ch $key]} {
            $w configure -style Dirty.TLabel -text "● $key"
        } else {
            $w configure -style TLabel -text $key
        }
    }
    set n [dict size $ch]
    set ::ui::statusRight [expr {$n ? "$n unsaved configuration change[expr {$n == 1 ? {} : {s}}]" : ""}]
    refreshActions
}

proc ::ui::toggleSecrets {} {
    set ::ui::showSecrets [expr {!$::ui::showSecrets}]
    if {$::ui::current eq "feat:config"} { configForm }
    refreshActions
}

proc ::ui::configRevert {} {
    ::cfg::revert
    configMarkDirty
    status "Changes discarded"
}

proc ::ui::configReload {} {
    if {[dict size [::cfg::changes]] && [tk_messageBox -parent . -icon question -type okcancel \
            -title "Reload" -message "Discard unapplied changes and reload .env from disk?"] ne "ok"} return
    ::cfg::load
    go $::ui::current 0
}

# Validate + write pending changes. Returns 1 on success.
proc ::ui::configApply {{offerRestart 1}} {
    set ch [::cfg::changes]
    if {![dict size $ch]} { return 1 }
    set problems {}
    dict for {k v} $ch {
        set type [expr {[info exists ::cfg::fields($k)] ? [dict get $::cfg::fields($k) type] : "text"}]
        if {$type eq "bool" && $v ni {"" true false}} { lappend problems "$k must be true or false" }
        if {$type eq "number" && $v ne "" && ![string is integer -strict $v]} { lappend problems "$k must be a number" }
        if {[regexp {_PORT$} $k] && $v ne "" && [string is integer -strict $v] && ($v < 0 || $v > 65535)} {
            lappend problems "$k must be 0–65535"
        }
        if {$k in {SERVICE_TOKEN_SECRET JWT_SECRET SESSION_SECRET DEV_BYPASS_SECRET} && $v ne "" && [string length $v] < 32} {
            lappend problems "$k must be at least 32 characters"
        }
        if {$k eq "NODE_ENV" && $v eq "production" && [string equal -nocase [::cfg::effective DEV_BYPASS] true]} {
            lappend problems "DEV_BYPASS must be off before NODE_ENV=production"
        }
        if {[string first "\n" $v] >= 0} { lappend problems "$k contains a newline" }
    }
    if {[llength $problems]} {
        tk_messageBox -parent . -icon error -title "Can't apply" -message "Fix these first:" \
            -detail [join $problems \n]
        return 0
    }
    set summary [join [lmap k [dict keys $ch] {
        expr {[dict get $ch $k] eq "" ? "$k (unset → empty)" : $k}
    }] \n]
    if {[tk_messageBox -parent . -icon question -type okcancel -title "Apply changes" \
            -message "Write [dict size $ch] change(s) to .env?" -detail "$summary\n\nA timestamped backup of .env is taken first."] ne "ok"} {
        return 0
    }
    if {[catch {::cfg::apply} res]} {
        tk_messageBox -parent . -icon error -title "Write failed" -message $res
        return 0
    }
    lassign $res count backup
    log "Applied $count change(s) to .env[expr {$backup ne "" ? " — backup [file tail $backup]" : ""}]" ok
    status "Configuration saved"
    configMarkDirty
    if {$offerRestart} { offerGatewayRestart "Configuration changed." }
    return 1
}

proc ::ui::offerGatewayRestart {why} {
    if {[::pm::status gateway] ne "running"} return
    if {[tk_messageBox -parent . -icon question -type yesno -title "Restart gateway?" \
            -message $why -detail "The gateway reads .env at boot. Restart it now so the change takes effect?"] eq "yes"} {
        svcRestart gateway
    }
}

# --- Feature flags -----------------------------------------------------------

proc ::ui::pageFlags {} {
    header flag "Feature Flags" "Boolean settings from .env.example. Edits are pending until Apply; most need a gateway restart."
    set f [scrollFrame .main.body.sf]
    pack .main.body.sf -fill both -expand 1
    set row 0
    set n 0
    foreach s $::cfg::schema {
        set bools {}
        foreach fld [dict get $s fields] {
            if {[dict get $fld type] eq "bool"} { lappend bools $fld }
        }
        if {![llength $bools]} continue
        ttk::label $f.h$row -text [dict get $s title] -style H2.TLabel
        grid $f.h$row -row $row -column 0 -columnspan 3 -sticky w -pady {10 2}
        incr row
        foreach fld $bools {
            set key [dict get $fld key]
            incr n
            ttk::checkbutton $f.c$n -text $key -variable ::cfg::val($key) \
                -onvalue true -offvalue false -command ::ui::configMarkDirty
            set eff [::cfg::effective $key]
            ttk::label $f.e$n -style Small.TLabel -text [expr {[::cfg::isSet $key] ? "" : "unset → [expr {$eff eq "" ? "off" : $eff}]"}]
            ttk::label $f.d$n -text [dict get $fld desc] -style Small.TLabel -wraplength 380 -justify left
            grid $f.c$n -row $row -column 0 -sticky nw -pady 2
            grid $f.e$n -row $row -column 1 -sticky nw -padx 8 -pady 2
            grid $f.d$n -row $row -column 2 -sticky nw -pady 2
            incr row
        }
    }
    grid columnconfigure $f 2 -weight 1
    set ::ui::pageLeave {bind all <MouseWheel> {}}
}

# --- Health ------------------------------------------------------------------

proc ::ui::pageHealth {} {
    header health "Health Monitor" "Aggregate /health — dependency probes, system, containers (refreshes every 15s)"
    set b .main.body
    ttk::frame $b.top
    pack $b.top -fill x
    ttk::label $b.top.st -text "…" -style Bold.TLabel
    ttk::label $b.top.at -style Small.TLabel
    pack $b.top.st -side left
    pack $b.top.at -side left -padx 12
    ttk::frame $b.p
    pack $b.p -fill x -pady {8 6}
    set tv [table $b.deps {
        {name Dependency 160} {status Status 90} {lat Latency 80} {detail Detail 520}
    } 5]
    pack $b.deps -fill x
    ttk::label $b.ch -text "Containers (as seen by the gateway)" -style Bold.TLabel
    pack $b.ch -anchor w -pady {10 4}
    table $b.ct {{name Container 220} {state State 90} {status Status 240} {image Image 260}} 8
    pack $b.ct -fill both -expand 1
    set ::ui::pageUpdate ::ui::healthMaybe
    healthFetch
}

proc ::ui::healthMaybe {} {
    if {[clock seconds] - $::ui::healthAt >= 15} { healthFetch }
}

proc ::ui::healthFetch {} {
    set ::ui::healthAt [clock seconds]
    if {[::pm::status gateway] ne "running"} {
        set ::ui::lastHealth ""
        healthRender 0 "" ""
        return
    }
    ::xa::httpGet "https://localhost:[::pm::gatewayPort]/health" ::ui::healthRender 8
}

proc ::ui::healthRender {ok status body} {
    if {[catch {healthRender_ $ok $status $body} err]} { log "health render: $err" err }
}

proc ::ui::healthRender_ {ok status body} {
    set h ""
    if {$ok && ![catch {::xa::json2dict $body} d]} { set h $d }
    set ::ui::lastHealth $h
    set b .main.body
    if {$::ui::current ne "feat:health" || ![winfo exists $b.top]} return
    $b.top.at configure -text "updated [clock format [clock seconds] -format %H:%M:%S]"
    destroy $b.p.g
    if {$h eq ""} {
        set why [expr {[::pm::status gateway] ne "running" ? "Gateway is not running." : "No response from /health (HTTP $status)."}]
        $b.top.st configure -text $why -style Statusbad.TLabel
        return
    }
    set st [dict get $h status]
    $b.top.st configure -text "Platform status: [string toupper $st]" \
        -style [statusStyle [expr {$st eq "ok" ? "ok" : $st}]]
    set sys [dict get $h system]
    set mem [dict get $sys memory]
    props $b.p.g [list \
        Version "[dict get $h version]  ·  [dict get $h env]  ·  node [dict get $h node]" \
        "Process" "pid [dict get $h pid], up [::xa::fmtDuration [dict get $h uptimeSeconds]] (since [dict get $h serverStartTime])" \
        Host "[dict get $sys hostname]  ·  [dict get $sys platform]  ·  [dict get $sys cpus] CPUs  ·  load [join [dict get $sys loadAvg] {, }]" \
        Memory "rss [dict get $mem rss], heap [dict get $mem heapUsed]/[dict get $mem heapTotal], system free [dict get $mem systemFree] of [dict get $mem systemTotal]" \
        Modules "[llength [dict get $h modules]] mounted"]
    pack $b.p.g -anchor w
    set tv $b.deps.tv
    $tv delete [$tv children {}]
    dict for {name d} [dict get $h dependencies] {
        set detail {}
        dict for {k v} $d {
            if {$k ni {status latencyMs}} { lappend detail "$k=$v" }
        }
        $tv insert {} end -text " $name" -image [::icons::get [::icons::dot [dict get $d status]]] \
            -values [list [dict get $d status] \
                [expr {[dict exists $d latencyMs] ? "[dict get $d latencyMs] ms" : ""}] [join $detail "  "]]
    }
    set ct $b.ct.tv
    $ct delete [$ct children {}]
    set dk [dict get $h docker]
    if {[dict exists $dk containers]} {
        foreach c [dict get $dk containers] {
            $ct insert {} end -text " [dict getdef $c name {}]" \
                -image [::icons::get [::icons::dot [dict getdef $c state {}]]] \
                -values [list [dict getdef $c state {}] [dict getdef $c status {}] [dict getdef $c image {}]]
        }
    }
}

# --- Certificates ------------------------------------------------------------

proc ::ui::pageCerts {} {
    set cert [::cfg::effective TLS_CERT_PATH]
    if {$cert eq ""} { set cert ./certs/platform.crt }
    set path [file normalize [::xa::path $cert]]
    header cert "TLS Certificates" "Gateway edge certificate (TLS_CERT_PATH) and the certs/ folder"
    set b .main.body
    ttk::frame $b.p
    pack $b.p -fill x
    if {![file exists $path]} {
        ttk::label $b.p.none -style Statusbad.TLabel -text "No certificate at $path — use \"Regenerate dev certificate\"."
        pack $b.p.none -anchor w
    } else {
        lassign [::xa::execq openssl x509 -in $path -noout -subject -issuer -startdate -enddate \
            -fingerprint -sha256] code out
        set info [dict create]
        foreach line [split $out \n] {
            if {[regexp {^([^=]+?)=(.*)$} $line -> k v]} { dict set info [string trim $k] [string trim $v] }
        }
        # LibreSSL (macOS) lacks -ext; fall back to scraping -text.
        lassign [::xa::execq openssl x509 -in $path -noout -text] code2 txt
        set san ""
        if {$code2 == 0} {
            regexp {Subject Alternative Name:[^\n]*\n\s*([^\n]+)} $txt -> san
        }
        set end [dict getdef $info notAfter ""]
        set days ""
        if {$end ne "" && ![catch {clock scan $end -format "%b %d %H:%M:%S %Y GMT" -gmt 1} t]} {
            set days [expr {($t - [clock seconds]) / 86400}]
        }
        set expStyle [expr {$days eq "" ? "Muted.TLabel" : ($days < 0 ? "Statusbad.TLabel" : ($days < 30 ? "Statuswarn.TLabel" : "Statusok.TLabel"))}]
        props $b.p.g [list \
            File $path \
            Subject [dict getdef $info subject ""] \
            Issuer [dict getdef $info issuer ""] \
            "Valid from" [dict getdef $info notBefore ""] \
            "Expires" [list "$end[expr {$days eq "" ? "" : "  ($days days)"}]" $expStyle] \
            "Names (SAN)" [string trim $san] \
            "SHA-256" [dict getdef $info "sha256 Fingerprint" [dict getdef $info "SHA256 Fingerprint" ""]] \
            "Key" [::cfg::effective TLS_KEY_PATH]]
        pack $b.p.g -anchor w
    }
    ttk::label $b.lh -text "certs/" -style Bold.TLabel
    pack $b.lh -anchor w -pady {12 4}
    set tv [table $b.files {{name File 260} {size Size 90 e} {mtime Modified 180}} 8]
    pack $b.files -fill both -expand 1
    foreach f [lsort [glob -nocomplain -directory [::xa::path certs] *]] {
        if {[file isdirectory $f]} continue
        $tv insert {} end -text " [file tail $f]" -values [list [file size $f] \
            [clock format [file mtime $f] -format {%Y-%m-%d %H:%M}]]
    }
}

proc ::ui::certRegen {} {
    if {[tk_messageBox -parent . -icon warning -type okcancel -title "Regenerate certificate" \
            -message "Overwrite certs/platform.crt and platform.key with a new self-signed dev certificate?" \
            -detail "Development only. Restart the gateway afterwards; browsers will need to re-trust it."] ne "ok"} return
    runTask "Generate dev certificate" {npm run gen:certs} {apply {{code out} {
        if {$::ui::current eq "feat:certs"} { ::ui::go feat:certs 0 }
        if {$code == 0} { ::ui::offerGatewayRestart "Certificate regenerated." }
    }}} 120000
}

proc ::ui::pkiGen {} {
    if {[tk_messageBox -parent . -icon warning -type okcancel -title "Generate PKI" \
            -message "Run npm run pki:gen (dev PKI: root/intermediate + leaf certs)?"] ne "ok"} return
    runTask "Generate dev PKI" {npm run pki:gen} {apply {{code out} {
        if {$::ui::current eq "feat:certs"} { ::ui::go feat:certs 0 }
    }}} 300000
}

# --- Database ----------------------------------------------------------------

proc ::ui::dbTasks {} {
    return {
        "Bootstrap (db + schemas)"  db:bootstrap 1
        "Migrate (sync models)"     db:migrate 1
        "Drift check (read-only)"   db:check 0
        "Backup"                    db:backup 0
    }
}

proc ::ui::pageDb {} {
    header db "Database" "One Postgres database, one schema per module"
    set b .main.body
    props $b.p [list \
        Server "[::cfg::effective DB_HOST]:[::cfg::effective DB_PORT]" \
        Database [::cfg::effective DB_NAME] \
        User [::cfg::effective DB_USER] \
        SSL [::cfg::effective DB_SSL] \
        Container [list [::dk::stateOf postgres] [statusStyle [::dk::stateOf postgres]]]]
    pack $b.p -anchor w
    ttk::label $b.sh -text "Schemas" -style Bold.TLabel
    pack $b.sh -anchor w -pady {12 4}
    set tv [table $b.schemas {{name Schema 160} {module Module 160} {flag "Gated by" 200}} 7]
    pack $b.schemas -fill x
    foreach m $::reg::modules {
        $tv insert {} end -text " [dict get $m schema]" -image [::icons::get db] \
            -values [list [dict get $m name] [expr {[dict get $m flag] eq "" ? "—" : [dict get $m flag]}]]
    }
    ttk::label $b.oh -text "Last run" -style Bold.TLabel
    pack $b.oh -anchor w -pady {12 4}
    textBox $b.txt 10
    pack $b.txt -fill both -expand 1
    ttk::label $b.note -style Small.TLabel -wraplength 760 -justify left -text \
        "db:migrate creates missing tables but does not ALTER existing ones — after adding a model column, run db:check and the module's migration. Restores are deliberately not offered here (npm run db:restore)."
    pack $b.note -anchor w -pady {6 0}
}

proc ::ui::dbRun {label script confirm} {
    if {$confirm && [tk_messageBox -parent . -icon question -type okcancel -title $label \
            -message "Run npm run $script against [::cfg::effective DB_NAME]@[::cfg::effective DB_HOST]?"] ne "ok"} return
    if {[winfo exists .main.body.txt.t]} { setText .main.body.txt.t "\$ npm run $script\n" }
    runTask $label [list npm run $script] [list apply {{code out} {
        if {$::ui::current eq "feat:db"} { ::ui::setText .main.body.txt.t "$out\n(exit $code)" }
    }}] 600000
}

# --- Logs --------------------------------------------------------------------

proc ::ui::showLog {id} {
    set ::ui::logSource $id
    go feat:logs
}

proc ::ui::pageLogs {} {
    header logs "Logs" "Managed process logs (.run/logs/) and container logs"
    set b .main.body
    ttk::frame $b.bar
    pack $b.bar -fill x -pady {0 6}
    ttk::label $b.bar.l -text "Source:"
    set srcs [concat $::pm::order [lmap s $::dk::services {string cat "docker:" $s}]]
    ttk::combobox $b.bar.src -textvariable ::ui::logSource -values $srcs -state readonly -width 32
    ttk::checkbutton $b.bar.follow -text "Follow" -variable ::ui::logFollow
    ttk::label $b.bar.fl -text "Filter:"
    ttk::entry $b.bar.filter -textvariable ::ui::logFilter -width 24
    pack $b.bar.l $b.bar.src -side left -padx {0 6}
    pack $b.bar.follow -side left -padx 12
    pack $b.bar.fl $b.bar.filter -side left -padx {0 6}
    bind $b.bar.src <<ComboboxSelected>> ::ui::logsReload
    bind $b.bar.filter <KeyRelease> { after cancel ::ui::logsReload; after 300 ::ui::logsReload }
    textBox $b.txt 24
    pack $b.txt -fill both -expand 1
    set ::ui::pageUpdate {apply {{} { if {$::ui::logFollow && ![string match docker:* $::ui::logSource]} ::ui::logsReload }}}
    logsReload
}

proc ::ui::logsFilter {data} {
    set f [string trim [expr {[info exists ::ui::logFilter] ? $::ui::logFilter : ""}]]
    if {$f eq ""} { return $data }
    return [join [lsearch -all -inline -nocase [split $data \n] *$f*] \n]
}

proc ::ui::logsReload {} {
    set src $::ui::logSource
    if {![winfo exists .main.body.txt.t]} return
    if {[string match docker:* $src]} {
        set s [string range $src 7 end]
        ::xa::run [::dk::compose logs --no-color --tail 500 $s] [list apply {{src code out} {
            if {$::ui::current eq "feat:logs" && $::ui::logSource eq $src} {
                ::ui::setText .main.body.txt.t [::ui::logsFilter $out]
            }
        }} $src] -timeout 15000
        return
    }
    if {![info exists ::pm::services($src)]} return
    set data [::pm::tail $src 262144]
    if {$data eq ""} { set data "(no log yet — .run/logs/$src.log is created when the console starts $src)" }
    setText .main.body.txt.t [logsFilter $data] 1
}

proc ::ui::logsOpenFile {} {
    if {[info exists ::pm::services($::ui::logSource)]} {
        ::xa::openExternal [::pm::logFile $::ui::logSource]
    }
}

# ---------------------------------------------------------------------------
# Start / stop / restart orchestration
# ---------------------------------------------------------------------------
proc ::ui::svcStart {id {poll 1}} {
    if {[::pm::status $id] ne "stopped"} {
        status "$id is [::pm::status $id]"
        return
    }
    if {[catch {::pm::start $id} err]} {
        tk_messageBox -parent . -icon error -title "Start $id" -message $err
        return
    }
    status "Starting $id…"
    if {$id eq "gateway"} { waitGateway [clock seconds] }
    if {$poll} { pollNow }
}

proc ::ui::svcStop {id {confirmExternal 1}} {
    set s $::pm::state($id)
    if {[dict get $s pid] eq ""} { pollNow; return }
    if {[dict get $s external] && $confirmExternal} {
        if {[tk_messageBox -parent . -icon warning -type okcancel -title "Stop $id" -message \
                "$id (pid [dict get $s pid]) was started outside this console. Send it SIGTERM?"] ne "ok"} return
    }
    ::pm::stop $id ::ui::_stopped
    updateTree
    refreshActions
}

proc ::ui::_stopped {id ok} {
    if {!$ok} {
        set pid [dict get $::pm::state($id) pid]
        if {[tk_messageBox -parent . -icon warning -type yesno -title "Stop $id" -message \
                "$id (pid $pid) did not exit within 15 seconds. Force-kill it (SIGKILL)?"] eq "yes"} {
            ::pm::kill9 $id
        }
    } else {
        status "$id stopped"
    }
    pollNow
}

proc ::ui::svcRestart {id} {
    set s $::pm::state($id)
    if {[dict get $s status] ne "running"} { svcStart $id; return }
    if {[dict get $s external]} {
        if {[tk_messageBox -parent . -icon warning -type okcancel -title "Restart $id" -message \
                "$id (pid [dict get $s pid]) was started outside this console. Stop it and start a console-managed instance?"] ne "ok"} return
    }
    status "Restarting $id…"
    ::pm::restart $id ::ui::_restarted
    updateTree
    refreshActions
}

proc ::ui::_restarted {id ok err} {
    if {!$ok} {
        log "restart $id failed: $err" err
        tk_messageBox -parent . -icon error -title "Restart $id" -message "Restart failed" -detail $err
    } elseif {$id eq "gateway"} {
        waitGateway [clock seconds]
    }
    pollNow
}

# Poll /health until the gateway answers (or 120s pass), reporting progress.
proc ::ui::waitGateway {t0} {
    variable gatewayWait
    after cancel $gatewayWait
    set el [expr {[clock seconds] - $t0}]
    if {$el > 120} {
        status "Gateway did not answer /health within 120s — check the log"
        log "gateway did not become ready in 120s (see Logs ▸ gateway)" err
        return
    }
    if {[::pm::status gateway] eq "stopped" && $el > 3} {
        status "Gateway exited during startup — check the log"
        log "gateway exited during startup — last lines:\n[join [lrange [split [::pm::tail gateway 4000] \n] end-12 end] \n]" err
        return
    }
    ::xa::httpGet "https://localhost:[::pm::gatewayPort]/health" [list apply {{t0 ok st body} {
        if {$ok && $st in {200 503}} {
            set el [expr {[clock seconds] - $t0}]
            ::ui::status "Gateway is up (${el}s) — /health HTTP $st"
            ::ui::log "gateway ready in ${el}s (/health → $st)" [expr {$st == 200 ? "ok" : "err"}]
            ::ui::pollNow
        } else {
            ::ui::status "Waiting for gateway… [expr {[clock seconds] - $t0}]s"
            set ::ui::gatewayWait [after 2000 [list ::ui::waitGateway $t0]]
        }
    }} $t0] 3
}

proc ::ui::startPlatform {} {
    runTask "Start core infrastructure" {docker compose up -d} [list apply {{code out} {
        if {$code != 0} {
            ::ui::log "core infrastructure did not start — not starting the gateway" err
            return
        }
        if {[::pm::status gateway] eq "stopped"} { ::ui::svcStart gateway }
    }}] 600000
}

proc ::ui::stopPlatform {} {
    if {[tk_messageBox -parent . -icon question -type okcancel -title "Stop platform" \
            -message "Stop the gateway and all running workers?" \
            -detail "Docker infrastructure is left running (use Infrastructure ▸ Stop all services)."] ne "ok"} return
    foreach id $::pm::order {
        if {[::pm::status $id] in {running starting}} { svcStop $id 0 }
    }
}

# ---------------------------------------------------------------------------
# Polling
# ---------------------------------------------------------------------------
proc ::ui::pollNow {} {
    variable pollId
    after cancel $pollId
    set pollId [after 300 ::ui::poll]
}

proc ::ui::poll {} {
    variable pollId
    variable dkTick
    after cancel $pollId
    ::pm::refresh ::ui::_polledProcs
    if {[incr dkTick] % 3 == 1} { ::dk::refresh ::ui::_polledDocker }
    set pollId [after 4000 ::ui::poll]
}

proc ::ui::_polledProcs {} {
    updateTree
    afterPoll
}

proc ::ui::_polledDocker {} {
    updateTree
    afterPoll
}

proc ::ui::afterPoll {} {
    variable pageUpdate
    if {$pageUpdate ne ""} { catch {{*}$pageUpdate} err }
    refreshActions
    set g $::pm::state(gateway)
    if {[dict size [::cfg::changes]] == 0} {
        set ::ui::statusRight "Gateway: [::pm::statusText gateway]   ·   Docker: $::dk::daemon"
    }
}

proc ::ui::refreshAll {} {
    ::cfg::load
    set ::ui::dkTick 0
    ::dk::load {apply {{} {
        ::ui::buildTree
        ::ui::go $::ui::current 0
        ::ui::poll
    }}}
    status "Refreshed"
}

# ---------------------------------------------------------------------------
# Boot
# ---------------------------------------------------------------------------
proc ::ui::boot {} {
    ::cfg::load
    ::reg::load
    ::pm::load
    set ::ui::back {}
    set ::ui::fwd {}
    set ::ui::current ""
    buildTree
    go server
    status "Loading Docker services…"
    ::dk::load {apply {{} {
        ::ui::buildTree
        ::ui::go $::ui::current 0
        ::ui::status "Ready"
    }}}
    poll
}
