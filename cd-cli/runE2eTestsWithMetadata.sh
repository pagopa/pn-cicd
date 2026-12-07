#!/usr/bin/env bash
#
# runE2eTestsWithMetadata.sh
#
# Esegue i test Cucumber via Maven e scrive target/rae/run_metadata.json,
# anche se i test falliscono.
#
#
set -uo pipefail

: "${ENV_NAME:?ENV_NAME deve essere valorizzato}"

START_TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)

finish() {
  local status=$?
  local end_ts
  end_ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  mkdir -p target/rae
  jq -n --arg start "$START_TS" --arg finished "$end_ts" --argjson status "$status" \
    '{started_at: $start, finished_at: $finished, exit_code: $status}' \
    > target/rae/run_metadata.json
  return "$status"
}
trap finish EXIT

MAVEN_OPTS="-Xms1g -Xmx2g" ./mvnw \
  -DargLine="-Xms6g -Xmx10g -XX:+UseG1GC -XX:MaxGCPauseMillis=200" \
  -Dtest="it.pagopa.pn.cucumber.${TEST_SUITE:-NrtTest_${ENV_NAME}}" \
  "${MVN_PROPS[@]}" \
  clean verify
