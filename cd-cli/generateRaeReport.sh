#!/usr/bin/env bash
#
# generateRaeReport.sh
#
# Genera il report RAE (namespace "send") dai risultati Cucumber della run
# e2e e apre una Draft PR su develop in pn-b2b-client. Un fallimento qui non
# fa fallire la build: viene loggato e lo script termina comunque con 0.
#
set -uo pipefail

log() { echo "[RAE] $*"; }

main() {
  if [[ -z "${ENV_NAME:-}" ]]; then
    log "ENV_NAME non valorizzato"
    return 1
  fi

  set -e

  SUITE="${TEST_SUITE:-NrtTest_${ENV_NAME}}"
  REPORT_DIR="$(pwd)/pn-b2b-client/target"

  if [[ "${GENERATE_RAE:-false}" != "true" ]]; then
    log "disabled (GENERATE_RAE != true), skip"
    return 0
  fi
  if [[ ! -s "${REPORT_DIR}/cucumber-report.json" ]]; then
    log "no cucumber-report.json found, skip"
    return 0
  fi

  if ! command -v gh &> /dev/null; then
    log "installing gh CLI"
    GH_CLI_VERSION="2.63.2"
    curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_CLI_VERSION}/gh_${GH_CLI_VERSION}_linux_amd64.tar.gz" -o /tmp/gh.tar.gz
    tar -xzf /tmp/gh.tar.gz -C /tmp
    mv "/tmp/gh_${GH_CLI_VERSION}_linux_amd64/bin/gh" /usr/local/bin/gh
  fi

  export GITHUB_TOKEN="$(aws secretsmanager get-secret-value \
    --secret-id github-token --query SecretString --output text)"

  log "staging reports (rae_generator vuole <reports>/cucumber-reports/*.json)"
  STAGING_DIR="$(mktemp -d)"
  mkdir -p "${STAGING_DIR}/cucumber-reports"
  cp "${REPORT_DIR}/cucumber-report.json" "${STAGING_DIR}/cucumber-reports/"

  log "cloning pn-b2b-client@develop (generatore RAE + history)"
  git clone --depth 1 --branch develop https://github.com/pagopa/pn-b2b-client pn-b2b-client-develop
  cd pn-b2b-client-develop

  python3 -m pip install --quiet -r tools/rae/rae_generator/requirements.txt

  TIMESTAMP=$(date -u +%Y%m%d%H%M%S)
  BRANCH="rae/send/rae_${SUITE}_${TIMESTAMP}"
  OUTPUT_FILE="rae/send/rae_${SUITE}_${TIMESTAMP}.yaml"
  # Link alla build su console AWS.
  PROJECT_NAME="${CODEBUILD_BUILD_ID%%:*}"
  ACCOUNT_ID="$(cut -d: -f5 <<< "${CODEBUILD_BUILD_ARN}")"
  BUILD_ID_ENCODED="${CODEBUILD_BUILD_ID/:/%3A}"
  RUN_URL="https://${AWS_DEFAULT_REGION}.console.aws.amazon.com/codesuite/codebuild/${ACCOUNT_ID}/projects/${PROJECT_NAME}/build/${BUILD_ID_ENCODED}/?region=${AWS_DEFAULT_REGION}"

  log "generating RAE YAML (namespace=send, suite=${SUITE}, environment=${ENV_NAME})"
  PYTHONPATH=tools/rae/rae_generator python3 -m rae_generator generate \
    --reports "${STAGING_DIR}" \
    --history rae \
    --namespace send \
    --suite "${SUITE}" \
    --environment "${ENV_NAME}" \
    --executor codebuild \
    --source-branch "${ENV_NAME}" \
    --run-url "${RUN_URL}" \
    --metadata "${REPORT_DIR}/rae/run_metadata.json" \
    --output "${OUTPUT_FILE}"

  GH_USER="$(GH_TOKEN="${GITHUB_TOKEN}" gh api user)"
  GIT_AUTHOR_NAME="$(jq -r '.name // .login' <<< "${GH_USER}")"
  GIT_AUTHOR_EMAIL="$(jq -r '"\(.id)+\(.login)@users.noreply.github.com"' <<< "${GH_USER}")"

  git checkout -b "${BRANCH}"
  git config user.name "${GIT_AUTHOR_NAME}"
  git config user.email "${GIT_AUTHOR_EMAIL}"
  git add -- "${OUTPUT_FILE}"
  git commit -m "chore(rae): create analysis for ${SUITE} (${TIMESTAMP})"

  log "pushing branch ${BRANCH}"
  git push "https://x-access-token:${GITHUB_TOKEN}@github.com/pagopa/pn-b2b-client" \
    "HEAD:refs/heads/${BRANCH}"

  GH_TOKEN="${GITHUB_TOKEN}" gh label create send --repo pagopa/pn-b2b-client \
    --color "0E8A16" --description "RAE: send" 2>/dev/null || true

  log "opening draft PR"
  GH_TOKEN="${GITHUB_TOKEN}" gh pr create --draft --base develop --head "${BRANCH}" \
    --repo pagopa/pn-b2b-client \
    --label rae --label send \
    --title "RAE: ${SUITE} (${TIMESTAMP})" \
    --body "NRT run: CodeBuild ${CODEBUILD_BUILD_ID}"
}

log "=== START (namespace: send) ==="
if main; then
  log "=== DONE ==="
else
  rae_status=$?
  log "=== FAILED (exit ${rae_status}): RAE non generata/PR non aperta. L'esito della build NON è impattato. ==="
fi
exit 0
