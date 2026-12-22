#!/usr/bin/env bats
# Copyright 2026 ResQ Systems, Inc.
# SPDX-License-Identifier: Apache-2.0
# Which hooks scripts/install-hooks.sh installs, by resq version.
#
# Path 1 (`resq hooks install`) writes the templates embedded in the binary, so
# an old resq installs old hooks. Below the floor, or when the version can't be
# read, the installer must take path 2: the pinned, digest-verified templates.
#
# The floor is about what a binary EMBEDS, which no version number promises on
# its own: templates move in crates master between releases, so the floor rises
# above the newest release whenever the pin passes it, and its comment in the
# installer says to lower it again once a release catches up. Hardcoding it here
# made every such move break these tests for a reason unrelated to what they
# check, so it is derived below — as helpers.bash already derives the pin.

load helpers

INSTALLER="$BATS_TEST_DIRNAME/../../scripts/install-hooks.sh"
FLOOR="$(sed -n 's/^RESQ_MIN_HOOKS_VERSION="\(.*\)"$/\1/p' "$INSTALLER")"

# The version immediately below the floor. Steps back a minor when the patch is
# 0, and a major when both are, because the caller is checking the BOUNDARY: for
# a floor of 1.0.0 a naive 0.0.0 is still below it, so the test would keep
# passing while silently duplicating the far-below case instead of probing the
# edge. Only a 0.0.0 floor, which cannot have anything below it, yields itself.
_one_below() {
    local maj min pat
    IFS=. read -r maj min pat <<<"$1"
    if [ "$pat" -gt 0 ]; then printf '%s.%s.%s' "$maj" "$min" "$((pat - 1))"
    elif [ "$min" -gt 0 ]; then printf '%s.%s.99' "$maj" "$((min - 1))"
    elif [ "$maj" -gt 0 ]; then printf '%s.99.99' "$((maj - 1))"
    else printf '0.0.0'; fi
}

setup() {
    REPO="$(mktemp -d)"
    git -C "$REPO" init -q
    FAKE_BIN="$(mktemp -d)"
    FAKE_HOME="$(mktemp -d)"
    CALLS="$FAKE_BIN/calls"
    : > "$CALLS"
    cat > "$FAKE_BIN/resq" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
[ "${1:-}" = "--version" ] && echo "$FAKE_RESQ_VERSION_LINE"
exit 0
STUB
    chmod +x "$FAKE_BIN/resq"
}

teardown() {
    rm -rf "$REPO" "$FAKE_BIN" "$FAKE_HOME"
}

# run_installer <version line resq --version prints>
run_installer() {
    run env PATH="$FAKE_BIN:/usr/bin:/bin" HOME="$FAKE_HOME" CALLS="$CALLS" \
        FAKE_RESQ_VERSION_LINE="$1" RESQ_SKIP_LOCAL_SCAFFOLD=1 \
        sh "$INSTALLER" "$REPO"
}

used_resq_templates() { grep -qxE 'hooks install|dev install-hooks' "$CALLS"; }

installed_pinned_hooks() {
    local h
    for h in $HOOK_NAMES; do
        [ "$(_hook_sha256 "$REPO/.git-hooks/$h")" = "$(_pinned_hook_digest "$h")" ] || return 1
    done
}

@test "resq below the floor installs the pinned hooks, not its embedded ones" {
    run_installer "resq 0.1.0"
    [ "$status" -eq 0 ]
    ! used_resq_templates
    installed_pinned_hooks
    [[ "$output" == *"0.1.0"* ]]
    [[ "$output" == *"do not match the"* ]]
}

@test "resq one patch below the floor still falls back" {
    run_installer "resq $(_one_below "$FLOOR")"
    [ "$status" -eq 0 ]
    ! used_resq_templates
    installed_pinned_hooks
}

@test "an unreadable resq version falls back rather than trusting the binary" {
    run_installer "something unexpected"
    [ "$status" -eq 0 ]
    ! used_resq_templates
    installed_pinned_hooks
    [[ "$output" == *"<unreadable>"* ]]
}

@test "resq at the floor installs its own embedded hooks" {
    run_installer "resq $FLOOR"
    [ "$status" -eq 0 ]
    used_resq_templates
    [[ "$output" != *"do not match the"* ]]
}

@test "versions compare numerically, not as strings" {
    # A patch with more digits than the floor's but a smaller leading digit
    # string-compares BELOW the floor while being the newer version: against a
    # floor of 0.5.3 that is 0.5.10. Derived rather than written out, so a floor
    # move keeps the point instead of quietly testing nothing. `skip` rather
    # than a silent pass if a future floor's shape admits no such patch.
    local maj min pat newer
    IFS=. read -r maj min pat <<<"$FLOOR"
    newer="$maj.$min.$((10 ** ${#pat}))"
    [ "$((10 ** ${#pat}))" -gt "$pat" ] || skip "floor patch $pat admits no larger, string-smaller patch"
    [[ "$newer" < "$FLOOR" ]] || skip "$newer does not string-compare below $FLOOR"
    run_installer "resq $newer"
    [ "$status" -eq 0 ]
    used_resq_templates
}
