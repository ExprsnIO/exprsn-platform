# Headless unit tests for the Exprsn Platform Manager (no display needed).
#   npm run admin:test
package require tcltest 2
namespace import ::tcltest::*
package require json

set here [file dirname [file normalize [info script]]]
set lib [file join $here .. lib]
foreach f {util envfile platform procmgr} { source -encoding utf-8 [file join $lib $f.tcl] }
# procmgr logs through ::ui::log; stub it.
namespace eval ::ui { proc log {args} {} }
set repo [file normalize [file join $here .. .. ..]]
set tmp [makeDirectory xa-tests]

# --- envfile: value parsing / formatting ------------------------------------
test parseValue-1 {unquoted with inline comment} {
    ::envfile::parseValue {8080      # plain HTTP -> 301}
} 8080
test parseValue-2 {double-quoted keeps #, expands \n} {
    ::envfile::parseValue {"a # b\nc"}
} "a # b\nc"
test parseValue-3 {single-quoted literal} {
    ::envfile::parseValue {'x\ny # z'}
} {x\ny # z}
test parseValue-4 {hash without leading space is part of value} {
    ::envfile::parseValue {abc#def}
} abc#def
test formatValue-1 {plain stays bare} { ::envfile::formatValue https://localhost:8443/ca } https://localhost:8443/ca
test formatValue-2 {spaces get single quotes} { ::envfile::formatValue {a b} } {'a b'}
test formatValue-3 {quote + space -> double quotes, escaped} {
    ::envfile::formatValue {it's "x"}
} {"it's \"x\""}
test formatValue-roundtrip {format then parse is identity} {
    set bad {}
    foreach v [list plain {two words} {has # hash} {it's} {q"uote} {a=b} {} {tab	x}] {
        if {[::envfile::parseValue [::envfile::formatValue $v]] ne $v} { lappend bad $v }
    }
    set bad
} {}

test isSecret-1 {secret detection} {
    lmap k {JWT_SECRET DB_PASSWORD TLS_KEY_PATH SENDGRID_API_KEY METRICS_TOKEN HTTPS_PORT CORTEX_ENABLED ATPROTO_SIGNING_KEY} {
        ::envfile::isSecret $k
    }
} {1 1 0 1 1 0 0 1}

# --- envfile: schema --------------------------------------------------------
test schema-1 {sections, comments, optional examples, inline comments} {
    set s [::envfile::parseSchema [join {
        "# ==========="
        "# Banner"
        "# ==========="
        "NODE_ENV=development"
        ""
        "# ---- HTTPS edge (the ONLY port) -----------"
        "# Bind address."
        "HOST=0.0.0.0"
        "HTTP_REDIRECT_PORT=8080      # 0 disables."
        "# CORS_ORIGIN=https://a,https://b"
        "TLS_ENABLED=true"
    } \n]]
    list [lmap x $s {dict get $x title}] \
        [lmap f [dict get [lindex $s 1] fields] {list [dict get $f key] [dict get $f default] [dict get $f optional] [dict get $f type]}] \
        [dict get [lindex [dict get [lindex $s 1] fields] 0] desc] \
        [dict get [lindex [dict get [lindex $s 1] fields] 1] desc]
} {{General {HTTPS edge (the ONLY port)}} {{HOST 0.0.0.0 0 text} {HTTP_REDIRECT_PORT 8080 0 number} {CORS_ORIGIN https://a,https://b 1 text} {TLS_ENABLED true 0 bool}} {Bind address.} {0 disables.}}

test schema-2 {key documented as example then live is not optional} {
    set s [::envfile::parseSchema "# ---- A ----\n# FOO=1\nFOO=2\n"]
    set f [lindex [dict get [lindex $s 0] fields] 0]
    list [llength [dict get [lindex $s 0] fields]] [dict get $f optional] [dict get $f default]
} {1 0 1}

test schema-repo {every key in the repo's .env.example is covered} {
    set text [::xa::readFile [file join $repo .env.example]]
    set want [lsort -unique [regexp -all -inline -line {^#? ?[A-Z][A-Z0-9_]*(?==)} $text]]
    set want [lsort -unique [lmap k $want {string trimleft $k "# "}]]
    set got {}
    foreach s [::envfile::parseSchema $text] {
        foreach f [dict get $s fields] { lappend got [dict get $f key] }
    }
    set missing {}
    foreach k $want { if {$k ni $got} { lappend missing $k } }
    set missing
} {}

# --- envfile: in-place edits ------------------------------------------------
set sample "# header\nA=1\n# comment\nB='two words'   \nexport C=3\nA=dup\n"
test apply-1 {replace in place, keep comments, collapse duplicates} {
    ::envfile::applyChanges $sample {A 9}
} "# header\nA=9\n# comment\nB='two words'   \nexport C=3\n"
test apply-2 {unset removes the line} {
    ::envfile::applyChanges $sample [dict create B \x00unset]
} "# header\nA=1\n# comment\nexport C=3\nA=dup\n"
test apply-3 {new keys appended under a marker} {
    set out [::envfile::applyChanges "A=1\n" {NEW_KEY {x y}}]
    list [string match "A=1\n\n# ---- Added by Exprsn Platform Manager*\nNEW_KEY='x y'\n" $out]
} 1
test apply-4 {CORTEX_ASYNC_ROLE is refused} -body {
    ::envfile::applyChanges "" {CORTEX_ASYNC_ROLE worker}
} -returnCodes error -match glob -result {CORTEX_ASYNC_ROLE must not*}
test apply-5 {invalid key refused} -body {
    ::envfile::applyChanges "" {{bad key} 1}
} -returnCodes error -match glob -result {invalid key*}
test apply-roundtrip {parseEnv reads back what applyChanges wrote} {
    set v {p@ss w0rd #1 "q"}
    dict get [::envfile::parseEnv [::envfile::applyChanges $sample [dict create B $v]]] B
} {p@ss w0rd #1 "q"}

test save-1 {save backs up, writes 0600, applies} {
    set p [file join $tmp env1]
    ::xa::writeFile $p "A=1\n"
    set backup [::envfile::save $p {A 2}]
    list [file exists $backup] [::xa::readFile $backup] [::xa::readFile $p] \
        [format %o [expr {[file attributes $p -permissions] & 0o777}]]
} [list 1 "A=1\n" "A=2\n" 600]
test save-2 {save creates a missing file, no backup} {
    set p [file join $tmp env2]
    file delete -force $p
    list [::envfile::save $p {A 1}] [string match "*A=1\n" [::xa::readFile $p]]
} {{} 1}

# --- procmgr ----------------------------------------------------------------
test scriptArgv-1 {plain node script} { ::pm::scriptArgv {node services/live/src/worker.js} } {node services/live/src/worker.js}
test scriptArgv-2 {env prefix becomes env(1)} {
    ::pm::scriptArgv {CORTEX_ASYNC_ROLE=worker node services/cortex/src/worker.js}
} {env CORTEX_ASYNC_ROLE=worker node services/cortex/src/worker.js}
test scriptArgv-3 {shell constructs are skipped} { ::pm::scriptArgv {npm run a && npm run b} } {}
test scriptArgv-4 {non-node commands are skipped} { ::pm::scriptArgv {bash scripts/x.sh} } {}

test pm-load {every worker:* alias in package.json becomes a service} {
    ::xa::setRoot $repo
    ::cfg::load
    ::pm::load
    set pkg [::json::json2dict [::xa::readFile [file join $repo package.json]]]
    set want [lsort [lmap k [dict keys [dict get $pkg scripts]] {
        if {![string match worker:* $k]} continue
        string range $k 7 end
    }]]
    list [lindex $::pm::order 0] [expr {[lsort [lrange $::pm::order 1 end]] eq $want}]
} {gateway 1}

test pm-lifecycle {start, detect, stop a managed process} -setup {
    set ::pm::services(fake) [dict create label fake kind worker \
        argv {sh -c {sleep 30}} script {sleep 30} npm fake]
    lappend ::pm::order fake
    set ::pm::state(fake) [dict create status stopped pid "" etime "" external 0]
} -body {
    set pid [::pm::start fake]
    set ::done ""
    ::pm::refresh {set ::done 1}
    vwait ::done
    set s1 [::pm::status fake]
    ::pm::stop fake {apply {{id ok} {set ::stopped $ok}}}
    vwait ::stopped
    list [string is integer -strict $pid] $s1 $::stopped [file exists [::pm::pidFile fake]] [::pm::alive $pid]
} -cleanup {
    catch {::pm::kill9 fake}
    file delete -force [::pm::logFile fake]
    set ::pm::order [lrange $::pm::order 0 end-1]
    unset ::pm::services(fake) ::pm::state(fake)
} -result {1 running 1 0 0}

# --- registry + cfg ---------------------------------------------------------
test reg-load {registry.js parses to 14 modules with gated flags} {
    ::reg::load
    list [llength $::reg::modules] \
        [dict get [::reg::get cortex] flag] [dict get [::reg::get moderator] socketNs] \
        [dict get [::reg::get auth] flag]
} {14 CORTEX_ENABLED {/moderation /notifications} {}}

test cfg-effective {commented examples are not defaults} {
    set ::cfg::fields(XA_T1) {key XA_T1 default 7 optional 0}
    set ::cfg::fields(XA_T2) {key XA_T2 default 7 optional 1}
    list [::cfg::effective XA_T1] [::cfg::effective XA_T2]
} {7 {}}

test runner-timeout {async runner kills a hung command} {
    set ::r ""
    ::xa::run {sleep 20} {apply {{code out} {set ::r $code}}} -timeout 300
    vwait ::r
    set ::r
} 124

# --- gateway lifecycle against a stand-in platform root ----------------------
# A temp checkout whose src/index.js is a tiny HTTPS server: exercises the real
# start -> listener detection -> /health -> SIGTERM path without Postgres/Redis.
testConstraint node [expr {[auto_execok node] ne "" && [auto_execok openssl] ne ""}]
test gateway-lifecycle {start, detect listener, GET /health, stop} -constraints node -setup {
    set fake [makeDirectory fake-root]
    file mkdir [file join $fake src modules]
    ::xa::writeFile [file join $fake package.json] {{"name":"fake","scripts":{"start":"node src/index.js"}}}
    file copy -force [file join $repo src modules registry.js] [file join $fake src modules registry.js]
    exec openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=localhost -days 1 \
        -keyout [file join $fake t.key] -out [file join $fake t.crt] 2>/dev/null
    set port [expr {20000 + [pid] % 20000}]
    ::xa::writeFile [file join $fake .env] "HTTPS_PORT=$port\nNODE_ENV=development\n"
    ::xa::writeFile [file join $fake src index.js] [string map [list @CRT@ [file join $fake t.crt] @KEY@ [file join $fake t.key]] {
const fs = require('fs');
const port = Number(require('fs').readFileSync('.env', 'utf8').match(/HTTPS_PORT=(\d+)/)[1]);
require('https').createServer({ cert: fs.readFileSync('@CRT@'), key: fs.readFileSync('@KEY@') },
  (req, res) => { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify({ status: 'ok', tls: process.env.NODE_TLS_REJECT_UNAUTHORIZED })); })
  .listen(port, () => console.log('listening ' + port));
process.on('SIGTERM', () => { console.log('bye'); process.exit(0); });
}]
    ::xa::setRoot $fake
    ::cfg::load
    ::pm::load
} -body {
    ::pm::start gateway
    # Poll until the listener is seen (max ~10s).
    for {set i 0} {$i < 40} {incr i} {
        set ::done 0
        ::pm::refresh {set ::done 1}
        vwait ::done
        if {[::pm::status gateway] eq "running"} break
        after 250
    }
    set st [::pm::status gateway]
    set ext [dict get $::pm::state(gateway) external]
    set ::h ""
    ::xa::httpGet "https://localhost:[::pm::gatewayPort]/health" {apply {{ok code body} {set ::h [list $ok $code $body]}}}
    vwait ::h
    lassign $::h ok code body
    ::pm::stop gateway {apply {{id ok} {set ::stopped $ok}}}
    vwait ::stopped
    list $st $ext $ok $code [dict get [::json::json2dict $body] tls] $::stopped \
        [string match "*listening*bye*" [::pm::tail gateway]]
} -cleanup {
    catch {::pm::kill9 gateway}
    ::xa::setRoot $repo
} -result {running 0 1 200 0 1 1}

cleanupTests
