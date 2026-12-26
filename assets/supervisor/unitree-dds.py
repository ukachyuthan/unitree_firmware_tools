#!/usr/bin/python3
"""
unitree-dds.py — tiny DDS one-shot helper for the posture service.

Sends a single Unitree API request on the robot's own CycloneDDS bus, using the
message types that ship in /unitree/module/bashrunner. Two uses:

    unitree-dds.py led <color>     # VUI SET_LED  (front-face status light)
    unitree-dds.py sport <api_id>  # sport request (e.g. 1005 StandDown / crouch)

Colors seen to work on the Go2 face LED: red, green, blue, yellow, purple,
cyan, white, NONE (off). The request pattern mirrors the robot's own
programming_actuator (api_id 1007 for SET_LED; lease id 0; binary=[0]).

Kept dependency-free beyond what /usr/bin/python3 already has on the robot
(cyclonedds + the bashrunner IDL packages). Safe to run repeatedly.
"""
import os
import sys
import time
import json

os.environ.setdefault("CYCLONEDDS_URI", "/unitree/etc/cyclonedds.xml")
sys.path.insert(0, "/unitree/module/bashrunner")

from cyclonedds.domain import DomainParticipant
from cyclonedds.topic import Topic
from cyclonedds.pub import DataWriter
from unitree_api.msg.dds_ import (
    Request_,
    RequestHeader_,
    RequestIdentity_,
    RequestLease_,
    RequestPolicy_,
)

VUI_TOPIC = "rt/api/vui/request"
SPORT_TOPIC = "rt/api/sport/request"
VUI_API_SET_LED = 1007


def _request(api_id, parameter):
    header = RequestHeader_(
        RequestIdentity_(id=time.time_ns(), api_id=api_id),
        RequestLease_(id=0),
        RequestPolicy_(priority=0, noreply=False),
    )
    return Request_(header=header, parameter=parameter, binary=[0])


def _send(topic, api_id, parameter, repeat=3, gap=0.15):
    dp = DomainParticipant(0)
    writer = DataWriter(dp, Topic(dp, topic, Request_))
    req = _request(api_id, parameter)
    for _ in range(repeat):
        writer.write(req)
        time.sleep(gap)


def main(argv):
    if len(argv) < 2:
        print("usage: unitree-dds.py led <color> | sport <api_id>", file=sys.stderr)
        return 2
    kind = argv[1]
    if kind == "led":
        color = argv[2] if len(argv) > 2 else "green"
        # time:0 asks the firmware to hold the colour; the posture loop also
        # re-asserts periodically, so a short-lived interpretation is covered too.
        _send(VUI_TOPIC, VUI_API_SET_LED, json.dumps({"color": color, "time": 0}))
    elif kind == "sport":
        api_id = int(argv[2]) if len(argv) > 2 else 1005  # 1005 = StandDown (crouch)
        _send(SPORT_TOPIC, api_id, "")
    else:
        print(f"unknown kind: {kind}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
