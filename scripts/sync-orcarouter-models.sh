#!/usr/bin/env bash
set -euo pipefail

config_path="${1:-config/orcarouter-models.json}"
api_base="${ORCAROUTER_API_BASE_URL:-https://api.orcarouter.ai/v1}"
api_key="${ORCAROUTER_API_KEY:-}"
# Must stay in sync with the pi-review workflow default model.
default_model='deepseek/deepseek-v4.1-flash-1214-free'

tmp_dir="$(mktemp -d)"
updated_config=''
trap 'rm -rf -- "${tmp_dir}"; if [[ -n "${updated_config}" ]]; then rm -f -- "${updated_config}"; fi' EXIT

models_response="${tmp_dir}/models.json"
curl_args=(
  --fail-with-body --silent --show-error --retry 3 --retry-all-errors
  -H 'Accept: application/json'
)
if [[ -n "${api_key}" ]]; then
  curl_args+=(-H "Authorization: Bearer ${api_key}")
fi

if ! curl "${curl_args[@]}" "${api_base%/}/models" > "${models_response}"; then
  echo 'Failed to fetch OrcaRouter models.' >&2
  exit 1
fi

if ! jq -e '
  (.data | type == "array")
  and (.data | length > 0)
  and all(.data[]; (.id | type == "string") and (.id | length > 0))
' "${models_response}" > /dev/null; then
  echo 'OrcaRouter returned an invalid or empty model listing.' >&2
  exit 1
fi

free_models="${tmp_dir}/free-models.json"
jq '
  def is_free_chat:
    ((.supported_endpoint_types // []) | index("openai") != null)
    and (
      .id == "orcarouter/free"
      or (.pricing.request? == "0.000000")
      or (.pricing.request? == "0")
      or ((.pricing.prompt? == "0" or .pricing.prompt? == "0.000000" or .pricing.prompt_per_million? == "0.000000")
        and (.pricing.completion? == "0" or .pricing.completion? == "0.000000" or .pricing.completion_per_million? == "0.000000"))
    );
  def to_model($all):
    . as $m
    | ($m.id | sub("-free$"; "")) as $paid_id
    | ([$all[] | select(.id == $paid_id)][0] // {}) as $paid
    | ($m.context_length // $m.top_provider.context_length // $paid.context_length // $paid.top_provider.context_length // null) as $ctx
    | ($m.max_completion_tokens // $m.top_provider.max_completion_tokens // $paid.max_completion_tokens // $paid.top_provider.max_completion_tokens // null) as $max_tok
    | ($m.architecture.input_modalities // $paid.architecture.input_modalities // null) as $mods
    | ($m.supported_parameters // $paid.supported_parameters // []) as $params
    | {id: $m.id, name: $m.id}
    + (if ($params | any(. == "reasoning" or . == "reasoning_effort")) then {reasoning: true} else {} end)
    + (if $mods != null then {input: (if ($mods | index("image") != null) then ["text", "image"] else ["text"] end)} else {} end)
    + (if ($ctx != null and $ctx > 0) then {contextWindow: $ctx} else {} end)
    + (if ($max_tok != null and $max_tok > 0) then {maxTokens: $max_tok} else {} end);
  .data as $all
  | [$all[] | select(is_free_chat) | to_model($all)]
  | unique_by(.id)
  | sort_by(.id)
' "${models_response}" > "${free_models}"

if ! jq -e 'length > 0' "${free_models}" > /dev/null; then
  echo 'OrcaRouter returned no usable free chat models; refusing to update the config.' >&2
  exit 1
fi

if ! jq -e --arg id "${default_model}" 'any(.[]; .id == $id)' "${free_models}" > /dev/null; then
  echo "Default pi-review model ${default_model} is unavailable; update the pi-review workflow default alongside the catalog before syncing." >&2
  exit 1
fi

# Construct the complete replacement before touching the catalog.
updated_config="$(mktemp "${config_path}.XXXXXXXX")"
jq --slurpfile fetched "${free_models}" '
  .providers.orcarouter.models as $existing |
  .providers.orcarouter.models = [
    $fetched[0][] as $model |
    ([$existing[] | select(.id == $model.id)][0] // $model)
  ]
' "${config_path}" > "${updated_config}"
mv -- "${updated_config}" "${config_path}"
updated_config=''
