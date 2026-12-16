#!/usr/bin/env bash
set -euo pipefail

if [[ -t 1 ]] && (( $(tput colors 2>/dev/null) >= 8 )); then
    COLOR_TERM=1
else
    COLOR_TERM=0
fi

log() {
    local level="$1"
    shift

    if [[ "$level" == INFO ]]; then
        printf "%s\n" "$*"
        return
    fi

    local color='' reset=''
    if (( COLOR_TERM )); then
        case "$level" in
            WARN) color=$(tput setaf 3) ;;
            ERROR) color=$(tput setaf 1) ;;
        esac
        reset=$(tput sgr0)
    fi

    printf "%s[%s] %s%s\n" "$color" "$level" "$*" "$reset"
}

download() {
    if command -v curl >/dev/null 2>&1; then
        curl -L -o "$2" "$1"
    elif command -v wget >/dev/null 2>&1; then
        wget -O "$2" "$1"
    else
        log ERROR No download utility found, tried wget and curl
        exit 1
    fi
}

if [ ! -f "$0" ]; then
    SELF=$(mktemp)
    download "https://raw.githubusercontent.com/gradylink/vibeguard/main/install.sh" "$SELF"
    exec bash "$SELF" "$@" </dev/tty
fi

SCRIPT_PATH=$(realpath -- "$0")
SCRIPT_DIR=$(dirname -- "$SCRIPT_PATH")

if [ -f "$SCRIPT_DIR/templates/AGENTS.md" ]; then
    TEMPLATE_PATH="$SCRIPT_DIR/templates/AGENTS.md"
else
    TEMPLATE_PATH=$(mktemp)
    download "https://raw.githubusercontent.com/gradylink/vibeguard/main/templates/AGENTS.md" "$TEMPLATE_PATH"
fi

