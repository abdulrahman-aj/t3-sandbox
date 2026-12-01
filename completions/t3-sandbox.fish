# fish completion for t3-sandbox. Commands and descriptions come from
# `t3-sandbox help`, so they follow the commands it lists.
function __t3_sandbox_commands
    # Descriptions start at column 19 of the help.
    t3-sandbox help 2>/dev/null | awk '/^  [a-z]/ { print $1 "\t" substr($0, 19) }'
end

function __t3_sandbox_snapshots
    # fish reports a missing command itself, past 2>/dev/null.
    command -q incus; or return
    # Same default sandbox name as bin/t3-sandbox.
    set -l name $T3_SANDBOX_NAME
    test -n "$name"; or set name (uname -n | cut -d. -f1)-sandbox
    # The awk undoes CSV quoting, for names with commas.
    incus snapshot list $name -f csv -c n 2>/dev/null |
        awk '{ if (sub(/^"/, "")) { sub(/"$/, ""); gsub(/""/, "\"") } print }'
end

complete -c t3-sandbox -f
complete -c t3-sandbox -n __fish_use_subcommand -a '(__t3_sandbox_commands)'
complete -c t3-sandbox -n '__fish_seen_subcommand_from restore; and test (count (commandline -opc)) -eq 2' \
    -a '(__t3_sandbox_snapshots)'
