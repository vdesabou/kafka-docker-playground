name="${args[name]}"
profile="${args[--profile]:-$(get_active_secret_profile)}"
keep_github="${args[--keep-github]}"

removed_locally=0
if secret_delete_value "$name" "$profile"
then
    removed_locally=1
fi

#
# 🐙 The mirror of `playground secrets set`, which pushes every stored value to
# the repository of the config key secrets.github-repo: without this, an unset
# name stays in GitHub Actions and the workflows keep reading the old value
# (a staging key that was meant to be dropped, a rotated password…).
#
# Same conditions as the push: opt-in key, gh installed, not from CI, and not
# from a throwaway store (PLAYGROUND_SECRETS_DIR), whose names must never remove
# the real ones the workflows use.
#
# Tried even when the name was not in the local store: the GitHub copy may
# outlive it (removed by hand, another machine, another profile).
#
removed_from_github=0
github_repo=$(playground config get secrets.github-repo 2> /dev/null)
if [ -z "$github_repo" ]
then
    :
elif [ -n "$keep_github" ]
then
    log "🐙 --keep-github: $name is left in $github_repo"
elif [ -n "${PLAYGROUND_SECRETS_DIR:-}" ]
then
    log "🐙 not removed from $github_repo: PLAYGROUND_SECRETS_DIR points at another store"
elif [ -n "$GITHUB_RUN_NUMBER" ] || ! command -v gh > /dev/null 2>&1
then
    :
elif ! gh auth status > /dev/null 2>&1
then
    logwarn "⚠️ not logged in to GitHub, $name may still be in $github_repo"
    logwarn "👉 gh auth login, then gh secret delete $name --repo $github_repo"
else
    #
    # A name can be a secret, a variable (push-github --as auto|variable), or
    # both after a migration: remove whatever exists.
    #
    for kind in secret variable
    do
        if ! names=$(gh "$kind" list --repo "$github_repo" --json name --jq '.[].name' 2> /dev/null)
        then
            logwarn "⚠️ could not list the ${kind}s of $github_repo, $name may still be there"
            logwarn "👉 gh $kind delete $name --repo $github_repo"
            continue
        fi
        if ! grep -qx "$name" <<< "$names"
        then
            continue
        fi
        if gh "$kind" delete "$name" --repo "$github_repo" > /dev/null 2>&1
        then
            log "🐙 $name removed from the GitHub Actions ${kind}s of $github_repo"
            removed_from_github=1
        else
            logwarn "⚠️ $name could not be removed from the GitHub Actions ${kind}s of $github_repo"
            logwarn "👉 gh $kind delete $name --repo $github_repo"
        fi
    done
fi

if [ $removed_locally -eq 0 ] && [ $removed_from_github -eq 0 ]
then
    exit 1
fi
