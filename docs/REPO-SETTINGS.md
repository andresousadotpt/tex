# GitHub repository settings: andresousadotpt/tex

Applied with `gh api` on 2026-12-19, when the repo was public and had no commits yet. Every value below was read back from the API after it was written.
Field names are from the GitHub REST docs (`docs.github.com/en/rest/...`) as of that date.

Set `R=repos/andresousadotpt/tex` before you run any command below. Every `PUT` and `PATCH` is idempotent, so you can run them again safely.

## 1. Security and analysis

| Setting | Value | Why |
|---|---|---|
| Dependabot alerts | enabled | Get alerts for vulnerable Go, Swift and Actions dependencies. |
| Dependabot security updates | enabled | Dependabot opens fix PRs automatically. These sit alongside the version updates in `.github/dependabot.yml`. |
| Secret scanning | enabled (already was) | Free for public repos. |
| Push protection | enabled (already was) | Blocks pushes that contain known secret formats. |
| Private vulnerability reporting | enabled | Lets researchers report vulnerabilities privately instead of in public issues. |
| Non-provider patterns | **disabled (not available)** | The API accepted the PATCH but ignored it. This needs GitHub Secret Protection, which is paid. |
| Validity checks | **disabled (not available)** | Same as above. The field isn't in the documented PATCH body either. |

```sh
# check
gh api -i $R/vulnerability-alerts | head -1          # 204 = enabled, 404 = disabled
gh api $R/automated-security-fixes                   # {"enabled":true,...}
gh api $R/private-vulnerability-reporting            # {"enabled":true}
gh api $R --jq .security_and_analysis
# apply
gh api -X PUT $R/vulnerability-alerts
gh api -X PUT $R/automated-security-fixes
gh api -X PUT $R/private-vulnerability-reporting
echo '{"security_and_analysis":{"secret_scanning":{"status":"enabled"},"secret_scanning_push_protection":{"status":"enabled"}}}' \
  | gh api -X PATCH $R --input -
```

## 2. GitHub Actions

| Setting | Value | Why |
|---|---|---|
| Default `GITHUB_TOKEN` permissions | `read` (already was) | Least privilege. Workflows also set `permissions: {}` and grant only what each job needs. |
| Actions can approve PRs | `false` (already was) | Stops a workflow from approving its own PR. |
| Fork PR approval | `all_external_contributors` | The strictest option. Every outside contributor's workflow run needs a maintainer's approval. |
| Allowed actions | `selected`: GitHub-owned + verified creators + the patterns below | Limits supply-chain exposure. |
| `patterns_allowed` | `step-security/harden-runner@*`, `zizmorcore/zizmor-action@*` | The only third-party actions used in `.github/workflows/*.yml`. `actions/*` and `github/codeql-action/*` are GitHub-owned. |
| `sha_pinning_required` | `true` | Every `uses:` must be a full 40-character commit SHA. All current workflows already comply, and Dependabot keeps the SHAs up to date. |

If you add a new third-party action, add it to `patterns_allowed` too. Otherwise the run fails with "action is not allowed".

```sh
# check
gh api $R/actions/permissions
gh api $R/actions/permissions/selected-actions
gh api $R/actions/permissions/workflow
gh api $R/actions/permissions/fork-pr-contributor-approval
# apply
gh api -X PUT $R/actions/permissions -F enabled=true -f allowed_actions=selected -F sha_pinning_required=true
echo '{"github_owned_allowed":true,"verified_allowed":true,"patterns_allowed":["step-security/harden-runner@*","zizmorcore/zizmor-action@*"]}' \
  | gh api -X PUT $R/actions/permissions/selected-actions --input -
gh api -X PUT $R/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
gh api -X PUT $R/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors
```

## 3. Repository options

| Setting | Value | Why |
|---|---|---|
| `has_wiki` | `false` | Not used. Docs live in the repo. |
| `has_projects` | `false` | Not used. |
| `has_issues` | `true` (unchanged) | The repo has issue templates. |
| `allow_squash_merge` | `true` | Only squash merges are allowed. Together with the linear-history rule, this keeps one commit per PR. |
| `allow_merge_commit` / `allow_rebase_merge` | `false` | Same reason. |
| `delete_branch_on_merge` | `true` | Removes stale head branches after a merge. |
| `allow_update_branch` | `true` | Always suggests updating PR branches. |
| `web_commit_signoff_required` | `false` (left unchanged) | You asked to leave it as is. |
| Description | "Terminal multiplexer for macOS built on libghostty: quit the app, your shells keep running." | |
| Topics | `terminal`, `macos`, `multiplexer`, `ghostty`, `go`, `swift` | |

```sh
# check
gh api $R --jq '{has_wiki,has_projects,has_issues,allow_squash_merge,allow_merge_commit,allow_rebase_merge,delete_branch_on_merge,allow_update_branch,web_commit_signoff_required,description}'
gh api $R/topics
# apply
echo '{"has_wiki":false,"has_projects":false,"allow_squash_merge":true,"allow_merge_commit":false,"allow_rebase_merge":false,"delete_branch_on_merge":true,"allow_update_branch":true,"description":"Terminal multiplexer for macOS built on libghostty: quit the app, your shells keep running."}' \
  | gh api -X PATCH $R --input -
gh api -X PUT $R/topics -f 'names[]=terminal' -f 'names[]=macos' -f 'names[]=multiplexer' -f 'names[]=ghostty' -f 'names[]=go' -f 'names[]=swift'
```

## 4. Ruleset `main protection` (id 29954740, active)

