"""A Strands agent on Amazon Bedrock that uses the Oxylabs tools through the gateway."""

import os
import sys

from strands import Agent
from strands.models import BedrockModel

from gateway import gateway_client, load_state

# Any Bedrock model with tool use works; pick one your account has access to.
MODEL_ID = os.environ.get("BEDROCK_MODEL_ID", "us.anthropic.claude-haiku-4-5-20251001-v1:0")
PROMPT = " ".join(sys.argv[1:]) or (
    "Find the Amazon Bedrock AgentCore pricing page, read it, and tell me what the Gateway "
    "charges per 1,000 API invocations. Name the URL you read."
)

state = load_state()
with gateway_client(state) as gateway:
    agent = Agent(
        model=BedrockModel(model_id=MODEL_ID, region_name=state["AWS_REGION"]),
        tools=gateway.list_tools_sync(),
    )
    agent(PROMPT)
    print()
