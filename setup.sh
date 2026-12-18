#!/usr/bin/env bash
# Create an AgentCore Gateway that serves the Oxylabs Web API MCP tools.
#
# Creates, in this order: an API key credential provider holding your Web API key,
# the gateway's IAM service role, a Cognito user pool for machine-to-machine sign-in,
# the gateway, and an MCP server target pointing at the hosted Oxylabs server.
# Writes the resulting IDs (no secrets) to .agentcore.env for check.py, agent.py and teardown.sh.
set -euo pipefail

: "${OXYLABS_WEB_API_KEY:?Set OXYLABS_WEB_API_KEY to your Oxylabs Web API key}"
export AWS_REGION="${AWS_REGION:-us-east-1}"
PREFIX="${PREFIX:-oxylabs-web-api}"
MCP_URL="${MCP_URL:-https://mcp.oxylabs.io/web-api-mcp}"
STATE_FILE="${STATE_FILE:-.agentcore.env}"

GATEWAY_NAME="${PREFIX}-gw"
PROVIDER_NAME="${PREFIX}-key"
ROLE_NAME="BedrockAgentCoreGateway-${PREFIX}"
POLICY_NAME="${PREFIX}-gateway-outbound"
TARGET_NAME="oxylabs"
SCOPE="${PREFIX}/invoke"

if [[ -e "$STATE_FILE" ]]; then
  echo "$STATE_FILE already exists. Run ./teardown.sh first, or set STATE_FILE to another path." >&2
  exit 1
fi

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
AC="arn:aws:bedrock-agentcore:${AWS_REGION}:${ACCOUNT_ID}"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

save() { echo "$1=$2" >> "$STATE_FILE"; }
save AWS_REGION "$AWS_REGION"
save PREFIX "$PREFIX"

wait_for() {  # wait_for <description> <command that prints a status>
  local what="$1" status
  shift
  for _ in $(seq 1 60); do
    status="$("$@")"
    case "$status" in
      READY) echo "  $what is READY"; return 0 ;;
      FAILED|*_FAILED) echo "  $what failed: $status" >&2; return 1 ;;
    esac
    sleep 5
  done
  echo "  timed out waiting for $what (last status: $status)" >&2
  return 1
}

echo "1/5 API key credential provider: $PROVIDER_NAME"
# The key goes through a private temp file so it never appears in argv or shell history.
(umask 077 && python3 -c 'import json, os, sys; json.dump({"name": sys.argv[1], "apiKey": os.environ["OXYLABS_WEB_API_KEY"]}, sys.stdout)' \
  "$PROVIDER_NAME" > "$WORKDIR/provider.json")
read -r PROVIDER_ARN SECRET_ARN < <(aws bedrock-agentcore-control create-api-key-credential-provider \
  --cli-input-json "file://$WORKDIR/provider.json" \
  --query '[credentialProviderArn, apiKeySecretArn.secretArn]' --output text)
rm -f "$WORKDIR/provider.json"
save PROVIDER_NAME "$PROVIDER_NAME"

echo "2/5 Gateway service role: $ROLE_NAME"
cat > "$WORKDIR/trust.json" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {"Service": "bedrock-agentcore.amazonaws.com"},
    "Action": "sts:AssumeRole",
    "Condition": {
      "StringEquals": {"aws:SourceAccount": "${ACCOUNT_ID}"},
      "ArnLike": {"aws:SourceArn": "${AC}:gateway/${GATEWAY_NAME}-*"}
    }
  }]
}
EOF
cat > "$WORKDIR/permissions.json" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "GetWorkloadAccessToken",
      "Effect": "Allow",
      "Action": "bedrock-agentcore:GetWorkloadAccessToken",
      "Resource": [
        "${AC}:workload-identity-directory/default",
        "${AC}:workload-identity-directory/default/workload-identity/${GATEWAY_NAME}-*"
      ]
    },
    {
      "Sid": "GetResourceApiKey",
      "Effect": "Allow",
      "Action": "bedrock-agentcore:GetResourceApiKey",
      "Resource": [
        "${AC}:workload-identity-directory/default",
        "${AC}:workload-identity-directory/default/workload-identity/${GATEWAY_NAME}-*",
        "${AC}:token-vault/default",
        "${PROVIDER_ARN}"
      ]
    },
    {
      "Sid": "GetSecretValue",
      "Effect": "Allow",
      "Action": "secretsmanager:GetSecretValue",
      "Resource": "${SECRET_ARN}"
    }
  ]
}
EOF
ROLE_ARN="$(aws iam create-role --role-name "$ROLE_NAME" \
  --assume-role-policy-document "file://$WORKDIR/trust.json" --query Role.Arn --output text)"
