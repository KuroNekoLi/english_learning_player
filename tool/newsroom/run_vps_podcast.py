"""Container entry point. The host supplies a single dated packet and short-lived credentials."""
import json
import sys

import podcast_pipeline as pipeline


class Runtime:
    def __init__(self, payload):
        self.packet = payload["packet"]
        self.access = payload["accessToken"]
        self.worker = payload.get("worker")

    def fetch_vps_prompt_packet(self, day):
        return self.packet["day"], self.packet["targets"], self.packet["prompt"]

    def get_adc_access_token(self):
        if not self.access:
            raise RuntimeError("Missing temporary access token")
        return self.access

    def hydrate_coordinator_env(self):
        if not self.worker or self.worker["workerId"] != "elp-daily-podcast-linux-v1":
            raise RuntimeError("No enrolled Linux worker")
        return {**self.worker, "baseUrl": "http://migration-workflow-coordinator-production:8090"}


if __name__ == "__main__":
    runtime = Runtime(json.load(sys.stdin))
    raise SystemExit(pipeline.main(sys.argv[1:], runtime=runtime))
