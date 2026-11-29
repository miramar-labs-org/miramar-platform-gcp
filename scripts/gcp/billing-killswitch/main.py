"""Billing kill switch: unlink billing from the project when a budget is exceeded.

Triggered by the Pub/Sub topic a Cloud Billing budget publishes to (scripts/gcp/lockdown-gpu.sh
--killswitch). Unlinking billing STOPS EVERY PAID RESOURCE in the project (GKE nodes, disks,
IPs, GPUs); re-link it manually in the console afterwards. It is the last line of defence
behind the GPU quota caps — budget data lags by hours, so it bounds a bill, it can't prevent one.
"""

import base64
import json
import os

import functions_framework
from googleapiclient import discovery

PROJECT_NAME = f"projects/{os.environ['PROJECT_ID']}"


@functions_framework.cloud_event
def stop_billing(cloud_event):
    data = json.loads(base64.b64decode(cloud_event.data["message"]["data"]).decode())
    cost, budget = float(data["costAmount"]), float(data["budgetAmount"])
    if cost <= budget:
        print(f"cost {cost} <= budget {budget}: no action")
        return
    billing = discovery.build("cloudbilling", "v1", cache_discovery=False)
    info = billing.projects().getBillingInfo(name=PROJECT_NAME).execute()
    if not info.get("billingEnabled"):
        print("billing already disabled")
        return
    billing.projects().updateBillingInfo(name=PROJECT_NAME, body={"billingAccountName": ""}).execute()
    print(f"cost {cost} > budget {budget}: billing DISABLED for {PROJECT_NAME}")
