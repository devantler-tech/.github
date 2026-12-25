# True when $ci always runs the reusable call $name on $condition without forwarding a secret, and
# required CI fails with it.
def secret_free_required_call($ci; $name; $condition):
  $ci.jobs[$name].secrets == null and
  $ci.jobs[$name].if == $condition and
  $ci.jobs[$name].needs == null and
  ($ci.jobs[$name]["continue-on-error"] // false) == false and
  ($ci.jobs["ci-required-checks"].needs | index($name)) != null and
  any($ci.jobs["ci-required-checks"].steps[]; (.env.JOB_RESULTS // "" |
    contains("needs." + $name + ".result")) and (.run // "" | contains("$JOB_RESULTS")));