prompt_required() {
    local prompt_text="${1:-Enter a value:}"
    local out_var="${2:-VALUE}"
    local max_attempts="${3:-1}"
    local attempt=0
    local input=""

    while :; do
        printf "%s\n> " "$prompt_text"
        IFS= read -r input || return 1

        # Trim leading and trailing whitespace
        input="${input#"${input%%[![:space:]]*}"}"
        input="${input%"${input##*[![:space:]]}"}"

        if [ -n "$input" ]; then
            printf -v "$out_var" '%s' "$input"
            return 0
        fi

        log ERROR Value is required
        attempt=$((attempt + 1))

        if [ "$max_attempts" -gt 0 ] && [ "$attempt" -ge "$max_attempts" ]; then
            return 1
        fi
    done
}

prompt_required "Project name:" PROJECT_NAME || exit 1

prompt_required "Project path:" PROJECT_PATH || exit 1
PROJECT_PATH=$(realpath -- "$PROJECT_PATH")
if [ ! -d "$PROJECT_PATH" ]; then
    log ERROR Project path must be a directory
    exit 1
fi

if [ -f "$PROJECT_PATH/AGENTS.md" ]; then
    log ERROR Project path already has an AGENTS.md file in it
    exit 1
fi
cp "$TEMPLATE_PATH" "$PROJECT_PATH/AGENTS.md"

if [ -f "$PROJECT_PATH/CLAUDE.md" ]; then
    log WARNING Project path already contains a CLAUDE.md file, only installing AGENTS.md
else
    printf "@AGENTS.md" > "$PROJECT_PATH/CLAUDE.md"
fi

# Apply the customization

ESCAPED_NAME=$(printf '%s' "$PROJECT_NAME" | sed -e 's/[&\|]/\\&/g')

sed -i '' "s|<!-- __PROJECT_NAME__ -->|${ESCAPED_NAME}|g" "$PROJECT_PATH/AGENTS.md"

# Apply choices
CHOICE_FILE=$(mktemp)
awk -v choice_file="$CHOICE_FILE" '
BEGIN {
    in_choice = 0
    in_option = 0
    opt_count = 0
    question = ""
}

index($0, "<!-- __CHOICE__ ") == 1 {
    in_choice = 1
    in_option = 0
    opt_count = 0
    delete labels
    delete bodies

    question = $0
    sub(/^<!-- __CHOICE__[[:space:]]+/, "", question)
    sub(/[[:space:]]*-->[[:space:]]*$/, "", question)
    next
}

in_choice && index($0, "<!-- __CHOICE_OPTION__ ") == 1 {
    opt_count++
    lbl = $0
    sub(/^<!-- __CHOICE_OPTION__[[:space:]]+/, "", lbl)
    sub(/[[:space:]]*-->[[:space:]]*$/, "", lbl)
    labels[opt_count] = lbl
    bodies[opt_count] = ""
    in_option = 1
    next
}

in_choice && in_option && index($0, "<!-- __CHOICE_END__ -->") == 1 {
    in_option = 0
    next
}

in_choice && in_option {
    bodies[opt_count] = bodies[opt_count] $0 "\n"
    next
}

in_choice && !in_option && $0 ~ /^[[:space:]]*$/ {
    next
}

in_choice && !in_option {
    if (opt_count > 0) {
        printf "\n%s\n", question > "/dev/tty"
        for (i = 1; i <= opt_count; i++) {
            printf "  %d) %s\n", i, labels[i] > "/dev/tty"
        }
        printf "> " > "/dev/tty"
        if ((getline ans < "/dev/tty") <= 0) ans = "1"
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", ans)
        if (ans !~ /^[0-9]+$/ || ans < 1 || ans > opt_count) ans = 1
        printf "%s", bodies[ans + 0]
        print labels[ans + 0] > choice_file
        close(choice_file)
    }
    in_choice = 0
    in_option = 0
    opt_count = 0
    print $0
    next
}

{
    print $0
}

END {
    if (in_choice && opt_count > 0) {
        printf "\n%s\n", question > "/dev/tty"
        for (i = 1; i <= opt_count; i++) {
            printf "  %d) %s\n", i, labels[i] > "/dev/tty"
        }
        printf "> " > "/dev/tty"
        if ((getline ans < "/dev/tty") <= 0) ans = "1"
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", ans)
        if (ans !~ /^[0-9]+$/ || ans < 1 || ans > opt_count) ans = 1
        printf "%s", bodies[ans + 0]
        print labels[ans + 0] > choice_file
        close(choice_file)
    }
}
' "$PROJECT_PATH/AGENTS.md" > "$PROJECT_PATH/AGENTS.md.tmp"
mv "$PROJECT_PATH/AGENTS.md.tmp" "$PROJECT_PATH/AGENTS.md"

# Reformat with deno fmt if available
if command -v deno >/dev/null 2>&1; then
    deno fmt "$PROJECT_PATH/AGENTS.md"
fi

# Optional CI checks
CI_RAW_BASE="https://raw.githubusercontent.com/gradylink/vibeguard/main/templates/ci"

install_ci_file() {
    local dest="$PROJECT_PATH/$2"
    if [ -e "$dest" ]; then
        log WARN "$2 already exists, skipping it (template: $CI_RAW_BASE/$1)"
        return 1
    fi
    mkdir -p "$(dirname -- "$dest")"
    if [ -f "$SCRIPT_DIR/templates/ci/$1" ]; then
        cp "$SCRIPT_DIR/templates/ci/$1" "$dest"
    else
        download "$CI_RAW_BASE/$1" "$dest"
    fi
}

printf "\nInstall a CI check that detects vibecoded pull requests?\n"
printf "  1) No\n  2) GitHub Actions\n  3) Forgejo Actions\n  4) Gitea Actions\n"
printf "  5) GitLab CI\n  6) Bitbucket Pipelines\n> "
IFS= read -r CI_CHOICE || CI_CHOICE=1

case "$CI_CHOICE" in
    2) CI_TEMPLATE=github-actions.yml; CI_DEST=.github/workflows/vibeguard.yml; CI_SCRIPT_DIR=.github/vibeguard ;;
    3) CI_TEMPLATE=gitea-actions.yml; CI_DEST=.forgejo/workflows/vibeguard.yml; CI_SCRIPT_DIR=.forgejo/vibeguard ;;
    4) CI_TEMPLATE=gitea-actions.yml; CI_DEST=.gitea/workflows/vibeguard.yml; CI_SCRIPT_DIR=.gitea/vibeguard ;;
    5) CI_TEMPLATE=gitlab.yml; CI_DEST=.gitlab/vibeguard.gitlab-ci.yml; CI_SCRIPT_DIR=.gitlab/vibeguard ;;
    6) CI_TEMPLATE=bitbucket.yml; CI_DEST=bitbucket-pipelines.yml; CI_SCRIPT_DIR=.bitbucket/vibeguard ;;
    *) CI_TEMPLATE=''; CI_DEST=''; CI_SCRIPT_DIR='' ;;
