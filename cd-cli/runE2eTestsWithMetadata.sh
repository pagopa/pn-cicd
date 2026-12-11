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
START_EPOCH=$(date -u +%s)

finish() {
  local status=$?
  local duration_s durata
  duration_s=$(( $(date -u +%s) - START_EPOCH ))
  durata=$(printf '%02d:%02d:%02d' $((duration_s/3600)) $(((duration_s%3600)/60)) $((duration_s%60)))
  mkdir -p target/rae
  jq -n --arg data_ora "$START_TS" --arg durata "$durata" \
    '{data_ora: $data_ora, durata: $durata}' \
    > target/rae/run_metadata.json
  return "$status"
}
trap finish EXIT

MAVEN_OPTS="-Xms1g -Xmx2g" ./mvnw \
  -DargLine="-Xms6g -Xmx10g -XX:+UseG1GC -XX:MaxGCPauseMillis=200" \
  -Dtest="it.pagopa.pn.cucumber.${TEST_SUITE:-NrtTest_${ENV_NAME}}" \
  "${MVN_PROPS[@]}" \
  clean verify
