"""Checks the node patches the device-handoff token can make, from inside its pod. Nothing is persisted."""

import json
import os
import sys
import time
import urllib.error

sys.path.insert(0, "/handoff")
import handoff  # noqa: E402

LABELS_DENIED = "device-handoff can change only the labels"
NODE_DENIED = "device-handoff can change only the node it runs on"


def patch(api, node, body):
    try:
        with api.open(
            "PATCH", "/api/v1/nodes/" + node, params={"dryRun": "All"}, body=body, content_type=handoff.MERGE_PATCH
        ) as response:
            return response.status, ""
    except urllib.error.HTTPError as e:
        return e.code, json.load(e).get("message", "")


def expect(api, name, node, body, denial=None):
    """Retries for a minute, since a new admission policy takes a few seconds to apply."""
    for _ in range(30):
        status, message = patch(api, node, body)
        if (status == 200 and denial is None) or (denial is not None and denial in message):
            print("ok: %s" % name)
            return
        time.sleep(2)
    sys.exit("failed: %s: %d %s" % (name, status, message))


def main(other_node):
    api = handoff.Api()
    node = os.environ["NODE_NAME"]
    operands = {"metadata": {"labels": {handoff.OPERANDS_LABEL: "false", handoff.OWNER_LABEL: "device-handoff"}}}
    expect(api, "operand labels on its own node", node, operands)
    expect(api, "another label", node, {"metadata": {"labels": {"handoff-probe": "true"}}}, LABELS_DENIED)
    expect(api, "an annotation", node, {"metadata": {"annotations": {"handoff-probe": "true"}}}, LABELS_DENIED)
    expect(api, "the node spec", node, {"spec": {"unschedulable": True}}, LABELS_DENIED)
    expect(api, "operand labels on another node", other_node, operands, NODE_DENIED)


if __name__ == "__main__":
    main(sys.argv[1])
