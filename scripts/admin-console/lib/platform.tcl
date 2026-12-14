# platform.tcl — configuration state, the module registry, and Docker infra.

# ---------------------------------------------------------------------------
# ::cfg — schema from .env.example, values from .env, pending edits.
# ---------------------------------------------------------------------------
namespace eval ::cfg {
    variable schema {}      ;# parsed sections (see ::envfile::parseSchema)
    variable fields         ;# key -> field dict
    variable disk           ;# key -> value currently in .env
    variable val            ;# key -> value bound to editor widgets
    variable envPath ""
    array set fields {}
    array set disk {}
    array set val {}
}

proc ::cfg::load {} {
    variable schema
    variable fields
    variable disk
    variable val
    variable envPath
    set envPath [::xa::path .env]
    set example [::xa::path .env.example]
    set schema [expr {[file exists $example]
        ? [::envfile::parseSchema [::xa::readFile $example]] : {}}]
    array unset fields
    foreach s $schema {
        foreach f [dict get $s fields] { set fields([dict get $f key]) $f }
    }
    array unset disk
    if {[file exists $envPath]} {
        array set disk [::envfile::parseEnv [::xa::readFile $envPath]]
    }
    # Keys present in .env but undocumented in .env.example get their own section.
    set extra {}
    foreach k [lsort [array names disk]] {
        if {![info exists fields($k)]} {
            set f [dict create key $k default "" optional 1 type [::envfile::fieldType $k ""] \
                desc "Not documented in .env.example."]
            set fields($k) $f
            lappend extra $f
        }
    }
    if {[llength $extra]} {
        lappend schema [dict create title "Undocumented (.env only)" desc "" fields $extra]
    }
    array unset val
    foreach k [array names fields] {
        set val($k) [expr {[info exists disk($k)] ? $disk($k) : ""}]
    }
}

# Value the platform will actually see: .env, else the live default from
# .env.example (commented-out examples are NOT defaults).
proc ::cfg::effective {key} {
    variable disk
    variable fields
    if {[info exists disk($key)]} { return $disk($key) }
    if {[info exists fields($key)] && ![dict get $fields($key) optional]} {
        return [dict get $fields($key) default]
    }
    return ""
}

proc ::cfg::isSet {key} {
    variable disk
    return [info exists disk($key)]
}

# Pending edits: key -> new value (or the unset sentinel).
proc ::cfg::changes {} {
    variable val
    variable disk
    set ch [dict create]
    foreach k [lsort [array names val]] {
        set v $val($k)
        if {[info exists disk($k)]} {
            if {$v ne $disk($k)} { dict set ch $k $v }
        } elseif {$v ne ""} {
            dict set ch $k $v
        }
    }
    return $ch
}

proc ::cfg::revert {} {
    variable val
    variable disk
    foreach k [array names val] {
        set val($k) [expr {[info exists disk($k)] ? $disk($k) : ""}]
    }
}

proc ::cfg::apply {} {
    variable envPath
    set ch [changes]
    if {![dict size $ch]} { return [list 0 ""] }
    set backup [::envfile::save $envPath $ch]
    load
    return [list [dict size $ch] $backup]
}

# Set one key immediately (used by toggles such as module feature flags).
proc ::cfg::setNow {key value} {
    variable envPath
    set backup [::envfile::save $envPath [dict create $key $value]]
    load
    return $backup
}

# ---------------------------------------------------------------------------
# ::reg — the canonical module list, read from src/modules/registry.js.
# ---------------------------------------------------------------------------
namespace eval ::reg {
    variable modules {}   ;# list of dicts {name prefix schema socketNs flag}
    # Flag-gated modules load inert until their flag is true (see CLAUDE.md).
    variable flags {plugins PLUGINS_ENABLED lowcode LOWCODE_ENABLED cortex CORTEX_ENABLED}
    variable about {
        ca        "Certificate authority + token issuance/validation"
        auth      "Identity, sessions, OAuth2/OIDC, MFA"
        spark     "E2EE messaging, calls, threads"
        nexus     "Groups, events, calendar (CalDAV/CardDAV)"
        filevault "File storage, versions, previews"
        vault     "Secrets management"
        timeline  "Posts, feeds, comments"
        prefetch  "Feed/timeline prefetch cache"
        moderator "Moderation pipeline, rules, notifications"
        live      "Live streaming, WebRTC rooms, recordings"
        atproto   "Bluesky / AT-Proto bridge + labeler"
        plugins   "Manifest-driven plugin hook bus"
        lowcode   "Low-code entities, forms, flows"
        cortex    "Local-LLM agents and guardrails"
    }
}

