# fish completion for t3-sandbox. Commands and descriptions come from
# `t3-sandbox help`, so they follow the commands it lists.
function __t3_sandbox_commands
    # Descriptions start at column 19 of the help.
    t3-sandbox help 2>/dev/null | awk '/^  [a-z]/ { print $1 "\t" substr($0, 19) }'
end

complete -c t3-sandbox -f
complete -c t3-sandbox -n __fish_use_subcommand -a '(__t3_sandbox_commands)'
complete -c t3-sandbox -n '__fish_seen_subcommand_from restore; and test (count (commandline -opc)) -eq 2' \
    -a '(t3-sandbox _snapshots 2>/dev/null)'
