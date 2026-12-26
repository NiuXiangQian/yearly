import copy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from deploy import yearly_api_release as release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        self.main = base / "nginx.conf"
        self.root = base / "backend-releases"
        self.cs = {}
        self.calls = []
        self.names = [release.PREFIX + "-main-%d" % i for i in range(5)]
        self.web = base / "frontend-releases/site/path"
        (self.web / "yearly").mkdir(parents=True)
        (self.web / "yearly/index.html").write_text("index")
        for i, name in enumerate(self.names):
            directory = self.root / str(i)
            backend = directory / "backend"
            backend.mkdir(parents=True)
            sha = str(i) * 40
            port = 4300 + i
            self.cs[name] = dict(
                id="id%d" % i,
                sha=sha,
                port=port,
                created=str(i),
                state="running" if i == 3 else "exited",
                restart="unless-stopped" if i == 3 else "no",
                mounts={"/app/backend": backend},
            )
            record = dict(container=name, sha=sha, port=port, old_container=self.names[i - 1])
            if i == 4:
                (directory / "api-candidate.json").write_text(json.dumps(record))
                self.cs[name]["state"] = "created"
            else:
                record["activated_at"] = "ok"
                (directory / "release-receipt.json").write_text(json.dumps(record))
                (directory / "nginx.conf").write_text(
                    "proxy_pass http://127.0.0.1:%d/api/;\nroot %s;\n" % (port, self.web)
                )
        self.before = "include %s/3/nginx.conf;\n" % self.root
        self.main.write_text(self.before)
        self.nginx = []
        patches = patch.multiple(
            release,
            MAIN=self.main,
            BASE=base,
            RELEASES=self.root,
            inventory=lambda: copy.deepcopy(self.cs),
            run=self.run_command,
            verify=self.verify,
            serving=lambda c: self.assertEqual(c["state"], "running"),
            reload_nginx=lambda: self.nginx.append(release.current().name),
        )
        patches.start()
        self.addCleanup(patches.stop)

    def run_command(self, *args):
        self.calls.append(args)
        if args[0] in ("ps", "free", "ss"):
            return "pid=44,"
        self.assertEqual(args[0], "docker")
        for ident in args[2:]:
            if not ident.startswith("id"):
                continue
            name = self.names[int(ident[2:])]
            if args[1] == "rm":
                self.assertEqual(self.cs[name]["state"], "exited")
                self.assertNotIn("-v", args)
                self.assertNotIn("-f", args)
                del self.cs[name]
            elif args[1] == "update":
                self.cs[name]["restart"] = args[2].split("=")[1]
            elif args[1] == "stop":
                self.cs[name]["state"] = "exited"
            elif args[1] == "start":
                self.cs[name].update(state="running", pid=44)
            else:
                self.fail(str(args))

    def verify(self, c):
        self.assertEqual(c["state"], "running")
        self.assertEqual(release.current(), release.release_dir(c))
        return (release.current() / "nginx.conf").read_text()

    def test_switch_and_repeated_prune(self):
        with patch.object(release.time, "sleep"):
            release.activate("4", False)
        self.assertEqual(self.nginx, ["4"])
        self.assertEqual(set(self.cs), set(self.names[2:]))
        self.assertEqual(self.cs[self.names[4]]["restart"], "unless-stopped")
        for n in self.names[2:4]:
            self.assertEqual(self.cs[n]["state"], "exited")
            self.assertEqual(self.cs[n]["restart"], "no")
        self.calls.clear()
        release.prune(True)
        self.assertFalse(any(call[0] == "docker" for call in self.calls))

    def test_combined_release_updates_web_and_housekeeping(self):
        web = self.root.parent / "frontend-releases/4/path/yearly"
        web.mkdir(parents=True)
        (web / "index.html").write_text("new")
        with patch.object(release.time, "sleep"):
            release.activate("4", True)
        self.assertIn("root %s;" % web.parent, (self.root / "4/nginx.conf").read_text())
        with patch("sys.argv", ["yearly-api-release", "cleanup", "--check"]), patch.object(
            release.subprocess, "check_call"
        ) as command:
            release.main()
        command.assert_called_once_with(
            ["docker", "exec", "id4", "python", "-m", "app.cli", "cleanup", "--help"]
        )

    def test_tampered_predecessor_chain_does_not_delete(self):
        del self.cs[self.names[4]]
        receipt = self.root / "2/release-receipt.json"
        data = json.loads(receipt.read_text())
        data["old_container"] = self.names[3]
        receipt.write_text(json.dumps(data))
        with self.assertRaisesRegex(RuntimeError, "history"):
            release.prune(True)
        self.assertFalse(self.calls)

    def test_cleanup_error_after_commit_does_not_roll_back_new_release(self):
        with patch.object(release.time, "sleep"), patch.object(
            release, "prune", side_effect=RuntimeError("retention")
        ):
            with self.assertRaisesRegex(RuntimeError, "retention"):
                release.activate("4", False)
        self.assertEqual(release.current(), self.root / "4")
        self.assertTrue((release.current() / "release-receipt.json").exists())
        self.assertEqual(self.cs[self.names[4]]["state"], "running")
        release.prune(True)
        self.assertEqual(set(self.cs), set(self.names[2:]))

    def test_unhealthy_route_restores_live_and_stops_only_candidate(self):
        def fail_candidate(c):
            if c["id"] == "id4":
                raise RuntimeError("health")
            return self.verify(c)

        with patch.object(release, "verify", fail_candidate), patch.object(release.time, "sleep"):
            with self.assertRaisesRegex(RuntimeError, "health"):
                release.activate("4", False)
        self.assertEqual(self.main.read_text(), self.before)
        self.assertEqual(self.nginx, ["4", "3"])
        self.assertFalse((self.root / "4/release-receipt.json").exists())
        self.assertEqual(set(self.cs), set(self.names[:4]))
        self.assertEqual(self.cs[self.names[3]]["state"], "running")

    def test_dry_run_preserves_containers(self):
        del self.cs[self.names[4]]
        release.prune(False)
        self.assertFalse(self.calls)

    def test_protect_candidate_and_running_or_referenced_container(self):
        for state in ["created", "running", "exited"]:
            self.cs[self.names[4]]["state"] = state
            with self.assertRaises(RuntimeError):
                release.prune(True)
        del self.cs[self.names[4]]
        self.cs[self.names[0]]["state"] = "running"
        with self.assertRaises(RuntimeError):
            release.prune(True)
        self.cs[self.names[0]]["state"] = "exited"
        with patch.object(release, "verify", return_value="proxy_pass http://127.0.0.1:4300;"):
            with self.assertRaises(RuntimeError):
                release.prune(True)
        self.assertFalse(self.calls)

    def test_missing_rollback_mount_blocks_removal(self):
        del self.cs[self.names[4]]
        (self.root / "1/backend").rmdir()
        with self.assertRaisesRegex(RuntimeError, "mount"):
            release.prune(True)
        self.assertFalse(self.calls)

    def test_changed_container_id_blocks_removal(self):
        del self.cs[self.names[4]]
        replacement = copy.deepcopy(self.cs)
        replacement[self.names[0]]["id"] = "replaced"
        with patch.object(release, "inventory", side_effect=[self.cs, replacement]):
            with self.assertRaisesRegex(RuntimeError, "inventory"):
                release.prune(True)
        self.assertFalse(any(call[0] == "docker" for call in self.calls))

    def test_inventory_ignores_other_services_and_rejects_impostors(self):
        other = {"Name": "/other-" + release.PREFIX}
        fake = {
            "Name": "/" + release.PREFIX + "-prod",
            "Path": "other",
            "Config": {"Cmd": []},
            "Mounts": [],
        }
        with patch.object(release, "inventory", self.real_inventory):
            with patch.object(release, "run", side_effect=["123", json.dumps([other])]):
                self.assertEqual(release.inventory(), {})
            with patch.object(release, "run", side_effect=["123", json.dumps([fake])]):
                with self.assertRaisesRegex(RuntimeError, "identity"):
                    release.inventory()

    real_inventory = staticmethod(release.inventory)