esac

CI_LABEL=''
if [ -n "$CI_TEMPLATE" ] && [ "$CI_CHOICE" != 6 ]; then
    printf "\nAdd a label to pull requests flagged as vibecoded?\n  1) No\n  2) Yes\n> "
    IFS= read -r LABEL_ANSWER || LABEL_ANSWER=1
    if [ "$LABEL_ANSWER" = 2 ]; then
        printf "Label name (default: vibecoded):\n> "
        IFS= read -r CI_LABEL || CI_LABEL=''
        CI_LABEL="${CI_LABEL#"${CI_LABEL%%[![:space:]]*}"}"
        CI_LABEL="${CI_LABEL%"${CI_LABEL##*[![:space:]]}"}"
        if [ -z "$CI_LABEL" ]; then
            CI_LABEL=vibecoded
        elif [[ "$CI_LABEL" == *[!A-Za-z0-9\ _.:/-]* ]]; then
            log WARN "Label names may only contain letters, digits, spaces and _ . : / -, using \"vibecoded\""
            CI_LABEL=vibecoded
        fi
    fi
fi

if [ -n "$CI_TEMPLATE" ]; then
    install_ci_file scan.sh "$CI_SCRIPT_DIR/scan.sh" || true
    if install_ci_file "$CI_TEMPLATE" "$CI_DEST"; then
        if [ "$(cat "$CHOICE_FILE")" = "Fully banned" ]; then
            CI_POLICY=ban
        else
            CI_POLICY=deprioritize
        fi
        sed -i '' -e "s|__VIBEGUARD_POLICY__|${CI_POLICY}|g" -e "s|__VIBEGUARD_LABEL__|${CI_LABEL}|g" -e "s|__VIBEGUARD_DIR__|${CI_SCRIPT_DIR}|g" "$PROJECT_PATH/$CI_DEST"
    fi

    GH_POLICY_DONE=0
    if [ "$CI_CHOICE" = 2 ] && command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
        GH_REPO=$(cd "$PROJECT_PATH" && gh repo view --json nameWithOwner,visibility \
            --jq 'select(.visibility == "PUBLIC") | .nameWithOwner' 2>/dev/null || true)
        if [ -n "$GH_REPO" ]; then
            printf "\nGitHub blocks pull_request_target on public repositories by default.\n"
            printf "gh is installed and signed in. Allow it on %s now?\n" "$GH_REPO"
            printf "This creates a repository Actions policy that allows only the\n"
            printf "pull_request_target event, and only for %s. Other workflows are unaffected.\n" "$CI_DEST"
            printf "  1) No, I'll do it myself\n  2) Yes, use gh\n> "
            IFS= read -r GH_ANSWER || GH_ANSWER=1
            if [ "$GH_ANSWER" = 2 ]; then
                GH_POLICY_NAME="Allow pull_request_target (vibeguard)"
                GH_POLICY_BODY=$(cat <<EOF
{
  "name": "$GH_POLICY_NAME",
  "enforcement": "active",
  "conditions": {
    "workflow_path": { "include": ["$CI_DEST"], "exclude": [] }
  },
  "rules": [
    {
      "type": "restrict_action_events",
      "parameters": { "allowed_events": ["pull_request_target"] }
    }
  ]
}
EOF
)
                GH_EXISTING=$(gh api "repos/$GH_REPO/actions/policies" \
                    --jq ".policies[]? | select(.name == \"$GH_POLICY_NAME\") | .id" 2>/dev/null || true)
                if [ -n "$GH_EXISTING" ]; then
                    log INFO "The \"$GH_POLICY_NAME\" policy already exists on $GH_REPO"
                    GH_POLICY_DONE=1
                elif printf '%s' "$GH_POLICY_BODY" | gh api -X POST "repos/$GH_REPO/actions/policies" \
                    -H "X-GitHub-Api-Version: 2026-03-10" --input - >/dev/null; then
                    log INFO "Created the \"$GH_POLICY_NAME\" policy on $GH_REPO"
                    GH_POLICY_DONE=1
                else
                    log WARN "gh could not create the policy (it needs admin access to the repository), follow the manual steps below"
                fi
            fi
        fi
    fi

    GH_LABEL_DONE=0
    if [ -n "$CI_LABEL" ] && [ "$CI_CHOICE" = 2 ] && command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
        GH_LABEL_REPO=$(cd "$PROJECT_PATH" && gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)
        if [ -n "$GH_LABEL_REPO" ]; then
            if gh label list --repo "$GH_LABEL_REPO" --search "$CI_LABEL" --json name --jq '.[].name' 2>/dev/null |
                grep -qixF -- "$CI_LABEL"; then
                log INFO "The \"$CI_LABEL\" label already exists on $GH_LABEL_REPO"
                GH_LABEL_DONE=1
            else
                printf "\nThe \"%s\" label doesn't exist on %s yet. Create it now with gh?\n" "$CI_LABEL" "$GH_LABEL_REPO"
                printf "  1) No, I'll do it myself\n  2) Yes, use gh\n> "
                IFS= read -r GH_LABEL_ANSWER || GH_LABEL_ANSWER=1
                if [ "$GH_LABEL_ANSWER" = 2 ]; then
                    if gh label create "$CI_LABEL" --repo "$GH_LABEL_REPO" --color B60205 \
                        --description "Flagged by Vibeguard as vibecoded" >/dev/null; then
                        log INFO "Created the \"$CI_LABEL\" label on $GH_LABEL_REPO"
                        GH_LABEL_DONE=1
                    else
                        log WARN "gh could not create the label, create it yourself"
                    fi
                fi
            fi
        fi
    fi

    log INFO ""
    log INFO "CI setup steps:"
    case "$CI_CHOICE" in
        2)
            log INFO "  1. Commit and merge it into your default branch. The workflow uses"
            log INFO "     pull_request_target, which only runs from the default branch."
            if [ "$GH_POLICY_DONE" = 1 ]; then
                log INFO "  2. pull_request_target is already allowed on this repository."
            else
                log INFO "  2. If your repository is public, GitHub blocks pull_request_target by"
                log INFO "     default. To allow it, go to Settings > Actions > Policies (in the"
                log INFO "     left sidebar, not the General page), create a policy that targets"
                log INFO "     this repository, and under \"Restrict events\" allow"
                log INFO "     pull_request_target. Details:"
                log INFO "     https://docs.github.com/en/actions/how-tos/administer/control-workflow-execution"
            fi
            log INFO "  It only reads the PR's git history and never runs its code, so this is safe." ;;
        3|4)
            log INFO "  1. Enable Actions for the repository and make sure a runner is registered."
            log INFO "     The runner needs git, curl and jq."
            log INFO "  2. Commit and merge it into your default branch. The workflow uses"
            log INFO "     pull_request_target, which only runs from the default branch." ;;
        5)
            log INFO "  1. Add this to your .gitlab-ci.yml:"
            log INFO "       include:"
            log INFO "         - local: .gitlab/vibeguard.gitlab-ci.yml"
            log INFO "  2. Add a masked CI/CD variable VIBEGUARD_GITLAB_TOKEN (a project access"
            log INFO "     token with the api scope) under Settings > CI/CD > Variables, so it"
            log INFO "     can comment on and close merge requests."
            log INFO "  3. Make sure merge request pipelines are enabled." ;;
        6)
            log INFO "  1. Enable Pipelines under Repository settings > Pipelines > Settings."
            log INFO "  2. Add a secured repository variable VIBEGUARD_BITBUCKET_TOKEN (a"
            log INFO "     repository access token with pull request read and write) under"
            log INFO "     Repository settings > Repository variables, so it can read the PR"
            log INFO "     body, comment, and decline PRs." ;;
    esac
    if [ -n "$CI_LABEL" ] && [ "$GH_LABEL_DONE" != 1 ] && [ "$CI_CHOICE" != 5 ]; then
        log INFO "  Create a label named \"$CI_LABEL\" in your repository. It has to exist before it can be applied."
    fi
fi

rm -f "$CHOICE_FILE"
