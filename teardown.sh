#!/usr/bin/env bash
# Delete everything setup.sh created, using the IDs it saved. Safe to re-run after a partial setup.
set -uo pipefail

STATE_FILE="${STATE_FILE:-.agentcore.env}"
if [[ ! -f "$STATE_FILE" ]]; then
  echo "$STATE_FILE not found; nothing to delete." >&2
  exit 1
fi
# shellcheck disable=SC1090
source "$STATE_FILE"
export AWS_REGION

step() { echo "- $1"; }

if [[ -n "${GATEWAY_ID:-}" ]]; then
  for tid in $(aws bedrock-agentcore-control list-gateway-targets --gateway-identifier "$GATEWAY_ID" \
      --query 'items[].targetId' --output text 2>/dev/null); do
    step "target $tid"
    aws bedrock-agentcore-control delete-gateway-target --gateway-identifier "$GATEWAY_ID" --target-id "$tid" > /dev/null
  done
  for _ in $(seq 1 30); do
    left="$(aws bedrock-agentcore-control list-gateway-targets --gateway-identifier "$GATEWAY_ID" \
      --query 'length(items)' --output text 2>/dev/null || echo 0)"
    [[ "$left" == "0" ]] && break
    sleep 5
  done
  step "gateway $GATEWAY_ID"
  aws bedrock-agentcore-control delete-gateway --gateway-identifier "$GATEWAY_ID" > /dev/null
fi

if [[ -n "${PROVIDER_NAME:-}" ]]; then
  step "API key credential provider $PROVIDER_NAME"
  aws bedrock-agentcore-control delete-api-key-credential-provider --name "$PROVIDER_NAME"
fi

if [[ -n "${POOL_ID:-}" ]]; then
  if [[ -n "${COGNITO_DOMAIN:-}" ]]; then
    step "Cognito domain $COGNITO_DOMAIN"
    aws cognito-idp delete-user-pool-domain --user-pool-id "$POOL_ID" --domain "$COGNITO_DOMAIN"
  fi
  step "Cognito user pool $POOL_ID"
  aws cognito-idp delete-user-pool --user-pool-id "$POOL_ID"
fi

if [[ -n "${ROLE_NAME:-}" ]]; then
  if [[ -n "${POLICY_NAME:-}" ]]; then
    step "role policy $POLICY_NAME"
    aws iam delete-role-policy --role-name "$ROLE_NAME" --policy-name "$POLICY_NAME"
  fi
  step "IAM role $ROLE_NAME"
  aws iam delete-role --role-name "$ROLE_NAME"
fi

rm -f "$STATE_FILE"
echo "Done."
