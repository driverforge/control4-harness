#!/usr/bin/env python3
"""Refresh the factual API inventory from the published DriverWorks reference."""

import argparse
from html.parser import HTMLParser
from pathlib import Path
from urllib.request import urlopen

API = "https://snap-one.github.io/docs-driverworks-api/"
LIGHT = "https://snap-one.github.io/docs-driverworks-proxyprotocol-lightv2/"
NAMESPACES = {
    "tcpclient-interface": "TCPClient",
    "tcpserver-interface": "TCPServer",
    "c4ssh-interface": "SSH",
    "mqtt-interface": "MQTT",
    "ping-interface": "Ping",
    "url-interface": "URL",
}
SKIP = {"overview", "example", "execution", "configuration", "introduction", "c4ping"}
C4_CALLS = {"CreatePingClient", "CreateTCPClient", "CreateTCPServer", "GetUname", "GetUptime", "RecordHistory"}


class Reference(HTMLParser):
    def __init__(self, url):
        super().__init__()
        self.url = url
        self.rows = {}
        self.chapter = ""
        self.heading = None

    def handle_starttag(self, tag, attrs):
        anchor = dict(attrs).get("id")
        if tag in ("h1", "h2") and anchor:
            self.heading = (tag, anchor, [])

    def handle_data(self, data):
        if self.heading:
            self.heading[2].append(data)

    def handle_endtag(self, tag):
        if not self.heading or self.heading[0] != tag:
            return
        _, anchor, parts = self.heading
        self.heading = None
        if tag == "h1":
            self.chapter = anchor
            return
        title = "".join(parts).strip()
        if self.url == LIGHT and not title.startswith("Color"):
            return
        if self.url == API and "interface" not in self.chapter:
            return
        name = title.split("(")[0].strip()
        if name.startswith("OnDriver "):
            name = name.replace(" ", "")
        if not name.isidentifier() or name.lower() in SKIP:
            return
        namespace = NAMESPACES.get(self.chapter, "C4")
        if name in C4_CALLS:
            namespace = "C4"
        if name == "OnBodychunk":
            name = "OnBodyChunk"
        if name == "GetNonProviderConsumerDevices":
            name = "GetNonBindingProviderDevices"
        if self.chapter.startswith("schedule-agent-"):
            namespace = "C4Scheduler"
        if namespace == "MQTT" and name.lower().endswith("handler"):
            name = name[:-7].replace("handler", "")
            name = name[0].upper() + name[1:]
            if name == "OnMessageh": name = "OnMessage"
        self.rows.setdefault(f"{namespace}:{name}", f"{self.url}#{anchor}")


def inventory(url, local):
    parser = Reference(url)
    if local:
        parser.feed(local.read_text(encoding="utf-8"))
    else:
        with urlopen(url, timeout=30) as response:
            parser.feed(response.read().decode("utf-8"))
    return parser.rows


def main():
    flags = argparse.ArgumentParser(description=__doc__)
    flags.add_argument("--api-html", type=Path)
    flags.add_argument("--light-html", type=Path)
    args = flags.parse_args()
    entries = inventory(API, args.api_html)
    entries.update(inventory(LIGHT, args.light_html))
    entries.update({
        "C4:url": API + "#url-interface",
        "C4:MQTT": API + "#mqtt-interface",
        "C4:TestCondition": "https://snap-one.github.io/docs-driverworks-fundamentals/#conditionals-using-the-test-condition-function",
        "Ping:Ping": API + "#ping-interface-c4ping-ping",
        "Ping:OnResult": API + "#ping-interface-c4ping-callbacks-onresult",
    })
    if len(entries) < 250 or "C4:ColorRGBtoHSV" not in entries:
        raise SystemExit("public reference did not contain the expected API index")
    output = Path(__file__).resolve().parent.parent / "docs" / "reference.tsv"
    output.write_text("".join(f"{name}\t{url}\n" for name, url in sorted(entries.items())), encoding="utf-8")


if __name__ == "__main__":
    main()
