"""Wait for the required board bases without waiting for the entire SDK matrix."""
import json
import os
import sys
import time

from fetch_pico_base import REPO, api, requires_current_sdk


def main():
    sdk_commit = sys.argv[1]
    matrix = json.loads(os.environ['BOARD_MATRIX'])['include']
    targets = {f"openhd-base-{board['id']}" for board in matrix
               if requires_current_sdk(board['id'])}
    while targets:
        runs = api(f'repos/{REPO}/actions/workflows/build.yml/runs?branch=main&head_sha={sdk_commit}')['workflow_runs']
        available = set()
        for run in runs:
            artifacts = api(f'repos/{REPO}/actions/runs/{run["id"]}/artifacts')['artifacts']
            available.update(item['name'] for item in artifacts if not item['expired'])
        missing = targets - available
        if not missing or all(run['status'] == 'completed' for run in runs):
            # Assembly also accepts an already published base with the exact revision.
            return
        print(f'Waiting for {", ".join(sorted(missing))}', flush=True)
        time.sleep(30)


if __name__ == '__main__':
    main()
