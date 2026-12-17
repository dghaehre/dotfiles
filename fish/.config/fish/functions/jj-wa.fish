function jj-wa --description 'Create a sibling jj workspace and enter it'
    argparse h/help -- $argv; or return 2
    if set -q _flag_help; or test (count $argv) -lt 1; or test (count $argv) -gt 2
        printf 'Usage: jj-wa <workspace-name> [revset]\n'
        set -q _flag_help; and return 0
        return 2
    end

    set -l name "$argv[1]"
    if not string match -qr '^[a-zA-Z0-9][a-zA-Z0-9._-]*$' -- "$name"
        printf 'jj-wa: invalid workspace name: %s\n' "$name" >&2
        return 2
    end

    set -l revision @
    if set -q argv[2]
        set revision "$argv[2]"
    end

    set -l base (command jj --ignore-working-copy workspace root --name default 2>/dev/null)
    if test $status -ne 0
        set base (command jj --ignore-working-copy workspace root); or return
    end

    set -l destination "$base.$name"
    command jj workspace add --name "$name" -r "$revision" -- "$destination"; or return
    cd -- "$destination"
end
