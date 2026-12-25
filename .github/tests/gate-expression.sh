#!/usr/bin/env bash
# Read a GitHub expression's boolean structure. Shared by the guards on the govulncheck and test
# job gates (devantler-tech/ksail#6373). Sourced.

# Rewrite function-call parentheses — `format('refs/heads/{0}', x)` — into angle brackets,
# preserving their contents. Without this the call's parens are indistinguishable from
# grouping parens, which both hides the real group and makes `default_branch` (an argument
# to such a call) impossible to attribute to the group it actually guards.
# Separate function-call parentheses from boolean grouping without changing arguments.
defun() {
  local s="$1" prev=""
  while [[ "$s" != "$prev" ]]; do
    prev="$s"
    s="$(sed -E 's/([A-Za-z_][A-Za-z0-9_.-]*)\(([^()]*)\)/\1<\2>/g' <<<"$s")"
  done
  printf '%s' "$s"
}

# Repeatedly delete innermost parenthesised groups, leaving only the top-level conjuncts. A
# term that survives this is AND-ed at the top level and can therefore veto the job on its
# own, whatever else the gate says.
# Remove nested boolean groups to expose conditions that gate every arm.
strip_groups() {
  local s="$1" prev=""
  while [[ "$s" != "$prev" ]]; do
    prev="$s"
    s="$(sed -E 's/\([^()]*\)/ /g' <<<"$s")"
  done
  printf '%s' "$s"
}

# Split a parenthesised group into its top-level `||` arms, one per line. Balance-scanned
# rather than split on `||`, because an arm may itself contain a parenthesised `||`.
# Emit only top-level OR arms while preserving nested expressions.
split_arms() {
  awk '
    {
      s = $0
      # Strip one enclosing layer of parens, but only when the leading "(" is the partner
      # of the trailing ")" — in "(a) || (b)" it is not, and stripping would corrupt.
      if (substr(s, 1, 1) == "(") {
        d = 0
        for (i = 1; i <= length(s); i++) {
          c = substr(s, i, 1)
          if (c == "(") d++
          else if (c == ")") { d--; if (d == 0) break }
        }
        if (i == length(s)) s = substr(s, 2, length(s) - 2)
      }
      depth = 0; arm = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "(") depth++
        else if (c == ")") depth--
        if (depth == 0 && c == "|" && substr(s, i + 1, 1) == "|") {
          print arm; arm = ""; i++; continue
        }
        arm = arm c
      }
      print arm
    }' <<<"$1"
}

# Extract the OUTERMOST parenthesised group containing the path-filter term, by
# balance-scanning rather than by regex. A regex bounded with `[^()]*` can only match a
# group with no nesting, so it silently returns the INNERMOST group — and both
# guarded gates legitimately nest.
# Find the enclosing boolean group that contains the requested term.
outer_group_with() {
  awk -v needle="$2" '
    { s = $0; depth = 0; start = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "(") { if (depth == 0) start = i; depth++ }
        else if (c == ")") {
          depth--
          if (depth == 0 && start > 0) {
            g = substr(s, start, i - start + 1)
            if (index(g, needle) > 0) { print g; exit }
          }
        }
      }
    }' <<<"$1"
}
