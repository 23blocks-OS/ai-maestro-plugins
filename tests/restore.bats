#!/usr/bin/env bats
# `aimaestro-agent.sh restore`: the list, the choice of the agent, and the server's answers. curl is a stand-in.

setup() {
    source "$BATS_TEST_DIRNAME/../src/scripts/agent-helper.sh"
    source "$BATS_TEST_DIRNAME/../src/scripts/agent-commands.sh"
    get_api_base() { echo http://test; }
    LIST='{"agents":[{"id":"a1","name":"bob","deletedAt":"2026-12-20T10:00:00Z","restorableUntil":"2027-01-19T10:00:00Z","mail":true},{"id":"a2","name":"eve","deletedAt":"2026-12-19T10:00:00Z","restorableUntil":"2027-01-18T10:00:00Z","mail":false},{"id":"a3","name":"eve","deletedAt":"2026-12-18T10:00:00Z","restorableUntil":"2027-01-17T10:00:00Z","mail":true}]}'
    ANSWER='{"agent":{"id":"a1","name":"bob"},"mail":true}'
    CALLS="$BATS_TEST_TMPDIR/calls"; : > "$CALLS"
    curl() { echo "$*" >> "$CALLS"; case "$*" in *POST*) echo "$ANSWER" ;; *) echo "$LIST" ;; esac; }
}

@test "without a name it lists, and restores nothing" {
    run cmd_restore
    [ "$status" -eq 0 ]
    [[ "$output" == *"bob  a1  deleted 2026-12-20, until 2027-01-19"* ]]
    [[ "$output" == *"a2  deleted 2026-12-19, until 2027-01-18, without messages"* ]]
    ! grep -q POST "$CALLS"
}

@test "a name restores that agent" {
    run cmd_restore Bob
    [ "$status" -eq 0 ]
    [[ "$output" == *"Agent restored: bob with its messages"* ]]
    grep -q "POST http://test/api/agents/a1/restore" "$CALLS"
}

@test "a name of two deleted agents asks for the id" {
    run cmd_restore eve
    [ "$status" -eq 1 ]
    [[ "$output" == *"a2"*"a3"* ]]
    ! grep -q POST "$CALLS"
}

@test "an unknown name, a refusal and an old server are errors" {
    run cmd_restore nobody
    [ "$status" -eq 1 ]
    ANSWER='{"error":"invalid_state","message":"Another agent is now called \"bob\"."}'
    run cmd_restore a1
    [ "$status" -eq 1 ]
    [[ "$output" == *'Another agent is now called "bob".'* ]]
    LIST='<html>404</html>'
    run cmd_restore a1
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs v0.107.149"* ]]
}
