#!/usr/bin/env python3
"""Operator-assisted macOS filter checks. Never installs, enables or changes a policy."""

import argparse
from contextlib import ExitStack
from pathlib import Path
import secrets
import select
import socket
import subprocess
import sys
import tempfile
import time

IP = "127.0.0.1"
BLOCKED = "blocked.portpilot.test"
SIBLING = "sibling.portpilot.test"


def confirm(step):
    if input(f"{step}\nType yes when confirmed, or Enter to stop > ").strip() != "yes":
        raise RuntimeError("operator stopped the check")


class Client:
    def __init__(self, resources, binary, listener, control, label):
        self.listener = listener
        self.control = control
        self.label = label
        ports = [str(sock.getsockname()[1]) for sock in (listener, control)]
        self.proc = subprocess.Popen([binary, *ports], stdin=subprocess.PIPE, text=True)
        resources.callback(self.close)
        print(f"Client {label} PID {self.proc.pid}")
        self.start(IP)
        # Keep this connection open so the PID stays selectable in PortPilot.
        self.anchor = resources.enter_context(self.receive(6))

    def close(self):
        if not self.proc.stdin.closed:
            self.proc.stdin.close()
        self.proc.wait(timeout=5)

    def send(self, command):
        nonce = secrets.token_hex(16)
        self.proc.stdin.write(f"{command} {nonce}\n")
        self.proc.stdin.flush()
        return nonce.encode()

    def start(self, host=IP):
        self.nonce = self.send(host)

    @staticmethod
    def expect(peer, nonce):
        deadline = time.monotonic() + 3
        while nonce:
            peer.settimeout(max(0, deadline - time.monotonic()))
            data = peer.recv(len(nonce))
            if not data or not nonce.startswith(data):
                raise RuntimeError("unexpected client, closed socket or delayed connection")
            nonce = nonce[len(data):]

    def existing(self):
        # Probe the same connection without cancelling any outstanding fresh flow.
        self.expect(self.anchor, self.send("anchor"))
        print(f"{self.label} sent data on its original socket.")

    def other_port(self):
        self.start("control")
        self.receive(6, control=True).close()
        print(f"{self.label} reached the control port.")

    def quiet(self, duration):
        if select.select([self.listener, self.control], [], [], duration)[0]:
            raise RuntimeError(f"target received an unexpected connection during {self.label}'s check")
        if self.proc.poll() is not None:
            raise RuntimeError(f"client {self.label} exited. Check fixture prerequisites")

    def receive(self, timeout, *, control=False):
        expected = self.control if control else self.listener
        ready = select.select([self.listener, self.control], [], [], timeout)[0]
        if not ready:
            raise RuntimeError(f"target did not receive {self.label}'s expected connection")
        if ready != [expected]:
            raise RuntimeError("unexpected connection on the other port")
        peer, _ = expected.accept()
        try:
            self.expect(peer, self.nonce)
        except BaseException:
            peer.close()
            raise
        return peer

    def check(self, host=IP, *, denied=False):
        self.start(host)
        if denied:
            self.quiet(3)
            self.proc.stdin.write("cancel\n")
            self.proc.stdin.flush()
            # A timeout alone cannot distinguish a policy denial from a broken client.
            confirm(f"{self.label} {host} did not reach the target. Confirm the matching drop counter or decision advanced.")
        else:
            self.receive(6).close()
            print(f"{self.label} {host} reached the target.")


def manual_release(a, b):
    # The provider starts its deadline when the operator arms the rule.
    # Starting before the prompt includes the time spent confirming it.
    start = time.monotonic()
    confirm("In Process policies, connect and arm a fresh Pause new for A with no scope. Confirm promptly.")
    a.start()
    a.quiet(2)
    a.existing()
    b.check()
    confirm("Confirm one held flow for A, then Release it before the 30-second deadline.")
    a.receive(5).close()
    if time.monotonic() - start >= 28:
        raise RuntimeError("release too close to expiry to distinguish from timeout")


def process_checks(a, b):
    manual_release(a, b)
    port = a.listener.getsockname()[1]
    confirm(f"For A, set IP {IP} and port {port}, then Block new. Confirm both fields on the rule. Leave B unrestricted.")
    a.check(denied=True)
    a.existing()
    a.other_port()
    b.check()
    confirm("Close Process policies. Confirm the controller disconnected.")
    a.check()
    confirm("Reconnect. Clear both scope fields. Pause new for A and confirm within 4 seconds. Leave the panel open.")
    start = time.monotonic()
    a.start()
    a.quiet(24)
    a.receive(12).close()
    print(f"Deadline released A after {time.monotonic() - start:.1f} seconds.")
    confirm("Confirm the rule expired, then close Process policies.")
    a.check()


def site_checks(a, b, replacement):
    for client in (a, b):
        client.check(BLOCKED)
        client.check(SIBLING)
    confirm(f"In My apps, set an exact All my apps block on {BLOCKED}. Enable decisions for this test.")
    a.check(BLOCKED, denied=True)
    a.existing()
    b.check(SIBLING)
    a.check()
    confirm("Check the skipped-name counter for the IP flow. Set an allowlist for A containing both fixture names. Close Process policies.")
    a.check(BLOCKED, denied=True)
    b.check(BLOCKED, denied=True)
    confirm(f"Temporarily allow {BLOCKED} at the account level.")
    a.check(BLOCKED)
    confirm("Revoke the account exception.")
    a.check(BLOCKED, denied=True)
    confirm("Clear the account policy. Replace A's allowlist with a block on the same name.")
    a.check(BLOCKED, denied=True)
    b.check(BLOCKED)
    a.close()
    c = replacement()
    c.check(BLOCKED)
    confirm("Confirm A's rule expired. Reapply the account block.")
    c.check(BLOCKED, denied=True)
    confirm("Disconnect My apps and release all site policies.")
    c.check(BLOCKED)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("baseline", "process", "sites"))
    mode = parser.parse_args().mode
    if mode != "baseline":
        if not sys.stdin.isatty():
            raise RuntimeError("live checks require an operator at the terminal")
        confirm("Use an isolated account with Guard off, the signed filter approved and enabled, and no existing rules.")
    script = Path(__file__).with_name("filter-loopback-client.swift")
    with ExitStack() as resources:
        binary = Path(resources.enter_context(tempfile.TemporaryDirectory())) / "filter-client"
        subprocess.run(["/usr/bin/swiftc", script, "-o", binary], check=True)

        def listen(label):
            sock = resources.enter_context(socket.socket())
            sock.bind((IP, 0))
            sock.listen(8)
            print(f"Loopback {label} {IP}:{sock.getsockname()[1]}")
            return sock

        listener, control = listen("target"), listen("control")

        def client(name):
            return Client(resources, binary, listener, control, name)

        a, b = client("A"), client("B")
        for participant in (a, b):
            participant.check()
            participant.other_port()
            participant.existing()
        if mode == "process":
            process_checks(a, b)
        elif mode == "sites":
            site_checks(a, b, lambda: client("replacement"))
        else:
            a.close()
            client("replacement").check()
            b.check()
            print("Baseline only. No filter enforcement tested.")
    if mode != "baseline":
        confirm("Disable the filter in Process policies and confirm its disabled state in System Settings.")
        print(f"Completed operator-assisted {mode} checks.")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.SubprocessError, EOFError, KeyboardInterrupt) as error:
        sys.exit(f"Check stopped — {error}. Release any fixture policies and verify the filter is disabled.")
