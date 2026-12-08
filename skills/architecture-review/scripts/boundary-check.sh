#!/bin/sh
# boundary-check.sh - heuristic boundary check for an Elixir umbrella project.
#
# Reports, for every app under apps/:
#   CYCLE       two apps that declare each other as in_umbrella dependencies
#   UNDECLARED  code in one app naming another app's modules without declaring
#               the dependency in mix.exs (includes names inside strings, such
#               as an Oban worker given as "Billing.Workers.Charge")
#   INTERNAL    code in one app naming a nested module of another app
#               (Orders.Schemas.Order) instead of its public module (Orders)
#
# It reads files only. It does not compile or run project code.
#
# Usage: boundary-check.sh [--strict] [--allow REGEX] [UMBRELLA_ROOT]
#   --strict       INTERNAL findings also fail the run
#   --allow REGEX  extended regex of nested modules that are part of a public
#                  contract, e.g. 'Orders\.(OrderSummary|IntegrationEvents)'
#
# Exit status: 0 clean, 1 findings, 2 usage error.
#
# Limits: an app's namespace is assumed to be its name camelized (orders_web ->
# OrdersWeb). Aliased references (alias Orders.Schemas.Order, then Order) are
# caught at the alias line only. Treat the output as leads for a review, not
# as proof.

set -u

strict=0
allow=''
root='.'

while [ $# -gt 0 ]; do
  case "$1" in
    --strict) strict=1 ;;
    --allow)
      [ $# -ge 2 ] || { echo "boundary-check: --allow needs a value" >&2; exit 2; }
      allow=$2
      shift
      ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "boundary-check: unknown option $1" >&2; exit 2 ;;
    *) root=$1 ;;
  esac
  shift
done

if [ ! -d "$root/apps" ]; then
  echo "boundary-check: no apps/ directory in $root (not an umbrella root)" >&2
  exit 2
fi

camelize() {
  printf '%s\n' "$1" | awk -F_ '{
    out = ""
    for (i = 1; i <= NF; i++) out = out toupper(substr($i, 1, 1)) substr($i, 2)
    print out
  }'
}

# Declared in_umbrella dependencies of one app, one per line.
declared_deps() {
  grep -oE '\{[[:space:]]*:[a-z0-9_]+[^{}]*in_umbrella:[[:space:]]*true' \
    "$root/apps/$1/mix.exs" 2>/dev/null |
    sed 's/^{[[:space:]]*:\([a-z0-9_]*\).*/\1/' | sort -u
}

apps=$(for d in "$root"/apps/*/; do
  [ -f "${d}mix.exs" ] && basename "$d"
done | sort)

if [ -z "$apps" ]; then
  echo "boundary-check: no apps with a mix.exs under $root/apps" >&2
  exit 2
fi

fail=0
warn=0

echo "== Declared dependencies =="
for app in $apps; do
  deps=$(declared_deps "$app" | tr '\n' ' ')
  printf '%s -> %s\n' "$app" "${deps:-(none)}"
done

echo
echo "== Findings =="

for app in $apps; do
  for dep in $(declared_deps "$app"); do
    # Report each pair once.
    if [ "$app" \< "$dep" ] && declared_deps "$dep" | grep -qx "$app"; then
      echo "CYCLE       $app <-> $dep declare each other"
      fail=1
    fi
  done
done

for app in $apps; do
  [ -d "$root/apps/$app/lib" ] || continue
  deps=$(declared_deps "$app")

  for other in $apps; do
    [ "$other" = "$app" ] && continue
    ns=$(camelize "$other")

    # Lines naming the other app's namespace, comment lines removed.
    hits=$(grep -rnE --include='*.ex' --include='*.exs' --include='*.heex' \
      "(^|[^A-Za-z0-9_.])${ns}(\.|[^A-Za-z0-9_]|\$)" "$root/apps/$app/lib" 2>/dev/null |
      grep -vE '^[^:]+:[0-9]+:[[:space:]]*#')
    [ -n "$hits" ] || continue

    if ! printf '%s\n' "$deps" | grep -qx "$other"; then
      printf '%s\n' "$hits" | while IFS= read -r line; do
        echo "UNDECLARED  $app -> $other  $line"
      done
      fail=1
      continue
    fi

    internal=$(printf '%s\n' "$hits" | grep -E "(^|[^A-Za-z0-9_.])${ns}\.[A-Z]")
    if [ -n "$allow" ] && [ -n "$internal" ]; then
      internal=$(printf '%s\n' "$internal" | grep -vE "$allow")
    fi
    if [ -n "$internal" ]; then
      printf '%s\n' "$internal" | while IFS= read -r line; do
        echo "INTERNAL    $app -> $other  $line"
      done
      warn=1
    fi
  done
done

if [ "$fail" -eq 0 ] && [ "$warn" -eq 0 ]; then
  echo "none"
fi

echo
if [ "$fail" -ne 0 ]; then
  echo "Result: FAILED (cycles or undeclared dependencies)"
  exit 1
fi
if [ "$warn" -ne 0 ]; then
  if [ "$strict" -eq 1 ]; then
    echo "Result: FAILED (internal references, --strict)"
    exit 1
  fi
  echo "Result: PASSED with internal references to review"
  exit 0
fi
echo "Result: PASSED"
