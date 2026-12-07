#!/usr/bin/env bash
#
# generateRaeReport.sh
#
# Genera il report RAE (namespace "send") dai risultati Cucumber della run
# e2e e apre una Draft PR su develop in pn-b2b-client.
#
set -uo pipefail

: "${ENV_NAME:?ENV_NAME deve essere valorizzato}"

SUITE="${TEST_SUITE:-NrtTest_${ENV_NAME}}"
REPORT_DIR="pn-b2b-client/target"

if [[ "${GENERATE_RAE:-false}" != "true" ]]; then
  echo "### RAE disabled for this run, skipping ###"
  exit 0
fi
if [[ ! -s "${REPORT_DIR}/cucumber-report.json" ]]; then
  echo "### No cucumber report found, skipping RAE ###"
  exit 0
fi

set -e

if ! command -v gh &> /dev/null; then
  echo "### INSTALL gh CLI ###"
  GH_CLI_VERSION="2.63.2"
  curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_CLI_VERSION}/gh_${GH_CLI_VERSION}_linux_amd64.tar.gz" -o /tmp/gh.tar.gz
  tar -xzf /tmp/gh.tar.gz -C /tmp
  mv "/tmp/gh_${GH_CLI_VERSION}_linux_amd64/bin/gh" /usr/local/bin/gh
fi

export GITHUB_TOKEN="$(aws secretsmanager get-secret-value \
  --secret-id github-token --query SecretString --output text)"

echo "### CLONE pn-b2b-client@develop (RAE generator + history) ###"
git clone --depth 1 --branch develop https://github.com/pagopa/pn-b2b-client pn-b2b-client-develop
cd pn-b2b-client-develop

python3 -m pip install --quiet -r tools/rae/rae_generator/requirements.txt

TIMESTAMP=$(date -u +%Y%m%d%H%M%S)
BRANCH="rae/send/rae_${SUITE}_${TIMESTAMP}"
OUTPUT_FILE="rae/send/rae_${SUITE}_${TIMESTAMP}.yaml"
# Costruisce il link alla build su console AWS.
PROJECT_NAME="${CODEBUILD_BUILD_ID%%:*}"
ACCOUNT_ID="$(cut -d: -f5 <<< "${CODEBUILD_BUILD_ARN}")"
BUILD_ID_ENCODED="${CODEBUILD_BUILD_ID/:/%3A}"
RUN_URL="https://${AWS_DEFAULT_REGION}.console.aws.amazon.com/codesuite/codebuild/${ACCOUNT_ID}/projects/${PROJECT_NAME}/build/${BUILD_ID_ENCODED}/?region=${AWS_DEFAULT_REGION}"

PYTHONPATH=tools/rae/rae_generator python3 -m rae_generator generate \
  --reports "../${REPORT_DIR}" \
  --history rae \
  --namespace send \
  --suite "${SUITE}" \
  --environment "${ENV_NAME}" \
  --executor codebuild \
  --source-branch "${ENV_NAME}" \
  --run-url "${RUN_URL}" \
  --metadata "../${REPORT_DIR}/rae/run_metadata.json" \
  --output "${OUTPUT_FILE}"

GH_USER="$(GH_TOKEN="${GITHUB_TOKEN}" gh api user)"
GIT_AUTHOR_NAME="$(jq -r '.name // .login' <<< "${GH_USER}")"
GIT_AUTHOR_EMAIL="$(jq -r '"\(.id)+\(.login)@users.noreply.github.com"' <<< "${GH_USER}")"

git checkout -b "${BRANCH}"
git config user.name "${GIT_AUTHOR_NAME}"
git config user.email "${GIT_AUTHOR_EMAIL}"
git add -- "${OUTPUT_FILE}"
git commit -m "chore(rae): create analysis for ${SUITE} (${TIMESTAMP})"

git push "https://x-access-token:${GITHUB_TOKEN}@github.com/pagopa/pn-b2b-client" \
  "HEAD:refs/heads/${BRANCH}"

GH_TOKEN="${GITHUB_TOKEN}" gh pr create --draft --base develop --head "${BRANCH}" \
  --repo pagopa/pn-b2b-client \
  --label rae --label send \
  --title "RAE: ${SUITE} (${TIMESTAMP})" \
  --body "NRT run: CodeBuild ${CODEBUILD_BUILD_ID}"
