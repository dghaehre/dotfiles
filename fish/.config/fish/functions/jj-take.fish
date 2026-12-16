function jj-take --description 'Import a GitHub PR or stack into the current jj workspace'
    argparse --exclusive pr,stack h/help pr stack -- $argv; or return 2
    if set -q _flag_help; or test (count $argv) -gt 1
        printf 'Usage: jj-take [--pr | --stack] [number | GitHub PR or stack URL]\n'
        printf 'Omit the target to pick an open PR or stack with fzf.\n'
        set -q _flag_help; and return 0
        return 2
    end

    set -l mode auto
    set -q _flag_pr; and set mode pull
    set -q _flag_stack; and set mode stack
    set -l number $argv[1]
    set -l url (string match -r '^https://github\.com/([\w.-]+/[\w.-]+)/(pull|stack)/([1-9][0-9]*)/?$' -- "$number")
    if set -q url[4]
        if test "$mode" != auto; and test "$mode" != "$url[3]"
            _jj_take_error 'The URL and option specify different target types.'
            return 2
        end
        set mode $url[3]
        set number $url[4]
    else if set -q argv[1]; and not string match -qr '^[1-9][0-9]*$' -- "$number"
        _jj_take_error "Invalid GitHub PR or stack identifier: $number"
        return 2
    end

    set -l git_dir (command jj --ignore-working-copy git root); or return 1
    set -l remote (command git --git-dir="$git_dir" config --get remote.origin.url)
    set -l repo (string match -ri -g '^(?:(?:https?://|ssh://)(?:[^/@ ]+@)?github\.com/|[^@ ]+@github\.com:)([\w.-]+/[\w.-]+?)(?:\.git)?/?$' -- "$remote")
    if test (count $repo) -ne 1
        _jj_take_error 'The current jj repository needs a github.com origin.'
        return 1
    end
    if set -q url[2]; and not string match -qi -- "$repo" "$url[2]"
        _jj_take_error "The URL belongs to $url[2], but origin is $repo."
        return 1
    end
    if not set -q argv[1]
        set -l choice (_jj_take_pick "$repo" "$mode"); or return $status
        set -q choice[1]; or return 0
        set -l fields (string split -m 2 \t -- "$choice")
        set mode $fields[1]
        set number $fields[2]
    end

    set -l endpoint "repos/$repo/stacks"
    set -l target_pr
    set -l stack
    if test "$mode" != pull
        set stack (_jj_take_api "$endpoint/$number")
        set -l api_status $status
        switch $api_status
            case 0
            case 4
                if test "$mode" = stack
                    _jj_take_error "Stack #$number was not found in $repo."
                    return 1
                end
                set mode pull
            case '*'
                return 1
        end
    end

    set -l pr_details
    if test "$mode" = pull
        set target_pr $number
        set pr_details (_jj_take_pr "$repo" "$number"); or return 1
        set -l membership (_jj_take_api "$endpoint?pull_request=$number")
        switch $status
            case 0
                set stack (printf '%s\n' $membership | command jq -c --argjson pr "$number" '
                    if type == "array" then
                        first(.[] | select(any(.pull_requests[]; .number == $pr))) // empty
                    else error("Expected a list of GitHub stacks") end'); or return 1
            case 4
                # GitHub returns 404 when stacks are unavailable for a repository.
            case '*'
                return 1
        end
    end

    set -l web_url "https://github.com/$repo/pull/$number"
    set -l prs $pr_details
    if set -q stack[1]
        set -l stack_number (printf '%s\n' $stack | command jq -er '.number | select(type == "number")'); or return 1
        set web_url "https://github.com/$repo/stack/$stack_number"
        set -l numbers (printf '%s\n' $stack | command jq -er '.pull_requests[].number | select(type == "number")'); or return 1
        set prs
        for pr in $numbers
            if test "$pr" = "$target_pr"
                set -a prs $pr_details
            else
                set -l details (_jj_take_pr "$repo" "$pr"); or return 1
                set -a prs $details
            end
        end
    end

    set -l active (printf '%s\n' $prs | command jq -cs '
        map(select(.state == "OPEN"))
        | if length == 0 then error("No open pull requests to import") end
        | if any(.[]; .isCrossRepository != false) then error("An open PR has a head outside origin") end
        | if length != (map(.headRefName) | unique | length) then error("Open PRs share a head branch") end
        | if any(.[]; (.headRefOid | test("^[0-9a-f]{40}$") | not)
            or (.baseRefOid | test("^[0-9a-f]{40}$") | not)
            or (.headRefName | test("^[^[:space:][:cntrl:]]+$") | not))
          then error("Invalid GitHub PR head or base metadata") end'); or return 1
    set -l selected (printf '%s\n' "$active" | command jq -cer --arg pr "$target_pr" '
        if $pr == "" then last else first(.[] | select((.number | tostring) == $pr)) // empty end')
    if not set -q selected[1]
        _jj_take_error "PR #$target_pr is no longer open."
        return 1
    end

    set -l patterns (printf '%s\n' "$active" | command jq -r '.[] | .headRefName | "exact:" + @json'); or return 1
    set -l fetch_args
    for pattern in $patterns
        set -a fetch_args --branch "$pattern"
    end
    _jj_take_check_bookmarks "$active" before; or return 1
    # Retain commits after remote rewrites and defer tracking until the tips match.
    command jj --ignore-working-copy --config git.abandon-unreachable-commits=false \
        --config 'remotes.origin.auto-track-bookmarks="~glob:*"' git fetch --remote origin $fetch_args; or return 1
    set -l untracked (_jj_take_check_bookmarks "$active" after); or return 1
    if set -q untracked[1]
        command jj --ignore-working-copy bookmark track --remote origin -- $untracked; or return 1
    end

    set -l tip (printf '%s\n' "$selected" | command jq -er '.headRefOid'); or return 1
    set -l scope (printf '%s\n' "$active" | command jq -er '
        map("(commit_id(\(.headRefOid)) | (present(commit_id(\(.baseRefOid)))::commit_id(\(.headRefOid)) ~ present(commit_id(\(.baseRefOid)))))") | join(" | ")'); or return 1

    # Pin an empty unnamed working-copy change while switching, since jj
    # drops discardable changes when leaving them.
    set -l empty_wc (command jj --no-pager log --no-graph -r @ -T 'if(empty && !description, change_id)'); or return 1
    set -l pin
    if set -q empty_wc[1]
        set pin "jj-take-save-$empty_wc-"(random)"-"(random)
        command jj --quiet bookmark create -r @ -- "$pin"; or return 1
    end
    command jj new "commit_id($tip)"
    set -l new_status $status
    if set -q pin[1]
        command jj --quiet bookmark delete -- "$pin"; or return 1
    end
    test "$new_status" -eq 0; or return "$new_status"

    printf '%s\n' "$web_url"
    printf '%s\n' "$active" | command jq -r --argjson selected "$selected" '
        .[] | "#\(.number)  \(.headRefName)  \(.headRefOid)  \(.title | gsub("[[:cntrl:]]"; " "))"
        + (if .number == $selected.number then "  (selected)" else "" end)'
    command jj --no-pager log -r "@ | $scope"
end

function _jj_take_pick
    set -l repo $argv[1]
    set -l mode $argv[2]
    if not command -q fzf
        _jj_take_error 'The picker requires fzf. You can also pass a PR or stack ID or URL.'
        return 1
    end

    set -l prs (_jj_take_api "repos/$repo/pulls?state=open&per_page=100" --paginate); or return 1
    set -l stacks
    if test "$mode" != pull
        set stacks (_jj_take_api "repos/$repo/stacks?per_page=100" --paginate)
        switch $status
            case 0
            case 4
                # The repository can still have standalone PRs.
            case '*'
                return 1
        end
    end
    set -l rows (printf '%s\n' $prs $stacks | command jq -rs --arg mode "$mode" '
        def author: .user.login | if . == null then "unknown author" else "@\(.)" end;
        (add // []) as $targets
        | INDEX($targets[] | select(has("pull_requests") | not); .number) as $prs
        | ($targets[] | select(has("pull_requests") and .open)
           | [.pull_requests[] | select(.state == "open")] as $open
           | select($open | length > 0)
           | $open[-1] as $top
           | "stack\t\(.number)\tStack #\(.number) · \($open | length) open · Top PR by \($prs[$top.number | tostring] | author) · \($top.head.ref)"),
          ($targets[] | select($mode != "stack" and .head.repo.id != null and .head.repo.id == .base.repo.id)
           | "pull\t\(.number)\tPR #\(.number) · \(author) · \(.title | gsub("[[:cntrl:]]"; " ")) · \(.head.ref)")'); or return 1
    if not set -q rows[1]
        _jj_take_error "No eligible open targets in $repo."
        return 1
    end

    set -l choice (printf '%s\n' $rows | command fzf --height=60% --layout=reverse --prompt='Take> ' \
        --delimiter=\t --with-nth=3.. --no-multi --no-print-query --no-expect)
    switch $status
        case 0
            if test (count $choice) -ne 1
                _jj_take_error 'Select one PR or stack.'
                return 1
            end
            printf '%s\n' "$choice"
        case 1 130
            return 0
        case '*'
            return 1
    end
end

function _jj_take_api
    set -l response (GH_PROMPT_DISABLED=1 command gh api --hostname github.com "$argv[1]" $argv[2..] 2>/dev/null)
    if test $status -eq 0
        printf '%s\n' $response
        return 0
    end
    if printf '%s\n' $response | command jq -e 'select(type == "object") | (.status | tostring) == "404"' >/dev/null 2>&1
        return 4
    end
    set -l message (printf '%s\n' $response | command jq -r 'objects | .message // empty' 2>/dev/null)
    if not set -q message[1]
        set message 'Check the connection and run gh auth status --hostname github.com.'
    end
    _jj_take_error "GitHub lookup failed for $argv[1]. $message"
    return 1
end

function _jj_take_pr
    GH_PROMPT_DISABLED=1 command gh pr view "$argv[2]" --repo "github.com/$argv[1]" \
        --json number,title,headRefName,baseRefName,headRefOid,baseRefOid,state,isCrossRepository
end

function _jj_take_check_bookmarks
    set -l active $argv[1]
    set -l phase $argv[2]
    set -l refs (command jj --quiet --ignore-working-copy --no-pager bookmark list --all-remotes -T '
        if(!remote || remote == "origin",
            concat("{\"ref\":", json(self), ",\"conflict\":", if(conflict, "true", "false"), "}\n"))'); or return 1

    # A tracked, synchronized bookmark can follow a rewritten remote tip.
    # An unmatched local tip or local deletion needs the user's attention.
    printf '%s\n' $refs | command jq -rs --argjson active "$active" --arg phase "$phase" '
        INDEX(.[]; [.ref.name, .ref.remote] | @json) as $refs
        | $active[] | .headRefName as $branch | .headRefOid as $sha
        | $refs[[$branch, null] | @json] as $local
        | $refs[[$branch, "origin"] | @json] as $remote
        | ($local.ref.target[0] // null) as $local_tip
        | ($remote.ref.target[0] // null) as $remote_tip
        | ($remote.ref | has("tracking_target")) as $tracked
        | if $local.conflict or $remote.conflict then
            error("Conflicted bookmark \($branch)")
          elif $tracked and $local_tip == null then
            error("Locally deleted bookmark \($branch)")
          elif $phase == "before" then
            if $local_tip == null or $local_tip == $sha or ($tracked and $local_tip == $remote_tip) then empty
            else error("Local bookmark \($branch) differs from GitHub and has local changes") end
          elif $remote_tip != $sha then
            error("Fetched tip for \($branch) differs from GitHub PR metadata. Retry after GitHub converges.")
          elif $local_tip != null and $local_tip != $sha then
            error("Local bookmark \($branch) differs from the fetched tip")
          elif $tracked then empty
          else $branch | "exact:" + @json end'
end

function _jj_take_error
    printf 'jj-take: %s\n' "$argv[1]" >&2
end
