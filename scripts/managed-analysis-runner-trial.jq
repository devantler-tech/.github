def single:
  if length == 1 then .[0] else error("expected one complete API response") end;

def valid_languages:
  type == "array" and length > 0 and length == (unique | length) and
  all(.[]; type == "string" and test("^[a-z][a-z0-9-]*$"));

def valid_service($name):
  (.languages | valid_languages) and .state == "configured" and .schedule == "weekly" and
  if $name == "code_scanning" then
    keys == ["languages", "query_suite", "schedule", "state", "threat_model"] and
    (.query_suite | IN("default", "extended")) and (.threat_model | IN("remote", "remote_and_local"))
  else
    keys == ["ai_findings_option", "languages", "schedule", "state"] and
    (.ai_findings_option | IN("disabled", "on_push"))
  end;

def valid_declaration:
  keys == ["base_branch", "organization_configuration", "repository", "required_rules", "schema", "services", "trial_runner"] and
  .schema == 1 and
  .repository == {"id": 1350892700, "full_name": "devantler-tech/khoist"} and
  .base_branch == "main" and .trial_runner == "ubuntu-24.04-arm" and
  (.organization_configuration | keys == ["default_setup", "id", "runner_label", "runner_type", "status"] and
    (.id | type == "number" and . > 0 and floor == .) and
    .status == "enforced" and .default_setup == "enabled" and .runner_type == "not_set" and .runner_label == null) and
  (.services | keys == ["code_quality", "code_scanning"] and
    (.code_scanning | valid_service("code_scanning")) and (.code_quality | valid_service("code_quality"))) and
  (.required_rules | type == "array" and map(.type) == ["code_quality", "code_scanning"] and
    all(.[]; keys == ["parameters", "ruleset_id", "ruleset_source", "ruleset_source_type", "type"] and
      (.ruleset_id | type == "number" and . > 0 and floor == .) and
      .ruleset_source == "devantler-tech" and .ruleset_source_type == "Organization")) and
  .required_rules[0].parameters == {"severity": "all"} and
  .required_rules[1].parameters == {"code_scanning_tools": [
    {"tool": "CodeQL", "alerts_threshold": "all", "security_alerts_threshold": "all"}
  ]};

def settings_without_runner:
  del(.updated_at, .runner_type, .runner_label) | .languages |= sort;

def standard_runner: {runner_type: "standard", runner_label: null};
def trial_runner($d): {runner_type: "labeled", runner_label: $d.trial_runner};

def observed_service($expected; $trial):
  if type != "object" or (has("runner_type") and has("runner_label") | not) then
    error("missing managed runner fields")
  else .
  end |
  if settings_without_runner != ($expected | .languages |= sort) then
    error("managed analysis coverage or settings differ from the declaration")
  else
    {runner_type, runner_label: (if .runner_label == "" then null else .runner_label end)} as $runner |
    if $runner == standard_runner or $runner == $trial then $runner
    else error("managed runner differs from both the baseline and the trial")
    end
  end;

def verified_repository($repo; $ref; $declaration; $base):
  if ($repo | {id, full_name}) != $declaration.repository or $repo.private != false or
    $repo.archived != false or $repo.default_branch != $declaration.base_branch then
    error("repository identity, visibility, archive state or default branch changed")
  elif $ref.ref != ("refs/heads/" + $declaration.base_branch) or
    $ref.object.type != "commit" or $ref.object.sha != $base then
    error("the protected base changed")
  else $declaration.repository
  end;

def verified_configuration($declaration):
  (.configuration.code_scanning_default_setup_options) as $runner |
  if ($runner | type) != "object" or ($runner | has("runner_type") and has("runner_label") | not) then
    error("missing organization runner policy")
  else
    {id: .configuration.id, status, default_setup: .configuration.code_scanning_default_setup,
      runner_type: $runner.runner_type, runner_label: $runner.runner_label} |
    if . == $declaration.organization_configuration then .
    else error("the organization configuration changed")
    end
  end;

def observed_rules($first; $last; $declaration):
  if ($first | type) != "array" or ($first | length) > 100 or $last != [] then
    error("the pilot requires a complete native rule inventory")
  else
    [$first[] | select(.type == "code_scanning" or .type == "code_quality") |
      {type, ruleset_id, ruleset_source, ruleset_source_type, parameters}] | sort_by(.type) |
    if . == $declaration.required_rules then $first | sort_by(.type, .ruleset_id)
    else error("the active Code Scanning or Code Quality requirements changed")
    end
  end;

def runner_proposal($target):
  {observed: ., desired: $target, proposed_body: (if . == $target then null else $target end)};