Targets `~DEFAULT_BRANCH` and `refs/heads/main`.

- **Bypass:** the Repository admin role (`RepositoryRole` with `actor_id` 5), mode `always`. You can still commit and push directly to `main`. The API reports `current_user_can_bypass: "always"` for the owner.
- `deletion` and `non_fast_forward`: nobody without the bypass can delete or force-push `main`.
- `required_linear_history`.
- `pull_request`: 0 required approvals, because there is a single maintainer. Stale reviews are dismissed on push, conversations must be resolved, code-owner review is off and the only merge method is `squash`. Anyone without the bypass has to go through a PR.
  GitHub added `require_extra_approval_for_unattributed_changes: true` by default. It has no effect while 0 approvals are required.
- `required_status_checks`, all from the GitHub Actions app (`integration_id` 15368, so another app can't spoof them):
  - `CI OK` is the `ci-ok` job in `ci.yml`. It aggregates the other CI jobs and always reports, even on docs-only changes.
  - `Analyze (go)`, `Analyze (swift)` and `Analyze (actions)` are the matrix jobs in `codeql.yml`. They run on every `pull_request` with no path filter.
  - `strict_required_status_checks_policy` is `false`. PR branches don't have to be up to date before a merge. Squash merges plus the "suggest updating" button are enough for a solo project. Set it to `true` if you want it stricter.

## 5. Ruleset `release tags` (id 29954741, active)

Targets `refs/tags/v*`. Bypass: the Repository admin role, mode `always`.

- `creation`, `update` and `deletion`: only admins can create, move or delete `v*` tags.
- `non_fast_forward`: blocks force-updating tags.

```sh
# check
gh api $R/rulesets --jq '.[]|{id,name,target,enforcement}'
gh api $R/rulesets/29954740
gh api $R/rulesets/29954741
# apply (update in place; the JSON body uses the same shape as the GET output: name, target, enforcement, bypass_actors, conditions, rules)
gh api -X PUT $R/rulesets/29954740 --input main-protection.json
gh api -X PUT $R/rulesets/29954741 --input release-tags.json
# to save the current definition as a reusable body:
gh api $R/rulesets/29954740 --jq '{name,target,enforcement,bypass_actors,conditions,rules}' > main-protection.json
gh api $R/rulesets/29954741 --jq '{name,target,enforcement,bypass_actors,conditions,rules}' > release-tags.json
```

## 6. Environment `release-signing`

| Setting | Value | Why |
|---|---|---|
| Required reviewer | `andresousadotpt` (user id 62852511) | Every signing job waits for a manual approval. |
| `prevent_self_review` | `false` | You're the only maintainer, so you have to be able to approve your own release run. |
| `wait_timer` | 0 | |
| Deployment policy | custom: branch `main` and tags `v*` | `release.yml` signs from `main`. Other branches and PRs can't use the environment. |
| Secrets / variables | five `APPLE_*` secrets and the variable `APPLE_TEAM_ID`, all `PLACEHOLDER` until the Apple Developer Program membership is active | Replace the values, then set the repository variable `APPLE_SIGNING_ENABLED` (now `false`) to `true`. See `RELEASING.md`. |

```sh
# check
gh api $R/environments/release-signing --jq '{protection_rules,deployment_branch_policy}'
gh api $R/environments/release-signing/deployment-branch-policies --jq '.branch_policies[]|{name,type}'
# apply
echo '{"wait_timer":0,"prevent_self_review":false,"reviewers":[{"type":"User","id":62852511}],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' \
  | gh api -X PUT $R/environments/release-signing --input -
# only if a policy is missing (POST again creates a duplicate)
gh api -X POST $R/environments/release-signing/deployment-branch-policies -f name=main -f type=branch
gh api -X POST $R/environments/release-signing/deployment-branch-policies -f name='v*' -f type=tag
```

## Do after the first push

1. **Check that the required check names really report.** On the first PR, run
   `gh pr checks <n>` or `gh api $R/commits/<sha>/check-runs --jq '.check_runs[].name'`
   and confirm that `CI OK`, `Analyze (go)`, `Analyze (swift)` and `Analyze (actions)` all appear exactly as written. If you rename a job or change the CodeQL language matrix, update the ruleset in the same PR. A required check that never reports blocks every non-admin PR.
   Note that the comment in `ci.yml` says "the required `ci-ok` check". The real check name is the job's `name:`, which is `CI OK`.
2. **Required checks cost time:** every PR waits for two macOS CodeQL builds (Go and Swift). If they turn out slow or flaky, consider dropping `Analyze (go)` and `Analyze (swift)` from the ruleset and relying on alerts instead.
3. **CodeQL default setup: leave it off** (`state: not-configured`). `codeql.yml` already runs advanced-setup CodeQL, and default setup conflicts with it.
   Check: `gh api $R/code-scanning/default-setup --jq .state`
4. **Default branch:** the API already reports `default_branch: main`. Confirm it after the first push:
   `gh api $R --jq .default_branch`. The `main protection` ruleset targets both `~DEFAULT_BRANCH` and `refs/heads/main`.
5. **Dependabot:** after the first push, check that `.github/dependabot.yml` was parsed (Insights > Dependency graph > Dependabot). Security updates are already on.
6. **Signing:** replace the `PLACEHOLDER` values in the `release-signing` environment (never at repo level), then set `APPLE_SIGNING_ENABLED=true`.
7. Optional: turn on immutable releases (`gh api -X PUT $R/immutable-releases`) once the release flow (draft first, then publish) is proven.
