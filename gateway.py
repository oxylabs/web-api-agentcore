"""Connect to the gateway that setup.sh created: read its IDs and get an access token."""

import os
from pathlib import Path

import boto3
import httpx
from strands.tools.mcp import MCPClient


def load_state(path: str = os.environ.get("STATE_FILE", ".agentcore.env")) -> dict[str, str]:
    lines = Path(path).read_text().splitlines()
    return dict(line.split("=", 1) for line in lines if "=" in line)


def access_token(state: dict[str, str]) -> str:
    """Get a token from Cognito with the client credentials grant.

    The sample reads the client secret from Cognito with your AWS credentials. In production, give
    the agent its client ID and secret through Secrets Manager or your own identity provider.
    """
    cognito = boto3.client("cognito-idp", region_name=state["AWS_REGION"])
    client = cognito.describe_user_pool_client(UserPoolId=state["POOL_ID"], ClientId=state["CLIENT_ID"])
    secret = client["UserPoolClient"]["ClientSecret"]
    response = httpx.post(
        state["TOKEN_URL"],
        auth=(state["CLIENT_ID"], secret),
        data={"grant_type": "client_credentials", "scope": state["SCOPE"]},
    )
    response.raise_for_status()
    return response.json()["access_token"]


def gateway_client(state: dict[str, str]) -> MCPClient:
    return MCPClient(url=state["GATEWAY_URL"], headers={"Authorization": f"Bearer {access_token(state)}"})
