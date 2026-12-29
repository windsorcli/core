"""Counts the DNS names that a site does not know.

Usage: dns.py <site DNS address> <log file> <source>=<address>:<port>...

Each port gets the redirected UDP queries of one source. A query from the site
DNS server is for a name that the server does not know: log it and answer
NXDOMAIN. Send each other query to the site DNS server and return its answer.

Each log line has the source, the name, and the query type number.
"""

import collections
import re
import socket
import struct
import sys
import threading

# The loop plugin of CoreDNS asks its upstream for "<number>.<number>." once per start.
IGNORED = re.compile(r"^(\d+\.\d+)?$")
HINFO = 13

lock = threading.Lock()
pending = collections.defaultdict(list)


def question(query):
    """Returns the lowercase name, the type, and the end offset of the first question."""
    labels, offset = [], 12
    while query[offset]:
        length = query[offset]
        labels.append(query[offset + 1 : offset + 1 + length].decode("ascii", "backslashreplace"))
        offset += 1 + length
    qtype = struct.unpack_from("!H", query, offset + 1)[0]
    return ".".join(labels).lower(), qtype, offset + 5


def nxdomain(query, end):
    flags = 0x8083 | (struct.unpack_from("!H", query, 2)[0] & 0x0100)
    return query[:2] + struct.pack("!5H", flags, 1, 0, 0, 0) + query[12:end]


def record(log, source, name, qtype):
    if not name or (qtype == HINFO and IGNORED.match(name)):
        return
    with lock:
        asked_by = pending.get(name)
        log.write(f"{asked_by[0] if asked_by else source} {name} {qtype}\n")


def ask_site(site, source, query, name):
    with lock:
        pending[name].append(source)
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.settimeout(4)
            sock.connect((site, 53))
            sock.send(query)
            return sock.recv(65535)
    finally:
        with lock:
            pending[name].remove(source)
            if not pending[name]:
                del pending[name]


def answer(sock, site, log, source, query, info, client):
    try:
        name, qtype, end = question(query)
        if client[0] == site:
            record(log, source, name, qtype)
            reply = nxdomain(query, end)
        else:
            reply = ask_site(site, source, query, name)
    except (IndexError, struct.error, OSError) as err:
        print(f"{source} query from {client[0]}: {err!r}", flush=True)
        return
    # Replies from the address that got the query, which conntrack needs to undo the redirect.
    pktinfo = struct.pack("=I4s4s", 0, info[8:12], b"\0" * 4)
    sock.sendmsg([reply], [(socket.IPPROTO_IP, socket.IP_PKTINFO, pktinfo)], 0, client)


def serve(sock, site, log, source):
    while True:
        query, ancillary, _, client = sock.recvmsg(65535, socket.CMSG_SPACE(12))
        info = ancillary[0][2]
        threading.Thread(target=answer, args=(sock, site, log, source, query, info, client), daemon=True).start()


def main():
    site, path, *listeners = sys.argv[1:]
    log = open(path, "a", buffering=1, encoding="ascii")
    threads = []
    for listener in listeners:
        source, endpoint = listener.split("=")
        address, port = endpoint.split(":")
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.setsockopt(socket.IPPROTO_IP, socket.IP_PKTINFO, 1)
        sock.bind((address, int(port)))
        threads.append(threading.Thread(target=serve, args=(sock, site, log, source)))
        threads[-1].start()
    for thread in threads:
        thread.join()


if __name__ == "__main__":
    main()
