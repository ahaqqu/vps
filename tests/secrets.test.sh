#!/usr/bin/env bash
# tests/secrets.test.sh
#
# Invariant under test: a secret-shaped file or value cannot be committed. The
# scanner is driven against a copy of this repository: the clean copy must pass
# (so the gate is not vacuous-by-noise), and each injected secret must fail it:
# a secret-shaped filename, a private-key header, a GitHub token, a credentialed
# database URL and a JSON web token. The placeholder case is the false-positive
# control: `CHANGE_ME` and `*.example` values are expected and must pass.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

new_sandbox
BASE="${SANDBOX}"
case_dir() {
    SANDBOX="${BASE}/$1"
    mkdir -p "${SANDBOX}"
    LOG="${SANDBOX}/scan.log"
    REPO="${SANDBOX}/repo"
    mkdir -p "${REPO}"
    cp -a "${REPO_UNDER_TEST}/bin" "${REPO_UNDER_TEST}/kajianq" \
        "${REPO_UNDER_TEST}/host" "${REPO_UNDER_TEST}/systemd" "${REPO}/"
    git -C "${REPO}" init -q -b main
    git -C "${REPO}" add -A
    git -C "${REPO}" -c user.name=test -c user.email=test@example.org commit -qm fixture
}

# 0. the committed templates are clean
case_dir clean
run_tool "${REPO}/bin/check-secrets" "${REPO}"
assert_status 0 "clean repository passes the secret scan"
assert_contains "${LAST_OUTPUT}" "check-secrets: OK" "the scan reports success"

# 0b. the placeholder values that are expected to be there stay green
case_dir placeholders
cat >>"${REPO}/kajianq/env/api.env.example" <<'EOF'
DATABASE_URL=postgres://kajianq:CHANGE_ME@127.0.0.1:5432/kajianq
KAJIANQ_PUBLIC_URL=https://chat.example.org
EOF
git -C "${REPO}" add -A
git -C "${REPO}" -c user.name=test -c user.email=test@example.org commit -qm placeholders
run_tool "${REPO}/bin/check-secrets" "${REPO}"
assert_status 0 "CHANGE_ME and *.example placeholders pass"

# 1. a secret-shaped filename
case_dir keyfile
printf 'not a real key\n' >"${REPO}/deploy.key"
git -C "${REPO}" add -A
run_tool "${REPO}/bin/check-secrets" "${REPO}"
assert_ne "${LAST_STATUS}" "0" "a *.key file is refused"
assert_contains "${LAST_OUTPUT}" "secret-shaped filename" "names the filename finding"

# 2. a private key header
case_dir privatekey
# The fixture is assembled at run time: a committed literal would make this
# repository's own secret scan red, which is the gate doing its job.
{
    printf '%s%s\n' '-----BEGIN ' 'OPENSSH PRIVATE KEY-----'
    printf 'AAAA\n'
    printf '%s%s\n' '-----END ' 'OPENSSH PRIVATE KEY-----'
} >"${REPO}/notes.txt"
git -C "${REPO}" add -A
run_tool "${REPO}/bin/check-secrets" "${REPO}"
assert_ne "${LAST_STATUS}" "0" "a private key header is refused"
assert_contains "${LAST_OUTPUT}" "private key" "names the private-key finding"

# 3. a token with a known prefix
case_dir token
printf 'token: %s%s\n' 'ghp_' 'abcdefghijklmnopqrstuvwxyz0123456789' >"${REPO}/notes.txt"
git -C "${REPO}" add -A
run_tool "${REPO}/bin/check-secrets" "${REPO}"
assert_ne "${LAST_STATUS}" "0" "a GitHub token is refused"
assert_contains "${LAST_OUTPUT}" "GitHub token" "names the token finding"

# 4. a credentialed database URL
case_dir urlcred
printf 'DATABASE_URL=postgres://kajianq:%s%s\n' 'realsecret' '@db.internal:5432/kajianq' >"${REPO}/notes.txt"
git -C "${REPO}" add -A
run_tool "${REPO}/bin/check-secrets" "${REPO}"
assert_ne "${LAST_STATUS}" "0" "a credentialed database URL is refused"
assert_contains "${LAST_OUTPUT}" "credentialed database URL" "names the URL finding"

# 5. a JWT
case_dir jwt
printf 'AUTH=%s.%s.%s\n' 'eyJhbGciOiJIUzI1NiJ9' 'eyJzdWIiOiIxMjM0NTY3ODkwIn0' 'abcdefghijklmnop' >"${REPO}/notes.txt"
git -C "${REPO}" add -A
run_tool "${REPO}/bin/check-secrets" "${REPO}"
assert_ne "${LAST_STATUS}" "0" "a JWT is refused"
assert_contains "${LAST_OUTPUT}" "JSON web token" "names the JWT finding"

finish