save ROLE_NAME "$ROLE_NAME"
aws iam put-role-policy --role-name "$ROLE_NAME" --policy-name "$POLICY_NAME" \
  --policy-document "file://$WORKDIR/permissions.json"
save POLICY_NAME "$POLICY_NAME"

echo "3/5 Cognito user pool for agent sign-in"
POOL_ID="$(aws cognito-idp create-user-pool --pool-name "${PREFIX}-gw" --query UserPool.Id --output text)"
save POOL_ID "$POOL_ID"
DOMAIN="${PREFIX}-$(python3 -c 'import secrets; print(secrets.token_hex(3))')"
aws cognito-idp create-user-pool-domain --user-pool-id "$POOL_ID" --domain "$DOMAIN" > /dev/null
save COGNITO_DOMAIN "$DOMAIN"
aws cognito-idp create-resource-server --user-pool-id "$POOL_ID" --identifier "$PREFIX" --name "$PREFIX" \
  --scopes ScopeName=invoke,ScopeDescription="Invoke the gateway" > /dev/null
CLIENT_ID="$(aws cognito-idp create-user-pool-client --user-pool-id "$POOL_ID" --client-name "${PREFIX}-agent" \
  --generate-secret --allowed-o-auth-flows client_credentials --allowed-o-auth-scopes "$SCOPE" \
  --allowed-o-auth-flows-user-pool-client --supported-identity-providers COGNITO \
  --query UserPoolClient.ClientId --output text)"
save CLIENT_ID "$CLIENT_ID"
save TOKEN_URL "https://${DOMAIN}.auth.${AWS_REGION}.amazoncognito.com/oauth2/token"
save SCOPE "$SCOPE"

echo "4/5 Gateway: $GATEWAY_NAME"
# A new IAM role can take a few seconds before AgentCore is allowed to assume it.
sleep 10
read -r GATEWAY_ID GATEWAY_URL < <(aws bedrock-agentcore-control create-gateway \
  --name "$GATEWAY_NAME" --role-arn "$ROLE_ARN" --protocol-type MCP \
  --authorizer-type CUSTOM_JWT \
  --authorizer-configuration "{\"customJWTAuthorizer\": {
      \"discoveryUrl\": \"https://cognito-idp.${AWS_REGION}.amazonaws.com/${POOL_ID}/.well-known/openid-configuration\",
      \"allowedClients\": [\"${CLIENT_ID}\"]}}" \
  --query '[gatewayId, gatewayUrl]' --output text)
save GATEWAY_ID "$GATEWAY_ID"
save GATEWAY_URL "$GATEWAY_URL"
wait_for "gateway" aws bedrock-agentcore-control get-gateway --gateway-identifier "$GATEWAY_ID" \
  --query status --output text

echo "5/5 MCP server target: $TARGET_NAME -> $MCP_URL"
TARGET_ID="$(aws bedrock-agentcore-control create-gateway-target \
  --gateway-identifier "$GATEWAY_ID" --name "$TARGET_NAME" \
  --target-configuration "{\"mcp\": {\"mcpServer\": {\"endpoint\": \"${MCP_URL}\"}}}" \
  --credential-provider-configurations "[{
      \"credentialProviderType\": \"API_KEY\",
      \"credentialProvider\": {\"apiKeyCredentialProvider\": {
        \"providerArn\": \"${PROVIDER_ARN}\",
        \"credentialLocation\": \"HEADER\",
        \"credentialParameterName\": \"Authorization\",
        \"credentialPrefix\": \"Bearer\"}}}]" \
  --query targetId --output text)"
save TARGET_ID "$TARGET_ID"
wait_for "target (tools synced)" aws bedrock-agentcore-control get-gateway-target \
  --gateway-identifier "$GATEWAY_ID" --target-id "$TARGET_ID" --query status --output text

echo
echo "Done. Gateway URL: $GATEWAY_URL"
echo "IDs saved to $STATE_FILE. Next: python check.py, then python agent.py"
