#!/bin/sh
# Launch the Exprsn Platform Manager with a usable wish (Tk >= 8.6).
# macOS's /usr/bin/wish is Tk 8.5 and is killed by current macOS, so prefer
# Homebrew's tcl-tk. Override with WISH=/path/to/wish.
here="$(cd "$(dirname "$0")" && pwd)"
for w in "$WISH" /opt/homebrew/bin/wish /usr/local/bin/wish /opt/homebrew/opt/tcl-tk/bin/wish wish9.0 wish8.6 wish; do
  [ -n "$w" ] || continue
  p="$(command -v "$w" 2>/dev/null)" || continue
  case "$p" in /usr/bin/wish) [ "$(uname)" = Darwin ] && continue ;; esac
  if [ "$1" = "--test" ]; then
    # Headless unit tests: use the tclsh that ships beside this wish.
    exec "$(dirname "$p")/tclsh$(basename "$p" | sed 's/^wish//')" "$here/tests/all.tcl"
  fi
  exec "$p" "$here/exprsn-admin.tcl" "$@"
done
echo "No usable wish (Tk >= 8.6) found. macOS: brew install tcl-tk   Debian/Ubuntu: apt install tk tcllib" >&2
exit 1
