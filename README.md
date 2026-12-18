# Oxylabs Web API on Amazon Bedrock AgentCore Gateway

Give agents in your AWS account live web access through [Amazon Bedrock AgentCore Gateway](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/gateway.html). You add the hosted [Oxylabs Web API MCP server](https://github.com/oxylabs/web-api-mcp) as an MCP server target, AgentCore keeps your Web API key, and every agent that uses the gateway gets the Oxylabs tools: web search, page scraping as Markdown or JSON, company search and dedicated scrapers.

There is nothing to deploy on the Oxylabs side. The gateway calls `https://mcp.oxylabs.io/web-api-mcp` with your key in an `Authorization: Bearer` header.

```
agent ──(Cognito token)──▶ AgentCore Gateway ──(Authorization: Bearer <Web API key>)──▶ mcp.oxylabs.io/web-api-mcp
                              key stored in AgentCore Identity
```

- [What you need](#what-you-need)
- [Quick start with the scripts](#quick-start-with-the-scripts)
- [Set it up in the AWS console](#set-it-up-in-the-aws-console)
- [Set it up with the AWS CLI](#set-it-up-with-the-aws-cli)
- [Use the tools from an agent](#use-the-tools-from-an-agent)
- [Good to know](#good-to-know)
- [Troubleshooting](#troubleshooting)
- [Clean up](#clean-up)

## What you need

- **An Oxylabs Web API key.** In the [Oxylabs dashboard](https://dashboard.oxylabs.io/?utm_source=github&utm_medium=referral&utm_content=web-api-agentcore&groupid=877), create a **Web API** instance, open it, and copy the API key at the top of the instance page.
- **An AWS account** in a Region where AgentCore Gateway is available, such as `us-east-1`, `us-west-2`, `eu-central-1` or `eu-west-1`.
- **Permissions** to manage AgentCore Gateway and Identity (the `BedrockAgentCoreFullAccess` managed policy covers it), to create an IAM role, and to create a Cognito user pool.
- For the scripts: the AWS CLI v2, Python 3.10+, and AWS credentials for that account (`aws sts get-caller-identity` should work).
- For the example agent: access to a model on Amazon Bedrock that supports tool use. Anthropic models need a one-time use-case form in the Bedrock console's model catalog.

## Quick start with the scripts

```bash
git clone https://github.com/oxylabs/web-api-agentcore && cd web-api-agentcore
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt

export AWS_REGION=us-east-1
export OXYLABS_WEB_API_KEY="your_api_key_here"
./setup.sh          # under a minute; writes the IDs to .agentcore.env
python check.py     # lists the tools and runs one search through the gateway
python agent.py     # a Strands agent on Bedrock that uses the tools
./teardown.sh       # deletes everything setup.sh created
```

`setup.sh` creates five things, named with the `PREFIX` you set (default `oxylabs-web-api`):

1. An **API key credential provider** in AgentCore Identity that holds your Web API key. AgentCore stores the key in AWS Secrets Manager. The script passes it through a private temporary file, so it doesn't end up in your shell history.
2. An **IAM service role** for the gateway, allowed to read only that key.
3. A **Cognito user pool** with an app client for machine-to-machine sign-in. Agents send its access token to the gateway.
4. The **gateway**, with JWT authorization through that user pool.
5. An **MCP server target** named `oxylabs` that points at the hosted Oxylabs server and sends the key as an `Authorization` header with the `Bearer` prefix.

`check.py` and `agent.py` read the client secret from Cognito with your AWS credentials, which keeps the example short. In production, give the agent its client ID and secret through Secrets Manager, or use your own identity provider.

## Set it up in the AWS console

Open the [Amazon Bedrock AgentCore console](https://console.aws.amazon.com/bedrock-agentcore/home) in the Region you want.

1. **Store the key.** Go to **Tools → Outbound Auth** and choose **Add Outbound Auth → API key**. Enter a name, for example `oxylabs-web-api-key`. Under **API key type**, keep **API key only** and paste your Web API key (or choose **API key via Secrets Manager** if the key is already in a secret). Choose **Add**.
2. **Start the gateway.** Go to **Resources → Gateways** and choose **Create Gateway**.
   - **Step 1, Define gateway details:** enter a gateway name. Under **Permissions**, keep **Create default role**.
   - **Step 2, Configure Inbound Identity:** this sets how your agents sign in to the gateway. Keep **Use JSON Web Tokens (JWT)** with **Quick create configurations with Cognito**, or choose **Use existing Identity provider configurations** for your own OAuth provider.
3. **Add the target (step 3, Add targets).**
   - **Select a target protocol:** MCP target. **Target name:** for example `oxylabs`. It becomes the tool name prefix (`oxylabs___search`).
   - **Passthrough:** keep **Do not use passthrough - default aggregated**.
   - **Target type:** MCP server. **MCP endpoint:** `https://mcp.oxylabs.io/web-api-mcp`. **MCP listing mode:** keep **Default**.
   - **Outbound Auth configurations:** API key, and under **API key** choose the key from step 1.
   - Expand **Additional configurations - optional** and fill it in. The section is marked optional, but the Oxylabs server needs it: **Authorization key location** Header, **Parameter name** `Authorization`, **Prefix** `Bearer`. Without these the console saves the target with no key, and every tool call answers that the Web API key is missing.
4. **Step 4, Review and create:** choose **Create Gateway**. With **Quick create configurations with Cognito**, the page then shows the Cognito client ID and client secret once. Save them. The scope to request is `<gateway name>/genesis-gateway:invoke`.
5. Open the gateway's **Configuration** tab. When the target in **Targets** shows **Ready**, the tools are synced. Copy the **Gateway resource URL** (it ends in `/mcp`) for your agents. **View code** on the gateway page shows how to get a token and connect.

Set the key on the target when you create it. The console gives the default role access to the key at that point. If you add or change the key on the target later with **Edit**, the role isn't updated, and calls fail with `not authorized to perform: bedrock-agentcore:GetWorkloadAccessToken`. Then attach the permissions from [the CLI section](#set-it-up-with-the-aws-cli) to the role yourself.

## Set it up with the AWS CLI

These are the commands `setup.sh` runs, for when you want to adapt them. Replace the values in angle brackets.

**1. API key credential provider.** Keep the key out of the command line by passing a JSON file. Delete the file afterwards.

```bash
aws bedrock-agentcore-control create-api-key-credential-provider \
  --cli-input-json file://provider.json \
  --query '[credentialProviderArn, apiKeySecretArn.secretArn]' --output text
# provider.json: {"name": "oxylabs-web-api-key", "apiKey": "<your Web API key>"}
```

**2. Gateway service role.** The trust policy lets AgentCore assume the role:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {"Service": "bedrock-agentcore.amazonaws.com"},
    "Action": "sts:AssumeRole",
    "Condition": {
      "StringEquals": {"aws:SourceAccount": "<account-id>"},
      "ArnLike": {"aws:SourceArn": "arn:aws:bedrock-agentcore:<region>:<account-id>:gateway/<gateway-name>-*"}
    }
  }]
}
```

When you create the gateway with the CLI or an SDK, AgentCore doesn't add the permissions that read the key, so attach them yourself:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": "bedrock-agentcore:GetWorkloadAccessToken",
      "Resource": [
        "arn:aws:bedrock-agentcore:<region>:<account-id>:workload-identity-directory/default",
        "arn:aws:bedrock-agentcore:<region>:<account-id>:workload-identity-directory/default/workload-identity/<gateway-name>-*"
      ]
    },
    {
      "Effect": "Allow",
      "Action": "bedrock-agentcore:GetResourceApiKey",
      "Resource": [
        "arn:aws:bedrock-agentcore:<region>:<account-id>:workload-identity-directory/default",
        "arn:aws:bedrock-agentcore:<region>:<account-id>:workload-identity-directory/default/workload-identity/<gateway-name>-*",
        "arn:aws:bedrock-agentcore:<region>:<account-id>:token-vault/default",
        "<credential provider ARN from step 1>"
      ]
    },
    {
      "Effect": "Allow",
      "Action": "secretsmanager:GetSecretValue",
      "Resource": "<secret ARN from step 1>"
    }
  ]
}
```

```bash
aws iam create-role --role-name BedrockAgentCoreGateway-oxylabs --assume-role-policy-document file://trust.json
aws iam put-role-policy --role-name BedrockAgentCoreGateway-oxylabs \
  --policy-name oxylabs-gateway-outbound --policy-document file://permissions.json
```

**3. Gateway.** This example uses a Cognito user pool with a client-credentials app client (see `setup.sh` for the Cognito commands). Any OIDC identity provider works.

```bash
aws bedrock-agentcore-control create-gateway \
  --name oxylabs-web-api-gw \
  --role-arn arn:aws:iam::<account-id>:role/BedrockAgentCoreGateway-oxylabs \
  --protocol-type MCP \
  --authorizer-type CUSTOM_JWT \
  --authorizer-configuration '{"customJWTAuthorizer": {
      "discoveryUrl": "https://cognito-idp.<region>.amazonaws.com/<user-pool-id>/.well-known/openid-configuration",
      "allowedClients": ["<app-client-id>"]}}' \
  --query '[gatewayId, gatewayUrl]' --output text
```

**4. MCP server target.**

```bash
aws bedrock-agentcore-control create-gateway-target \
  --gateway-identifier <gateway-id> \
  --name oxylabs \
  --target-configuration '{"mcp": {"mcpServer": {"endpoint": "https://mcp.oxylabs.io/web-api-mcp"}}}' \
  --credential-provider-configurations '[{
      "credentialProviderType": "API_KEY",
      "credentialProvider": {"apiKeyCredentialProvider": {
        "providerArn": "<credential provider ARN>",
        "credentialLocation": "HEADER",
        "credentialParameterName": "Authorization",
        "credentialPrefix": "Bearer"}}}]'

aws bedrock-agentcore-control get-gateway-target --gateway-identifier <gateway-id> \
  --target-id <target-id> --query '{status: status, reasons: statusReasons}'
```

## Use the tools from an agent

Any MCP client that supports streamable HTTP with a custom header can use the gateway. Send the access token from your identity provider as `Authorization: Bearer <token>` to the gateway URL. The tools are named after the target, `oxylabs___<tool>`:

| Tool | What it does |
|---|---|
| `oxylabs___search` | Search the live web, returns ranked organic results |
| `oxylabs___scrape` | Read a URL, or a list of URLs, as Markdown, a screenshot, or JSON fields |
| `oxylabs___search_companies` | Search companies by name or description, returns company profiles |
| `oxylabs___list_scrapers` / `oxylabs___run_scraper` | Find and run a dedicated scrape endpoint with its own parameters |
| `oxylabs___check_requests` / `oxylabs___read_result` | Collect background requests and read long results in parts |

With [Strands Agents](https://strandsagents.com):

```python
from strands import Agent
from strands.models import BedrockModel
from strands.tools.mcp import MCPClient

gateway = MCPClient(url=GATEWAY_URL, headers={"Authorization": f"Bearer {access_token}"})
with gateway:
    agent = Agent(
        model=BedrockModel(model_id="us.anthropic.claude-haiku-4-5-20251001-v1:0"),
        tools=gateway.list_tools_sync(),
    )
    agent("Search the web for this week's AWS announcements and summarize the top three.")
```

`agent.py` is the runnable version. Pass your own prompt as arguments, and set `BEDROCK_MODEL_ID` to use another model.

## Good to know

- **Long calls.** Pages that need JavaScript rendering take longer: 15–40 seconds is common, and several pages in one call can take minutes. In our tests the gateway passed calls of over three minutes. When a page takes longer than the server waits, the tool returns a request ID, and the agent can collect the result with `oxylabs___check_requests`.
- **Tool updates.** The gateway syncs the tool list when the target is created or updated. When the Oxylabs server adds or changes tools, sync again with `aws bedrock-agentcore-control synchronize-gateway-targets --gateway-identifier <gateway-id> --target-id-list <target-id>`, or select the target in the gateway's **Configuration** tab and choose **Sync**.
- **Rotating the key.** Run `aws bedrock-agentcore-control update-api-key-credential-provider --cli-input-json file://provider.json` with the new key. The target keeps pointing at the same credential provider, so nothing else changes.
- **Inbound auth.** Don't create the gateway with no authorization. Anyone with the URL could then use the tools, and the calls are billed to your Web API key. For agents that run inside AWS, IAM authorization (`AWS_IAM`) is an alternative to JWT.
- **Semantic search.** For gateways with many targets, AgentCore can add a tool-search tool. You can only turn it on when you create the gateway (`--protocol-configuration '{"mcp": {"searchType": "SEMANTIC"}}'`).
- **Cost.** AgentCore Gateway charges per call and per indexed tool. See [AgentCore pricing](https://aws.amazon.com/bedrock/agentcore/pricing/). Web API usage is billed by Oxylabs as usual.

## Troubleshooting

- **The tools are listed, but every call says the API key is missing or authentication failed.** The Oxylabs server lists its tools without checking the key, so a synced target doesn't prove the key is right. Check the credential provider's key, and that the target sends it as `Authorization` with the prefix `Bearer`.
- **Every call fails with `not authorized to perform: bedrock-agentcore:GetWorkloadAccessToken` (or `GetResourceApiKey`).** The gateway's role can't read the key. This happens when the key was added to the target after the gateway was created. Attach the permissions from the CLI section to the role.
- **The target status is `FAILED`.** Read `statusReasons` with `get-gateway-target`. Check that the endpoint is exactly `https://mcp.oxylabs.io/web-api-mcp`.
- **The gateway returns 401 or 403 to your agent.** The token isn't from the gateway's identity provider, its client isn't in `allowedClients`, or it has expired (Cognito tokens last an hour by default).
- **Bedrock says the model isn't available, or that the account is being verified.** New AWS accounts can wait a few hours for Bedrock access, and some models need the Anthropic use-case form or aren't offered to every account. Try another model with `BEDROCK_MODEL_ID`.
- **`setup.sh` stopped halfway.** Run `./teardown.sh`. It deletes whatever was saved to `.agentcore.env`, then run `./setup.sh` again.

## Clean up

`./teardown.sh` deletes the target, the gateway, the credential provider (and its secret), the Cognito user pool and the IAM role. In the console, delete them in the same order: the gateway (with its targets) under **Resources → Gateways**, then the key under **Tools → Outbound Auth**. If you used **Quick create configurations with Cognito** and **Create default role**, also delete that user pool in Cognito and that role in IAM.

## License

MIT. See [LICENSE](LICENSE).
