# envfile.tcl — .env.example schema parsing and in-place .env editing.
#
# The schema is derived from .env.example rather than hand-maintained (unlike
# scripts/setup-tui.js), so new env vars show up in the Configuration Editor
# automatically. Pure Tcl, no Tk — covered by tests/envfile.test.

namespace eval ::envfile {
    # Keys the console refuses to write: the gateway refuses to boot when
    # CORTEX_ASYNC_ROLE is set in .env (worker aliases set it themselves).
    variable forbidden {CORTEX_ASYNC_ROLE}
}

# Strip an unquoted inline comment and surrounding quotes, dotenv-style.
proc ::envfile::parseValue {raw} {
    set raw [string trim $raw]
    set q [string index $raw 0]
    if {$q eq "\"" || $q eq "'"} {
        set end [string first $q $raw 1]
        if {$end > 0} {
            set v [string range $raw 1 [expr {$end - 1}]]
            if {$q eq "\""} { set v [string map {\\n \n \\\" \"} $v] }
            return $v
        }
    }
    regsub {\s+#.*$} $raw {} raw
    return [string trim $raw]
}

# Quote a value for writing so dotenv reads it back verbatim.
proc ::envfile::formatValue {v} {
    if {[regexp {^[A-Za-z0-9_./:@,+=*%~-]*$} $v]} { return $v }
    if {[string first ' $v] < 0 && [string first "\n" $v] < 0} { return "'$v'" }
    return "\"[string map [list \\ \\\\ \" \\\" \n \\n] $v]\""
}

proc ::envfile::isSecret {key} {
    if {[regexp {_(PATH|FILE|DIR|URL|ENABLED|TTL|MS|SECONDS)$} $key]} { return 0 }
    return [regexp {SECRET|PASSWORD|PASSWD|TOKEN|API_KEY|APIKEY|PRIVATE|CREDENTIAL|_KEY$} $key]
}

# Infer an editor type from the key name and documented default.
proc ::envfile::fieldType {key def} {
    if {[isSecret $key]} { return secret }
    if {[string tolower $def] in {true false} || [regexp {_ENABLED$} $key]} { return bool }
    if {[regexp {_PORT$} $key] || ([string is integer -strict $def] && $def ne "")} { return number }
    return text
}

# Parse .env.example text into a list of sections:
#   {title T desc D fields {{key K default V optional 0|1 desc D type T} ...}}
proc ::envfile::parseSchema {text} {
    set sections {}
    set cur [dict create title General desc "" fields {}]
    set pending {}
    set seen [dict create]
    foreach line [split $text \n] {
        set line [string trimright $line]
        if {[regexp {^#\s*={3,}} $line]} { set pending {}; continue }
        if {[regexp {^#\s*-{2,}\s*(.+)$} $line -> title]} {
            # (Tcl REs take greediness from the first quantifier, so trim the
            # trailing rule of dashes here rather than in the pattern.)
            regsub {[\s-]+$} $title {} title
            if {[llength [dict get $cur fields]] || [dict get $cur desc] ne ""} {
                lappend sections $cur
            }
            set cur [dict create title $title desc "" fields {}]
            set pending {}
            continue
        }
        set optional -1
        if {[regexp {^([A-Z][A-Z0-9_]*)=(.*)$} $line -> key raw]} {
            set optional 0
        } elseif {[regexp {^#\s?([A-Z][A-Z0-9_]*)=(.*)$} $line -> key raw]} {
            set optional 1
        }
        if {$optional >= 0} {
            set inline ""
            regexp {\s#\s*(.*)$} $raw -> inline
            set desc [string trim [join [concat $pending [list $inline]] " "]]
            set pending {}
            if {[dict exists $seen $key]} {
                # Same key documented twice (commented example + live line):
                # the live occurrence wins for "optional".
                if {!$optional} { dict set seen $key optional 0 }
                continue
            }
            set def [parseValue $raw]
            dict set seen $key [dict create section [llength $sections] optional $optional]
            dict lappend cur fields [dict create key $key default $def optional $optional \
                desc $desc type [fieldType $key $def]]
            continue
        }
        if {[regexp {^#\s?(.*)$} $line -> c]} {
            lappend pending [string trim $c]
            continue
        }
        if {[string trim $line] eq ""} {
            if {![llength [dict get $cur fields]] && [llength $pending]} {
                dict set cur desc [string trim "[dict get $cur desc] [join $pending { }]"]
            }
            set pending {}
        }
    }
    if {[llength [dict get $cur fields]]} { lappend sections $cur }
    # Fold "optional" corrections back in (a key seen live after its example).
    set out {}
    foreach s $sections {
        set fields {}
        foreach f [dict get $s fields] {
            dict set f optional [dict get $seen [dict get $f key] optional]
            lappend fields $f
        }
        dict set s fields $fields
        lappend out $s
    }
    return $out
}

# Read a .env file's active assignments into a dict (last one wins).
proc ::envfile::parseEnv {text} {
    set d [dict create]
    foreach line [split $text \n] {
        if {[regexp {^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$} $line -> k raw]} {
            dict set d $k [parseValue $raw]
        }
    }
    return $d
}

# Apply edits to .env text in place, preserving comments and ordering.
#   changes — dict key -> value; a value of the sentinel \x00unset removes the key.
# New keys are appended under a marker comment. Returns the new text.
proc ::envfile::applyChanges {text changes} {
    variable forbidden
    foreach k [dict keys $changes] {
        if {$k in $forbidden} { error "$k must not be set in .env (worker aliases set it)" }
        if {![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $k]} { error "invalid key: $k" }
    }
    set lines [split $text \n]
    if {[lindex $lines end] eq ""} { set lines [lrange $lines 0 end-1] }
    set out {}
    set done [dict create]
    foreach line $lines {
        if {[regexp {^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=} $line -> k]
            && [dict exists $changes $k]} {
            if {[dict exists $done $k]} continue   ;# collapse duplicates
            dict set done $k 1
            set v [dict get $changes $k]
            if {$v eq "\x00unset"} continue
            lappend out "$k=[formatValue $v]"
            continue
        }
        lappend out $line
    }
    set added {}
    dict for {k v} $changes {
        if {[dict exists $done $k] || $v eq "\x00unset"} continue
        lappend added "$k=[formatValue $v]"
    }
    if {[llength $added]} {
        if {[llength $out] && [lindex $out end] ne ""} { lappend out "" }
        lappend out "# ---- Added by Exprsn Platform Manager ([clock format [clock seconds] -format {%Y-%m-%d}])"
        lappend out {*}$added
    }
    return "[join $out \n]\n"
}

# Write changes to a .env file, taking a timestamped backup first (.env.* is
# gitignored). Returns the backup path, or "" when the file didn't exist.
proc ::envfile::save {path changes} {
    set text ""
    set backup ""
    if {[file exists $path]} {
        set text [::xa::readFile $path]
        set backup "$path.bak-[clock format [clock seconds] -format %Y%m%d-%H%M%S]"
        file copy -force $path $backup
    }
    set tmp "$path.tmp-[pid]"
    ::xa::writeFile $tmp [applyChanges $text $changes]
    catch {file attributes $tmp -permissions 0o600}
    file rename -force $tmp $path
    return $backup
}

proc ::envfile::randomSecret {{bytes 32}} {
    if {![catch {exec openssl rand -hex $bytes} out]} { return [string trim $out] }
    set s ""
    for {set i 0} {$i < $bytes} {incr i} { append s [format %02x [expr {int(rand() * 256)}]] }
    return $s
}
