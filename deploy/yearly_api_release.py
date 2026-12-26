#!/usr/bin/env python3
"""Switch the Yearly subpath API and retain two verified predecessors (Python 3.6+)."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import time

BASE = Path("/opt/yearly-test")
RELEASES = BASE / "backend-releases"
MAIN = Path("/etc/nginx/nginx.conf")
PREFIX = "yearly-test-path-api"
REVISION = "org.opencontainers.image.revision"


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def run(*args):
    return subprocess.check_output(args, universal_newlines=True).strip()


def atomic(path, data):
    with tempfile.NamedTemporaryFile(dir=str(path.parent), delete=False) as tmp:
        if path.exists():
            info = path.stat()
            os.fchown(tmp.fileno(), info.st_uid, info.st_gid)
            os.fchmod(tmp.fileno(), stat.S_IMODE(info.st_mode))
        tmp.write(data)
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, str(path))


def inventory():
    ids = run("docker", "ps", "-aq", "--no-trunc", "--filter", "name=" + PREFIX).split()
    require(ids, "No API containers found")
    result = {}
    for c in json.loads(run("docker", "inspect", "--type=container", *ids)):
        name = c["Name"].lstrip("/")
        if not re.fullmatch(PREFIX + r"(?:-[\w.-]+)?", name):
            continue
        cfg = c["Config"]
        cmd = cfg["Cmd"]
        mounts = {m["Destination"]: Path(m["Source"]) for m in c["Mounts"]}
        require(
            c["Path"] == "uvicorn"
            and cmd[:5] == ["uvicorn", "app.main:app", "--host", "127.0.0.1", "--port"]
            and c["HostConfig"]["NetworkMode"] == "host"
            and c["HostConfig"]["ReadonlyRootfs"]
            and "APP_ENV=test" in cfg["Env"]
            and "/app/.env.test" in mounts
            and all(m["Type"] == "bind" and BASE in Path(m["Source"]).parents for m in c["Mounts"]),
            "Unexpected container identity: " + name,
        )
        result[name] = dict(
            id=c["Id"],
            port=int(cmd[5]),
            state=c["State"]["Status"],
            pid=c["State"]["Pid"],
            created=c["Created"],
            mounts=mounts,
            restart=c["HostConfig"]["RestartPolicy"]["Name"],
            sha=(cfg["Labels"] or {}).get(REVISION),
        )
    return result


def release_dir(c):
    path = c["mounts"]["/app/backend"]
    require(path.name == "backend" and path.parent.parent == RELEASES, "Unexpected backend mount")
    return path.parent


def check_record(c, record):
    require(
        re.fullmatch("[0-9a-f]{40}", record["sha"])
        and record["sha"] == c["sha"]
        and c["port"] == record["port"],
        "Release revision or port mismatch",
    )
    require(all(p.exists() for p in c["mounts"].values()), "Missing release mount")


def check_include(path, port):
    text = path.read_text()
    upstreams = re.findall(r"(?m)^\s*proxy_pass\s+(\S+);", text)
    require(
        upstreams
        and all(url.split("/", 3)[:3] == ["http:", "", "127.0.0.1:%d" % port] for url in upstreams),
        "Mixed or unexpected upstreams",
    )
    roots = set(re.findall(r"(?m)^\s*root\s+(\S+);", text))
    require(len(roots) == 1, "Ambiguous web root")
    web = Path(roots.pop())
    require(
        BASE / "frontend-releases" in web.parents and (web / "yearly/index.html").is_file(),
        "Missing web release",
    )
    return web


def current():
    entries = re.findall(
        r"(?m)^\s*include\s+(" + re.escape(str(RELEASES)) + r"/[\w.-]+/nginx\.conf);", MAIN.read_text()
    )
    require(len(entries) == 1, "Cannot determine active API include")
    return Path(entries[0]).parent


def retained(cs, active):
    # Follow activation history, never docker creation time or last boot time.
    keep = []
    expected = None
    directory = active
    for _ in range(3):
        record = json.loads((directory / "release-receipt.json").read_text())
        name = record["container"]
        require(not expected or expected == name, "Broken predecessor link")
        c = cs[name]
        require(
            record["activated_at"] and name not in keep and directory == release_dir(c),
            "Invalid activation history",
        )
        check_record(c, record)
        check_include(directory / "nginx.conf", c["port"])
        keep.append(name)
        if len(keep) < 3:
            expected = record["old_container"]
            directory = release_dir(cs[expected])
    return keep


def probe(url):
    data = json.loads(
        run(
            "curl",
            "--noproxy",
            "*",
            "--resolve",
            "refblogs.com:443:127.0.0.1",
            "-fsS",
            "-m",
            "10",
            url + "/api/health",
        )
    )
    require(data["status"] == "ok" and data["environment"] == "test", "Unhealthy API")


def serving(c):
    require(c["state"] == "running" and c["pid"] > 0, "Inactive API")
    listeners = run("ss", "-lntp").splitlines()
    require(
        any("127.0.0.1:%d " % c["port"] in line and "pid=%d," % c["pid"] in line for line in listeners),
        "Port not owned by API",
    )
    probe("http://127.0.0.1:%d" % c["port"])


def verify(c):
    serving(c)
    directory = release_dir(c)
    require(current() == directory, "Active release changed")
    web = check_include(directory / "nginx.conf", c["port"])
    config = run("nginx", "-T")
    require("# configuration file %s/nginx.conf:" % directory in config, "Inactive nginx include")
    probe("https://refblogs.com/yearly")
    curl = ["curl", "--noproxy", "*", "--resolve", "refblogs.com:443:127.0.0.1", "-sS", "-m", "10"]
    require(
        run(*curl, "-o", "/dev/null", "-w", "%{http_code}", "https://refblogs.com/yearly/api/timeline")
        == "401",
        "Unexpected authentication response",
    )
    require(
        subprocess.check_output(curl + ["-f", "https://refblogs.com/yearly/"])
        == (web / "yearly/index.html").read_bytes(),
        "Unexpected web release",
    )
    return config


def plan(cs, keep, config):
    active = cs[keep[0]]
    remove = []
    for name, c in cs.items():
        if name == keep[0]:
            continue
        require(c["state"] in ("running", "exited"), "Unexpected state: " + name)
        require(not re.search(r":%d(?!\d)" % c["port"], config), "Referenced port: " + name)
        if name not in keep:
            require(
                c["created"] < active["created"] and c["state"] == "exited",
                "Unverified candidate or running release: " + name,
            )
            remove.append(name)
    return sorted(remove)


def prune(apply):
    cs = inventory()
    keep = retained(cs, current())
    config = verify(cs[keep[0]])
    remove = plan(cs, keep, config)
    print(json.dumps(dict(active=keep[0], rollback=keep[1:], remove=remove)), flush=True)
    if not apply:
        return
    require(
        not any(
            "worker process is shutting down" in line
            for line in run("ps", "-C", "nginx", "-o", "args=").splitlines()
        ),
        "Nginx workers still draining",
    )
    for name in keep[1:]:
        c = cs[name]
        if c["restart"] != "no":
            run("docker", "update", "--restart=no", c["id"])
        if c["state"] == "running":
            require(current() == release_dir(cs[keep[0]]), "Route changed before stop")
            run("docker", "stop", "-t", "60", c["id"])
    # Recheck after draining, before removing anything. Never force or remove volumes.
    now = inventory()
    require(
        set(cs) == set(now) and all(now[n]["id"] == c["id"] for n, c in cs.items()),
        "Container inventory changed",
    )
    require(
        all(now[n]["state"] == "exited" and now[n]["restart"] == "no" for n in keep[1:]),
        "Rollback containers must be stopped before deletion",
    )
    require(
        retained(now, current()) == keep and plan(now, keep, verify(now[keep[0]])) == remove,
        "Release plan changed",
    )
    if remove:
        run("docker", "rm", *(now[n]["id"] for n in remove))
    final = inventory()
    require(
        set(final) == set(keep)
        and all(final[n]["state"] == "exited" and final[n]["restart"] == "no" for n in keep[1:]),
        "Unexpected retained containers",
    )
    verify(final[keep[0]])
    print("Removed", len(remove), "containers. Rollback releases are stopped.")
    print(run("free", "-m"))


def reload_nginx():
    run("nginx", "-t")
    workers = set(run("pgrep", "-P", Path("/var/run/nginx.pid").read_text().strip()).split())
    run("systemctl", "reload", "nginx")
    for _ in range(120):
        time.sleep(0.5)
        if not any(Path("/proc", pid).exists() for pid in workers):
            return
    raise RuntimeError("Previous nginx workers still draining")


def activate(name, with_web):
    require(re.fullmatch(r"[\w-]+", name), "Invalid release directory")
    directory = RELEASES / name
    receipt = directory / "release-receipt.json"
    require(not receipt.exists(), "Already activated")
    record = json.loads((directory / "api-candidate.json").read_text())
    cs = inventory()
    old = current()
    keep = retained(cs, old)
    c = cs[record["container"]]
    require(
        record["old_container"] == keep[0]
        and record["container"] not in keep
        and release_dir(c) == directory,
        "Wrong candidate or predecessor",
    )
    check_record(c, record)
    live = cs[keep[0]]
    before = MAIN.read_bytes()
    config = verify(live)
    require(
        c["created"] > live["created"]
        and c["port"] not in {cs[n]["port"] for n in keep}
        and c["restart"] == "no"
        and not re.search(r":%d(?!\d)" % c["port"], config),
        "Use a fresh candidate on a separate port with --restart=no",
    )
    plan({n: item for n, item in cs.items() if n != record["container"]}, keep, config)
    include = directory / "nginx.conf"
    old_include = old / "nginx.conf"
    web = check_include(old_include, live["port"])
    template = old_include.read_text().replace("127.0.0.1:%d" % live["port"], "127.0.0.1:%d" % c["port"])
    if with_web:
        template = template.replace(str(web), str(BASE / "frontend-releases" / name / "path"))
    require(before.count(bytes(old_include)) == 1, "Ambiguous nginx config")
    after = before.replace(bytes(old_include), bytes(include))
    switched = False
    try:
        if c["state"] in ("created", "exited"):
            run("docker", "start", c["id"])
            for _ in range(40):
                time.sleep(0.5)
                started = inventory()[record["container"]]
                require(started["id"] == c["id"], "Candidate replaced")
                c = started
                if c["state"] != "running" or "pid=%d," % c["pid"] in run("ss", "-lntp"):
                    break
        serving(c)
        require(not include.exists() or include.read_text() == template, "Unexpected candidate include")
        atomic(include, template.encode())
        check_include(include, c["port"])
        require(MAIN.read_bytes() == before, "Concurrent nginx change")
        atomic(MAIN, after)
        switched = True
        reload_nginx()
        verify(c)
        run("docker", "update", "--restart=unless-stopped", c["id"])
        record["activated_at"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
        atomic(receipt, (json.dumps(record, indent=2) + "\n").encode())
    except BaseException:
        if switched:
            require(MAIN.read_bytes() == after, "Route changed, leaving both containers running")
            atomic(MAIN, before)
            reload_nginx()
        require(not re.search(r":%d(?!\d)" % c["port"], verify(live)), "Candidate is referenced")
        run("docker", "update", "--restart=no", c["id"])
        run("docker", "stop", "-t", "60", c["id"])
        run("docker", "rm", c["id"])
        raise
    # A retention failure must never revert a successfully committed release.
    prune(True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command")
    publish = commands.add_parser("activate")
    publish.add_argument("directory")
    publish.add_argument("--with-web", action="store_true")
    commands.add_parser("prune").add_argument("--apply", action="store_true")
    commands.add_parser("cleanup").add_argument("--check", action="store_true")
    args = parser.parse_args()
    with (BASE / ".family-release.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.command == "activate":
            activate(args.directory, args.with_web)
        elif args.command == "prune":
            prune(args.apply)
        elif args.command == "cleanup":
            directory = current()
            record = json.loads((directory / "release-receipt.json").read_text())
            c = inventory()[record["container"]]
            require(release_dir(c) == directory, "Unrelated container")
            check_record(c, record)
            serving(c)
            subprocess.check_call(
                ["docker", "exec", c["id"], "python", "-m", "app.cli", "cleanup"]
                + (["--help"] if args.check else [])
            )
        else:
            parser.error("Specify activate, prune or cleanup")


if __name__ == "__main__":
    main()
