# What a decoded workflow reads, one line each: `secrets NAME` and `vars NAME`, `secrets *` and `vars *` for
# a context that is taken whole or with a name that only a run knows, and `inherit` for `secrets: inherit`.
# scripts/apply-actions-secrets.sh refuses to remove a name that this reports. An expression that cannot be
# told apart from the text around it is an error, never an expression that reads nothing, and so is an
# expression in a key, because only a run knows what that key is.

# What stands between ${{ and }}. A quoted }} does not end it.
def expressions:
  if any(.. | objects | keys_unsorted[]; contains("${{")) then error("an expression in a key") else . end |
  .. | strings | . as $text |
  [match("\\$\\{\\{((?:[^'}]|'[^']*'|\\}(?!\\}))*)\\}\\}"; "g").captures[0].string] |
  if length == ([$text | match("\\$\\{\\{"; "g")] | length) then .[] else error("an unreadable expression") end;

# A condition is an expression without the braces. Quoted text in braces is one that only a run knows.
def conditions:
  .. | objects | to_entries[] | select(.key | test("(^|-)if$"; "i")) | .value | strings |
  if test("\\$\\{\\{\\s*'") then error("a quoted condition") else . end;

# context['name'] means context.name. Other quoted text reads nothing, and neither does a property of the
# same name on another context, such as inputs.secrets.
def names($context):
  gsub("(?<context>secrets|vars)\\s*\\[\\s*'(?<name>[A-Za-z_][A-Za-z0-9_-]*)'\\s*\\]"; "\(.context).\(.name)"; "i") |
  gsub("'[^']*'"; "''") | gsub("\\s*\\.\\s*"; ".") |
  match("(?<![A-Za-z0-9_.-])\($context)(?![A-Za-z0-9_-])(?:\\.([A-Za-z_][A-Za-z0-9_-]*))?"; "gi") |
  "\($context) \(.captures[0].string // "*" | ascii_upcase)";

((expressions, conditions) | (names("secrets"), names("vars"))),
# A called job that selects an environment reads that environment's secret by the name it was handed, also
# when the value handed to it is another one.
(objects | .jobs | objects | .[] | objects | .secrets | objects | keys_unsorted[] | "secrets \(ascii_upcase)"),
# A job hands on every secret with this one word, or with an expression for it.
(objects | .jobs | objects | .[] | objects | .secrets | strings | "inherit"),
(.. | objects | to_entries[] | select(.key == "secrets") | .value | strings |
  select(test("^\\s*inherit\\s*$"; "i")) | "inherit")
