# icons.tcl — inline SVG icon set. Tk 9 renders SVG photos natively; on Tk 8.6
# (no SVG) ::icons::get returns "" and widgets fall back to text only.

namespace eval ::icons {
    variable svg
    variable supported [expr {![catch {
        image delete [image create photo -format svg \
            -data {<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"/>}]
    }]}]
    array set svg {
        server  {<rect x="3" y="3" width="18" height="7" rx="1.5" fill="#64748b"/><rect x="3" y="14" width="18" height="7" rx="1.5" fill="#64748b"/><circle cx="7" cy="6.5" r="1.3" fill="#10b981"/><circle cx="7" cy="17.5" r="1.3" fill="#10b981"/><path d="M11 6.5h7M11 17.5h7" stroke="#cbd5e1" stroke-width="1.4"/>}
        gateway {<circle cx="12" cy="12" r="9" fill="none" stroke="#0066ff" stroke-width="2"/><ellipse cx="12" cy="12" rx="4" ry="9" fill="none" stroke="#0066ff" stroke-width="1.6"/><path d="M3 12h18M5 7.5h14M5 16.5h14" stroke="#0066ff" stroke-width="1.4"/>}
        module  {<rect x="3" y="3" width="8" height="8" rx="1.5" fill="#0066ff"/><rect x="13" y="3" width="8" height="8" rx="1.5" fill="#4a8cf7"/><rect x="3" y="13" width="8" height="8" rx="1.5" fill="#4a8cf7"/><rect x="13" y="13" width="8" height="8" rx="1.5" fill="#8b5cf6"/>}
        moduleoff {<rect x="3" y="3" width="8" height="8" rx="1.5" fill="#9ca3af"/><rect x="13" y="3" width="8" height="8" rx="1.5" fill="#cbd5e1"/><rect x="3" y="13" width="8" height="8" rx="1.5" fill="#cbd5e1"/><rect x="13" y="13" width="8" height="8" rx="1.5" fill="#9ca3af"/>}
        folder  {<path d="M2 6a2 2 0 0 1 2-2h5l2 2h9a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2z" fill="#f59e0b"/><path d="M2 9h20" stroke="#fbbf24" stroke-width="1.2"/>}
        worker  {<circle cx="12" cy="12" r="7.6" fill="none" stroke="#8b5cf6" stroke-width="4" stroke-dasharray="3 2.97"/><circle cx="12" cy="12" r="5.6" fill="#8b5cf6"/><circle cx="12" cy="12" r="2.2" fill="#ffffff"/>}
        container {<path d="M12 2l9 5v10l-9 5-9-5V7z" fill="#06b6d4"/><path d="M12 12l9-5M12 12v10M12 12L3 7" stroke="#ffffff" stroke-width="1.5" fill="none"/>}
        config  {<path d="M4 6h16M4 12h16M4 18h16" stroke="#475569" stroke-width="2" stroke-linecap="round"/><circle cx="9" cy="6" r="2.6" fill="#0066ff"/><circle cx="15" cy="12" r="2.6" fill="#0066ff"/><circle cx="7" cy="18" r="2.6" fill="#0066ff"/>}
        flag    {<path d="M5 21V3" stroke="#475569" stroke-width="2" stroke-linecap="round"/><path d="M6 4h13l-3.5 4.5L19 13H6z" fill="#10b981"/>}
        health  {<path d="M12 21s-8.5-5.3-8.5-11.2A4.7 4.7 0 0 1 12 7a4.7 4.7 0 0 1 8.5 2.8C20.5 15.7 12 21 12 21z" fill="#ef4444"/><path d="M5 12.5h4l1.5-3 3 6 1.5-3h4" stroke="#ffffff" stroke-width="1.6" fill="none" stroke-linejoin="round"/>}
        cert    {<rect x="2.5" y="4" width="19" height="13" rx="1.5" fill="#f8fafc" stroke="#475569" stroke-width="1.5"/><path d="M6 8.5h8M6 11.5h6" stroke="#475569" stroke-width="1.4"/><path d="M15.4 17.5L14.8 22l2.2-1.3 2.2 1.3-.6-4.5" fill="#d97706"/><circle cx="17" cy="15" r="3.3" fill="#f59e0b"/>}
        db      {<path d="M4 5.5v13c0 1.7 3.6 3 8 3s8-1.3 8-3v-13z" fill="#0284c7"/><ellipse cx="12" cy="5.5" rx="8" ry="3" fill="#38bdf8"/><path d="M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3" stroke="#bae6fd" stroke-width="1.2" fill="none"/>}
        logs    {<path d="M6 2h9l5 5v15H6z" fill="#f8fafc" stroke="#475569" stroke-width="1.5" stroke-linejoin="round"/><path d="M15 2v5h5" fill="none" stroke="#475569" stroke-width="1.5"/><path d="M9 11h8M9 14h8M9 17h5" stroke="#0066ff" stroke-width="1.5"/>}
        start   {<path d="M7 4l13 8-13 8z" fill="#10b981"/>}
        stop    {<rect x="5" y="5" width="14" height="14" rx="2" fill="#ef4444"/>}
        restart {<path d="M19.5 13A7.5 7.5 0 1 1 17 6.3" stroke="#0066ff" stroke-width="2.6" fill="none" stroke-linecap="round"/><path d="M20.5 2.5v7h-7z" fill="#0066ff"/>}
        browse  {<path d="M14 3h7v7" stroke="#0066ff" stroke-width="2" fill="none"/><path d="M21 3l-9 9" stroke="#0066ff" stroke-width="2"/><path d="M19 14v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2h5" stroke="#64748b" stroke-width="2" fill="none"/>}
        edit    {<path d="M4 20l1-5L16 4l4 4L9 19z" fill="#f59e0b"/><path d="M4 20l1-5 4 4z" fill="#475569"/>}
        apply   {<path d="M4 12.5l5 5L20 6" stroke="#10b981" stroke-width="3" fill="none" stroke-linecap="round" stroke-linejoin="round"/>}
        cancel  {<path d="M6 6l12 12M18 6L6 18" stroke="#ef4444" stroke-width="3" stroke-linecap="round"/>}
        help    {<circle cx="12" cy="12" r="9.5" fill="#0066ff"/><path d="M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.7.3-1 .8-1 1.5v.7" stroke="#ffffff" stroke-width="2" fill="none" stroke-linecap="round"/><circle cx="12" cy="17" r="1.2" fill="#ffffff"/>}
        refresh {<path d="M20 12a8 8 0 0 1-14.3 4.9M4 12a8 8 0 0 1 14.3-4.9" stroke="#0066ff" stroke-width="2.4" fill="none" stroke-linecap="round"/><path d="M19.5 3v5.5H14zM4.5 21v-5.5H10z" fill="#0066ff"/>}
        terminal {<rect x="2" y="4" width="20" height="16" rx="2" fill="#1e293b"/><path d="M6 9l3 3-3 3M11 15h6" stroke="#10b981" stroke-width="1.8" fill="none" stroke-linecap="round"/>}
        key     {<circle cx="8" cy="12" r="4.5" fill="none" stroke="#d97706" stroke-width="2.4"/><path d="M12.5 12H21M18 12v3.5M21 12v2.5" stroke="#d97706" stroke-width="2.4" stroke-linecap="round"/>}
        dot-running  {<circle cx="12" cy="12" r="6" fill="#10b981"/>}
        dot-starting {<circle cx="12" cy="12" r="6" fill="#f59e0b"/>}
        dot-stopping {<circle cx="12" cy="12" r="6" fill="#f59e0b"/>}
        dot-stopped  {<circle cx="12" cy="12" r="6" fill="none" stroke="#9ca3af" stroke-width="2.4"/>}
        dot-external {<circle cx="12" cy="12" r="6" fill="#06b6d4"/>}
        dot-down     {<circle cx="12" cy="12" r="6" fill="#ef4444"/>}
        dot-unknown  {<circle cx="12" cy="12" r="6" fill="#cbd5e1"/>}
    }
}

proc ::icons::get {name {size 16}} {
    variable svg
    variable supported
    if {!$supported || ![info exists svg($name)]} { return "" }
    set img ::icons::img-$name-$size
    if {$img ni [image names]} {
        set data "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" width=\"24\" height=\"24\">$svg($name)</svg>"
        image create photo $img -format [list svg -scaletoheight $size] -data $data
    }
    return $img
}

# Status -> dot icon name.
proc ::icons::dot {status {external 0}} {
    if {$external && $status eq "running"} { return dot-external }
    switch -- $status {
        running - healthy - up        { return dot-running }
        starting - stopping - restarting - created - paused { return dot-starting }
        stopped - exited - "not created" { return dot-stopped }
        down - dead - unhealthy       { return dot-down }
        default                       { return dot-unknown }
    }
}
