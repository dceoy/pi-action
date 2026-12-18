#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031

setup() {
  export TEST_ROOT="${BATS_TEST_TMPDIR}/sync"
  mkdir -p "${TEST_ROOT}/bin" "${TEST_ROOT}/tmp"
  export TMPDIR="${TEST_ROOT}/tmp" PATH="${TEST_ROOT}/bin:${PATH}"
  export ORCAROUTER_API_KEY=dummy
  cp "${BATS_TEST_DIRNAME}/../config/orcarouter-models.json" "${TEST_ROOT}/catalog.json"
  cp "${TEST_ROOT}/catalog.json" "${TEST_ROOT}/original.json"
  cat > "${TEST_ROOT}/bin/curl" << 'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "${TEST_ROOT}/curl-args"
printf '%s\n' "${MODEL_RESPONSE}"
STUB
  chmod +x "${TEST_ROOT}/bin/curl"
  export MODEL_RESPONSE='{
    "data": [
      {"id":"z-ai/glm-5.3-flash-free","supported_endpoint_types":["openai","anthropic"],"pricing":{"request":"0.000000"}},
      {"id":"deepseek/deepseek-v4.1-flash-1214-free","supported_endpoint_types":["openai"],"pricing":{"request":"0.000000"}},
      {"id":"orcarouter/free","supported_endpoint_types":["openai","anthropic"],"router":{"builtin":true}},
      {"id":"acme/new-model-free","supported_endpoint_types":["openai"],"pricing":{"request":"0.000000"}},
      {"id":"acme/new-model","supported_endpoint_types":["openai"],"context_length":262144,"max_completion_tokens":65536,"architecture":{"input_modalities":["text","image"]},"supported_parameters":["reasoning_effort","tools"],"pricing":{"prompt":"0.0000001","completion":"0.0000002"}},
      {"id":"acme/paid-only","supported_endpoint_types":["openai"],"pricing":{"prompt":"0.000001","completion":"0.000002"}},
      {"id":"acme/free-embed","supported_endpoint_types":["embeddings"],"pricing":{"request":"0.000000"}}
    ]
  }'
}

sync_catalog() {
  run bash "${BATS_TEST_DIRNAME}/../scripts/sync-orcarouter-models.sh" "${TEST_ROOT}/catalog.json"
}

assert_unchanged() {
  [ "${status}" -ne 0 ]
  cmp "${TEST_ROOT}/original.json" "${TEST_ROOT}/catalog.json"
}

@test "sync filters free chat models, preserves existing metadata and derives paid counterpart metadata" {
  sync_catalog
  [ "${status}" -eq 0 ]
  jq -e '.providers.orcarouter.models | map(.id) == ["acme/new-model-free", "deepseek/deepseek-v4.1-flash-1214-free", "orcarouter/free", "z-ai/glm-5.3-flash-free"]' "${TEST_ROOT}/catalog.json"
  jq -e '.providers.orcarouter.models[] | select(.id == "deepseek/deepseek-v4.1-flash-1214-free") | .contextWindow == 1048576 and .thinkingLevelMap.off == null' "${TEST_ROOT}/catalog.json"
  jq -e '.providers.orcarouter.models[] | select(.id == "acme/new-model-free") | .reasoning == true and .input == ["text", "image"] and .contextWindow == 262144 and .maxTokens == 65536' "${TEST_ROOT}/catalog.json"
}

@test "sync works without ORCAROUTER_API_KEY" {
  unset ORCAROUTER_API_KEY
  sync_catalog
  [ "${status}" -eq 0 ]
  run grep -q 'Authorization:' "${TEST_ROOT}/curl-args"
  [ "${status}" -eq 1 ]
}

@test "empty model list leaves catalog unchanged" {
  export MODEL_RESPONSE='{"data":[]}'
  sync_catalog
  assert_unchanged
}

@test "no free chat models leaves catalog unchanged" {
  export MODEL_RESPONSE='{"data":[{"id":"acme/paid-only","supported_endpoint_types":["openai"],"pricing":{"prompt":"0.000001","completion":"0.000002"}},{"id":"acme/free-embed","supported_endpoint_types":["embeddings"],"pricing":{"request":"0.000000"}}]}'
  sync_catalog
  assert_unchanged
}

@test "invalid model payload leaves catalog unchanged" {
  export MODEL_RESPONSE='{"data":[{"id":""}]}'
  sync_catalog
  assert_unchanged
}

@test "router-only free models without workflow default leaves catalog unchanged" {
  export MODEL_RESPONSE='{"data":[{"id":"orcarouter/free","supported_endpoint_types":["openai","anthropic"],"router":{"builtin":true}}]}'
  sync_catalog
  assert_unchanged
  [[ "${output}" == *"deepseek/deepseek-v4.1-flash-1214-free"* ]]
  [[ "${output}" == *"pi-review"* ]]
}