proc ::reg::load {} {
    variable modules
    variable flags
    set modules {}
    set js [::xa::readFile [::xa::path src modules registry.js]]
    set re {\{\s*name:\s*'([^']+)',\s*prefix:\s*'([^']+)',\s*schema:\s*'([^']+)',\s*entry:\s*'([^']+)',\s*socketNs:\s*(null|\[[^\]]*\])}
    foreach {- name prefix schema entry ns} [regexp -all -inline $re $js] {
        set nsl [regexp -all -inline {/[A-Za-z0-9_-]+} $ns]
        set flag [expr {[dict exists $flags $name] ? [dict get $flags $name] : ""}]
        lappend modules [dict create name $name prefix $prefix schema $schema entry $entry \
            socketNs $nsl flag $flag]
    }
}

proc ::reg::get {name} {
    variable modules
    foreach m $modules { if {[dict get $m name] eq $name} { return $m } }
    return {}
}

proc ::reg::enabled {name} {
    set flag [dict get [get $name] flag]
    if {$flag eq ""} { return 1 }
    return [string equal -nocase [::cfg::effective $flag] true]
}

proc ::reg::about {name} {
    variable about
    return [expr {[dict exists $about $name] ? [dict get $about $name] : ""}]
}

# ---------------------------------------------------------------------------
# ::dk — docker compose services (core + extras/optional/cortex profiles).
# ---------------------------------------------------------------------------
namespace eval ::dk {
    variable services {}   ;# service names from `compose config --services`
    variable state         ;# service -> dict {state status health ports container}
    variable daemon unknown ;# up | down | unavailable | unknown
    variable profiles {--profile extras --profile optional --profile cortex}
    array set state {}
}

proc ::dk::compose {args} {
    variable profiles
    return [list docker compose {*}$profiles {*}$args]
}

# The service list is parsed locally from docker-compose.yml — no daemon needed.
proc ::dk::load {onDone} {
    if {![::xa::have docker]} {
        set ::dk::daemon unavailable
        {*}$onDone
        return
    }
    ::xa::run [compose config --services] [list ::dk::_loaded $onDone] -timeout 15000
}

proc ::dk::_loaded {onDone code out} {
    variable services
    if {$code == 0} {
        set services [lsort [regexp -all -inline {[A-Za-z0-9_.-]+} $out]]
    }
    {*}$onDone
}

proc ::dk::refresh {onDone} {
    variable daemon
    variable inflight
    if {$daemon eq "unavailable"} { {*}$onDone; return }
    if {[info exists inflight] && $inflight} return
    set inflight 1
    ::xa::run [compose ps -a --format json] [list ::dk::_refreshed $onDone] -timeout 10000
}

proc ::dk::_refreshed {onDone code out} {
    variable state
    variable daemon
    variable inflight
    set inflight 0
    array unset state
    if {$code != 0} {
        set daemon down
        {*}$onDone
        return
    }
    set daemon up
    set out [string trim $out]
    # Compose v2.21+ prints one JSON object per line; older versions an array.
    set rows {}
    if {[string index $out 0] eq "\["} {
        catch {set rows [::xa::json2dict $out]}
    } else {
        foreach line [split $out \n] {
            if {[string trim $line] eq ""} continue
            if {![catch {::xa::json2dict $line} d]} { lappend rows $d }
        }
    }
    foreach r $rows {
        if {![dict exists $r Service]} continue
        set ports {}
        if {[dict exists $r Publishers]} {
            foreach p [dict get $r Publishers] {
                if {[dict exists $p PublishedPort] && [dict get $p PublishedPort] > 0} {
                    lappend ports "[dict get $p PublishedPort]→[dict get $p TargetPort]"
                }
            }
        }
        set state([dict get $r Service]) [dict create \
            state [dict getdef $r State ""] status [dict getdef $r Status ""] \
            health [dict getdef $r Health ""] container [dict getdef $r Name ""] \
            image [dict getdef $r Image ""] ports [lsort -unique $ports]]
    }
    {*}$onDone
}

proc ::dk::stateOf {svc} {
    variable state
    variable daemon
    if {$daemon ne "up"} { return $daemon }
    if {![info exists state($svc)]} { return "not created" }
    return [dict get $state($svc) state]
}

# dict getdef is Tcl 8.7+/9; provide it on 8.6.
if {[catch {dict getdef {a 1} a 0}]} {
    proc ::tcl::dict::getdef {d args} {
        set def [lindex $args end]
        set path [lrange $args 0 end-1]
        if {[dict exists $d {*}$path]} { return [dict get $d {*}$path] }
        return $def
    }
    namespace ensemble configure dict -map [dict replace \
        [namespace ensemble configure dict -map] getdef ::tcl::dict::getdef]
}
