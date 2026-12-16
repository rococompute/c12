#!/usr/bin/env python3
"""Isolated C12 startup/restore oracle. Never targets the installed C12/C11.

Uses a separately signed test bundle and a model-free retained Agora market.
No clicks, global keystrokes, real agents, or model calls are used.
"""
import argparse
from contextlib import chdir
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import signal
import socket
import subprocess
import sys
import time
import AppKit

parser = argparse.ArgumentParser()
parser.add_argument("--app", type=Path, required=True)
parser.add_argument("--gizmo-agora", type=Path, metavar="AGORA",
                    help="test the Gizmo RPC workspace using this Agora executable")
parser.add_argument("--registry-runner", metavar="HOST",
                    help="exercise two private test registries using the named registered remote runner")
args = parser.parse_args()
here = Path(__file__).resolve().parents[1]
agora = args.gizmo_agora.resolve() if args.gizmo_agora else here.parent / "agora/agora"
folder = here / ".build" / f"agora-startup-{time.time_ns()}"
folder.mkdir(parents=True)
app = folder / "c12 Agora Test.app"
bundle = "com.stage11.c11.debug.c12-agora"
control = f"/tmp/c12-agora-{os.getpid()}.sock"
env = dict(os.environ, AGORA_DISCOVERY_DIR=str(folder / "records"), AGORA_HOME=str(folder / "state"), C12_AGORA_ENABLED="1",
           C12_AGORA_EXECUTABLE=str(agora), C11_SOCKET_MODE="automation", C11_SOCKET_PATH=control,
           C11_ALLOW_SOCKET_OVERRIDE="1",
           CMUXD_UNIX_PATH=f"/tmp/c12-agora-core-{os.getpid()}.sock", C11_TAG="c12-agora",
           C11_ACTIVITY_HISTORY_DIRECTORY=str(folder / "activity"))
for key in ("CMUX_SOCKET_PATH", "C11_SURFACE_ID", "CMUX_SURFACE_ID", "C11_WORKSPACE_ID", "CMUX_WORKSPACE_ID",
            "GHOSTTY_BIN_DIR", "GHOSTTY_RESOURCES_DIR", "GHOSTTY_SHELL_FEATURES"):
    env.pop(key, None)
passed = []
process = None

class AppHandle:
    def __init__(self, application):
        self.application = application
        self.pid = application.processIdentifier()
    def alive(self):
        result = subprocess.run(["ps", "-ww", "-p", str(self.pid), "-o", "stat=,comm="], text=True, capture_output=True)
        value = result.stdout.strip()
        return result.returncode == 0 and not value.startswith("Z") and str(app / "Contents/MacOS/c11") in value
    def terminate(self):
        if self.alive():
            try: os.kill(self.pid, signal.SIGTERM)
            except ProcessLookupError: pass
    def kill(self):
        if self.alive():
            try: os.kill(self.pid, signal.SIGKILL)
            except ProcessLookupError: pass
    def wait(self, timeout):
        end = time.monotonic() + timeout
        while self.alive():
            if time.monotonic() >= end: raise subprocess.TimeoutExpired("C12 fixture", timeout)
            time.sleep(.1)

def check(name, yes):
    assert yes, name
    passed.append(name)
    print("ok " + name, flush=True)

def run(*argv, cwd=here):
    return subprocess.check_output(list(map(str, argv)), cwd=cwd, env=env, text=True)

def cli(*argv):
    return run(agora, *argv)

def rpc(method, **params):
    with socket.socket(socket.AF_UNIX) as stream:
        stream.settimeout(10)
        stream.connect(control)
        stream.sendall((json.dumps({"id":"agora-test", "method":method, "params":params}) + "\n").encode())
        data = b""
        while b"\n" not in data:
            chunk = stream.recv(65536)
            if not chunk: raise RuntimeError("socket closed")
            data += chunk
        response = json.loads(data.split(b"\n", 1)[0])
        if not response.get("ok"): raise RuntimeError(response)
        return response["result"]

def wait(fn, seconds=60):
    end = time.monotonic() + seconds
    last = None
    while time.monotonic() < end:
        try:
            value = fn()
            if value: return value
        except (OSError, RuntimeError) as exc:
            last = exc
        time.sleep(.3)
    raise AssertionError(f"timeout: {last}; inspect {folder}")

def launch(resume):
    global process
    current = dict(env, C11_QA_LAUNCH="resume" if resume else "fresh")
    log = folder / ("resume.log" if resume else "launch.log")
    argv = ["open", "-g", "-n", str(app), "--stdout", str(log), "--stderr", str(log)]
    for key in ("C12_AGORA_ENABLED", "C12_AGORA_EXECUTABLE", "AGORA_DISCOVERY_DIR", "AGORA_HOME", "C11_SOCKET_MODE", "C11_SOCKET_PATH",
                "C11_ALLOW_SOCKET_OVERRIDE", "CMUXD_UNIX_PATH", "C11_TAG", "C11_ACTIVITY_HISTORY_DIRECTORY", "C11_QA_LAUNCH", "PATH"):
        argv += ["--env", key + "=" + current[key]]
    subprocess.run(argv + ["--args", "-warnBeforeQuitShortcut", "NO"], env=current, check=True)
    def registered():
        return next((a for a in AppKit.NSRunningApplication.runningApplicationsWithBundleIdentifier_(bundle)
                     if a.bundleURL().path() == str(app) and AppHandle(a).alive()), None)
    process = AppHandle(wait(registered))
    wait(lambda: rpc("system.ping"))

def groups():
    return [g for g in rpc("workspace.group.list")["workspace_groups"] if g["name"] == "Agora"]

def group_ready():
    result = groups()
    return result[0] if len(result) == 1 and result[0]["member_count"] == 2 else None

def alpha_workspace():
    return next(w for w in rpc("workspace.list")["workspaces"] if w["title"] == "retained")

def alpha_panel(node=False):
    panels = rpc("panel.list", workspace_id=alpha_workspace()["id"])["panels"]
    return next(p for p in panels if p["title"] == ("alpha / Market" if node else "alpha"))

def market_tree():
    return rpc("system.tree", workspace_id=alpha_workspace()["id"])["windows"][0]["workspaces"][0]

def has_text(text):
    result = rpc("panel.read_text", workspace_id=alpha_workspace()["id"], panel_id=alpha_panel()["id"], scrollback=True)
    return text in json.dumps(result)

def check_gizmo():
    global process
    kept = folder / "gizmo"
    kept.mkdir()
    (kept / "GOAL.md").write_text("Wait for operator input.\n")
    cli("thread", "new", "--id", "gizmo", "--workspace", kept, "--orchestrator", "--agent", "pi", "--browser")
    cli("service", "ensure")
    launch(False)
    def workspace():
        return next((w for w in rpc("workspace.list")["workspaces"] if w["title"].startswith("gizmo ·")), None)
    def panels():
        ws = workspace()
        return rpc("panel.list", workspace_id=ws["id"])["panels"] if ws else []
    def only(kind):
        ps = panels()
        return len(ps) == 1 and ps[0]["type"] == kind
    check("stopped Gizmo begins in an Agora workspace", wait(lambda: only("markdown")))
    cli("thread", "start", "gizmo", "--rpc")
    check("RPC session replaces the placeholder with one native Gizmo chat", wait(lambda: only("gizmo") and panels()[0]["title"] == "Gizmo"))
    sock = folder / "state/runtime/gizmo/gizmo-rpc.sock"
    def owns_relay():
        # macOS sockaddr_un paths are short; connect relative to the fixture.
        with socket.socket(socket.AF_UNIX) as stream:
            stream.settimeout(1)
            with chdir(sock.parent):
                stream.connect(sock.name)
            return b"already attached" in stream.recv(4096)
    check("chat holds the private relay connection", wait(owns_relay))
    previous = panels()[0]["id"]
    rpc("session.save")
    process.terminate(); process.wait(timeout=15); process = None
    launch(True)
    check("app restore reconnects the same native panel", wait(lambda: only("gizmo") and panels()[0]["id"] == previous and owns_relay()))
    viewers = folder / "state/runtime/gizmo/participants/pi/browsers"
    viewers.mkdir(parents=True, exist_ok=True)
    viewer_id = "aabbccdd" * 4
    (viewers / (viewer_id + ".html")).write_text("<title>Fixture viewer</title>")
    (viewers / (viewer_id + ".log")).write_text("Chromium ready\n")
    check("Gizmo owns its browser viewer", wait(lambda: any(p["type"] == "browser" for p in panels())))
    cli("thread", "stop", "gizmo")
    check("stopping the VM retires the chat and viewer", wait(lambda: only("markdown")))
    cli("thread", "start", "gizmo")
    check("terminal mode still opens the writable Pi terminal", wait(lambda: only("terminal")))


def check_registries(runner):
    global process
    default = Path(env["AGORA_HOME"])
    private = folder / "studio"
    source = Path(os.environ.get("AGORA_HOME", Path.home() / ".agora"))
    compute = json.loads((source / "compute.json").read_text())
    remote = next(h for h in compute["runners"] if h["id"] == runner)

    def command(root, *argv):
        return subprocess.check_output([agora, *argv], text=True,
            env=dict(env, AGORA_HOME=str(root), AGORA_REGISTRY_NAME=root.name, KYKEON_BUILD_MEMORY_MIB="2048"))

    def create(root, host):
        root.mkdir()
        (root / "compute.json").write_text(json.dumps(dict(compute, runners=[remote])))
        command(root, "init")
        for name in ("captain", "research"):
            work = folder / (root.name + "-" + name)
            work.mkdir()
            (work / "GOAL.md").write_text(root.name + " " + name)
            flags = ["--orchestrator", "--host", host] if name == "captain" else []
            command(root, "thread", "new", "--id", name, "--workspace", work, "--agent", "sh", *flags)
        command(root, "thread", "start", "captain")

    def bound(name):
        graph = rpc("system.tree", scope="window", include_sidebar_graph=True)["windows"][0]["sidebar_graph"]
        groups = [g for g in graph["items"] if g["kind"] == "group" and g["name"] == name]
        if len(groups) != 1 or len(groups[0]["members"]) != 3:
            return None
        members = groups[0]["members"]
        research = next((w for w in members if w["title"] == "research"), None)
        captain = next((w for w in members if w["title"].startswith("captain ·")), None)
        if research and captain:
            return tuple(w["id"].lower() for w in (groups[0], research, captain))

    try:
        create(default, "local")
        launch(False)
        first = wait(lambda: bound("Agora"))
        create(private, runner)
        second = wait(lambda: bound("studio"))
        check("late registry discovery preserves two distinct run bindings", set(first).isdisjoint(second))
        snapshot = lambda: json.loads(command(private, "service", "snapshot", "--json"))
        actual = wait(lambda: next((r.get("placementHost") for r in snapshot()["runs"] if r["id"] == "captain"), None), 120)
        check("remote lease and actual placement reach the graph workspace",
              wait(lambda: any(w["id"].lower() == second[2] and runner in w["title"] and actual in w["title"]
                               for w in rpc("workspace.list")["workspaces"])))
        graph = rpc("system.tree", scope="window", include_sidebar_graph=True)["windows"][0]["sidebar_graph"]
        for registry, ids in [(default, first), (private, second)]:
            captain = next(m for g in graph["items"] for m in g.get("members", []) if m["id"].lower() == ids[2])
            agent = next(surface for pane in captain["panes"] for surface in pane["surfaces"]
                         if surface.get("agoraObserver", {}).get("stream") == "agent")
            check(registry.name + " graph routes its agent observer and placement",
                  agent["agoraObserver"]["root"] == str(registry) and agent["remoteCompute"] == (registry == private))
            panels = rpc("panel.list", workspace_id=ids[1])["panels"]
            plan = next(p for p in panels if p["type"] == "markdown")
            check(registry.name + " research opens its own plan",
                  registry.name + " research" in rpc("markdown.get_content", workspace_id=ids[1], panel_id=plan["id"])["content"])
        # Break the published read endpoint while its service is still live.
        record = next(p for p in (folder / "records").glob("*.json") if json.loads(p.read_text())["root"] == str(private))
        original = record.read_text()
        try:
            invalid = record.with_suffix(".tmp")
            invalid.write_text(json.dumps(dict(json.loads(original), executable=str(folder / "unavailable"))))
            invalid.replace(record)
            wait(lambda: bound("studio (offline)") == second)
            check("failed private poll retains both graphs", bound("Agora") == first and snapshot()["service"]["running"])
        finally:
            record.write_text(original)
        wait(lambda: bound("studio") == second)
        command(private, "service", "stop")
        wait(lambda: bound("studio (offline)") == second)
        check("polling preserves offline nodes and leaves the service stopped", bound("Agora") == first and not snapshot()["service"]["running"])
        command(private, "service", "ensure")
        check("recovery reuses all bindings", wait(lambda: bound("studio") == second))
        rpc("session.save")
        process.terminate(); process.wait(timeout=15); process = None
        launch(True)
        check("C12 restart restores both groups and run IDs once", wait(lambda: bound("studio") == second and bound("Agora") == first))
        rpc("workspace.close", workspace_id=second[1])
        check("teardown targets only the bound research run", wait(lambda: not (private / "runtime/research").exists())
              and (default / "runtime/research/thread.json").exists())
        other = folder / "second-orchestrator"
        other.mkdir()
        (other / "GOAL.md").write_text("Wait for operator input.")
        command(private, "thread", "new", "--id", "second", "--agent", "sh", "--workspace", other,
                "--orchestrator", "--host", "local")
        command(private, "thread", "start", "second")
        check("orchestrators on two reservations share the private group", wait(lambda: any(
            w["title"].startswith("second ·") and w["group_id"].lower() == second[0]
            for w in rpc("workspace.list")["workspaces"])))
        check("two registries publish exactly two records", len(list((folder / "records").glob("*.json"))) == 2)
    finally:
        for root in (private, default):
            for name in ("captain", "second"):
                if (root / "runtime" / name / "thread.json").exists():
                    command(root, "thread", "teardown", name)
            if root.exists():
                command(root, "service", "stop")


try:
    run("ditto", args.app, app)
    info = app / "Contents/Info.plist"
    value = plistlib.loads(info.read_bytes())
    value.update(CFBundleIdentifier=bundle, CFBundleName="c12 Agora Test", CFBundleDisplayName="c12 Agora Test")
    info.write_bytes(plistlib.dumps(value))
    run("codesign", "--force", "--sign", "-", "--timestamp=none", "--preserve-metadata=entitlements,requirements,flags,runtime", app)
    if args.registry_runner:
        check_registries(args.registry_runner)
        sys.exit(0)
    if args.gizmo_agora:
        cli("init")
        try:
            check_gizmo()
        finally:
            subprocess.run([agora, "thread", "teardown", "gizmo"], env=env, check=False)
        sys.exit(0)
    seed = folder / "seed"
    seed.mkdir()
    (seed / "README.md").write_text("Retained desktop fixture.\n")
    goal = folder / "GOAL.md"
    goal.write_text("Preserve README.md.\n")
    run("git", "init", "-q", cwd=seed); run("git", "add", ".", cwd=seed)
    run("git", "-c", "user.name=Agora", "-c", "user.email=agora@localhost", "-c", "commit.gpgsign=false", "commit", "-qm", "Fixture", cwd=seed)
    cli("init")
    cli("market", "create", "retained", "--repo", seed, "--goal", goal, "--disposable-agents", "--participant", "alpha=sh", "--participant", "beta=sh", "--participant", "gamma=sh", "--participant", "delta=sh")
    cli("market", "start", "retained", "--no-agents")
    cli("market", "stop", "retained")
    cli("service", "ensure")
    launch(False)
    group = wait(group_ready)
    check("C12 creates the Agora group with a backend and one combined market workspace", True)
    check("C12 observes the live Agora service", json.loads(cli("service", "snapshot", "--json"))["service"]["running"])
    service = folder / "state/service.json"
    pid = json.loads(service.read_text())["pid"]
    workspaces = rpc("workspace.list")["workspaces"]
    home = next((w for w in workspaces if w["selected"] and w.get("group_id") is None), None)
    check("startup selects an ungrouped home terminal workspace", home is not None and Path(home["current_directory"]).resolve() == Path.home().resolve())
    home_panels = rpc("panel.list", workspace_id=home["id"])["panels"]
    check("default home workspace contains one terminal", len(home_panels) == 1 and home_panels[0]["type"] == "terminal")
    backend = next((w for w in workspaces if w["title"] == "Agora backend" and w.get("group_id") == group["id"]), None)
    check("service workspace is named Agora backend", backend is not None)
    service_panels = rpc("panel.list", workspace_id=backend["id"])["panels"]
    check("service terminal is named Agora service", len(service_panels) == 1 and service_panels[0]["title"] == "Agora service")
    check("restoring Agora views does not steal the selected workspace", not any(w["selected"] and w["id"] in group["member_workspace_ids"] for w in workspaces))
    tree = market_tree()
    areas = tree["areas"]
    markdown_areas = [a for a in areas if len(a["panels"]) == 1 and a["panels"][0]["type"] == "markdown"]
    check("market has a native Markdown plan on the left half", len(markdown_areas) == 1 and markdown_areas[0]["layout"]["split_path"] == ["H:left"])
    plan_panel = markdown_areas[0]["panels"][0]
    check("plan viewer binds plan.md rather than HTML", plan_panel["file_path"] == str(folder / "state/runtime/retained/plan.md"))
    agent_areas = [a for a in areas if a not in markdown_areas]
    check("four participants form a grid in the right half", len(agent_areas) == 4 and all(a["layout"]["split_path"][0] == "H:right" for a in agent_areas))
    expected_paths = {"alpha": ["H:right", "H:left", "V:top"], "beta": ["H:right", "H:right", "V:top"],
                      "gamma": ["H:right", "H:left", "V:bottom"], "delta": ["H:right", "H:right", "V:bottom"]}
    check("participant placement matches cmux's two-row layout", all(a["layout"]["split_path"] == expected_paths[a["panels"][0]["title"]] for a in agent_areas))
    for area in agent_areas:
        tabs = area["panels"]
        check("agent pane has agent first, Market node second, with agent selected: " + tabs[0]["title"],
              len(tabs) == 2 and tabs[0]["type"] == tabs[1]["type"] == "terminal" and tabs[1]["title"] == tabs[0]["title"] + " / Market" and tabs[0]["selected"] and not tabs[1]["selected"])
    runtime = folder / "state/runtime/retained"
    browser_logs = runtime / "participants/alpha/browsers"
    browser_logs.mkdir()
    browser_id = "1234abcd" * 4
    (browser_logs / (browser_id + ".html")).write_text("<title>Participant browser</title>")
    (browser_logs / (browser_id + ".log")).write_text("Chromium ready for agent QA\n")
    browser_title = "alpha / Browser " + browser_id[:8]
    def alpha_browser():
        area = next(a for a in market_tree()["areas"] if any(p["title"] == "alpha" for p in a["panels"]))
        return next((p for p in area["panels"] if p["title"] == browser_title), None)
    browser = wait(alpha_browser)
    check("a spawned browser gets a viewer in its owner's pane", browser["type"] == "browser" and not browser["selected"])
    durable = browser_logs.parent / "durable"
    durable.mkdir(exist_ok=True)
    (durable / "session.env").write_text("")
    # A late shutdown write belongs to the previous VM.
    with (browser_logs / (browser_id + ".log")).open("a") as log:
        log.write("Previous VM shut down\n")
    wait(lambda: alpha_browser() is None)
    check("a restart closes the previous browser before a replacement exists", True)
    browser_id = "abcd1234" * 4
    browser_title = "alpha / Browser " + browser_id[:8]
    (browser_logs / (browser_id + ".html")).write_text("<title>Replacement browser</title>")
    (browser_logs / (browser_id + ".log")).write_text("Chromium ready for agent QA\n")
    replacement = wait(alpha_browser)
    check("replacement browser appears once and leaves the agent selected",
          replacement["id"] != browser["id"] and not replacement["selected"])
    # A second browser in this VM exits while the agent and its first browser stay up.
    stopped_id = "bad0cafe" * 4
    stopped_title = "alpha / Browser " + stopped_id[:8]
    stopped_log = browser_logs / (stopped_id + ".log")
    (browser_logs / (stopped_id + ".html")).write_text("<title>Short-lived browser</title>")
    stopped_log.write_text("2026-12-08T05:48:02+00:00 Browser launcher started\n")
    def panel_titles():
        return {p["title"] for a in market_tree()["areas"] for p in a["panels"]}
    wait(lambda: stopped_title in panel_titles())
    with stopped_log.open("a") as log:
        log.write("2026-12-08T05:56:44+00:00 Browser launcher stopped (status 0)\n")
    wait(lambda: stopped_title not in panel_titles())
    check("browser exit closes only its panel while the same agent VM is active",
          {"alpha", "alpha / Market", browser_title} <= panel_titles() and alpha_browser()["id"] == replacement["id"])
    receipts = runtime / "verification"
    receipts.mkdir(exist_ok=True)
    active = (receipts / "market-ci.fixture").open("w")
    fcntl.lockf(active, fcntl.LOCK_EX)
    print("Build started on remote-fixture", file=active, flush=True)
    def build_panel():
        return next((p for a in market_tree()["areas"] for p in a["panels"] if p["title"] == "Builds"), None)
    build = wait(build_panel)
    def build_text():
        return json.dumps(rpc("panel.read_text", workspace_id=alpha_workspace()["id"], panel_id=build["id"], scrollback=True))
    wait(lambda: "remote-fixture" in build_text())
    concurrent = (receipts / "market-build.other").open("w")
    fcntl.lockf(concurrent, fcntl.LOCK_EX)
    print("remote build passed", file=active, flush=True)
    active.close()
    wait(lambda: "remote build passed" in build_text())
    check("market Builds panel streams its runner output in the right grid",
          any(build["id"] in [p["id"] for p in a["panels"]] and a["layout"]["split_path"][0] == "H:right"
              for a in market_tree()["areas"]))
    original_panel_ids = {p["id"] for a in market_tree()["areas"] for p in a["panels"]}
    wait(lambda: "Preserve README.md." in rpc("markdown.get_content", workspace_id=alpha_workspace()["id"], panel_id=plan_panel["id"])["content"])
    check("Markdown viewer reads actual plan content", True)
    log = runtime / "logs/worker-alpha.log"
    log.write_text("AGORA_FIRST_OBSERVATION\n")
    wait(lambda: has_text("AGORA_FIRST_OBSERVATION"))
    check("agent tab actually follows retained output", True)
    (runtime / "GOAL.md").write_text("Preserve README.md.\n\nAGORA_UPDATED_PLAN\n")
    cli("service", "once", "retained")
    wait(lambda: "AGORA_UPDATED_PLAN" in rpc("markdown.get_content", workspace_id=alpha_workspace()["id"], panel_id=plan_panel["id"])["content"])
    check("Agora refresh reaches the native Markdown file watcher", True)
    time.sleep(11)
    check("repeated discovery does not duplicate workspaces", group_ready()["member_workspace_ids"] == group["member_workspace_ids"])
    check("repeated discovery does not add home workspaces", len(rpc("workspace.list")["workspaces"]) == len(workspaces))
    rpc("session.save")
    process.terminate(); process.wait(timeout=15); process = None
    check("closing C12 leaves Agora running", json.loads(cli("service", "ensure", "--json"))["disposition"] == "existing" and json.loads(service.read_text())["pid"] == pid)
    # The native session must suffice even if the separate preference cache
    # wasn't committed at the same instant during a crash.
    binding = "c12.agora.bindings." + hashlib.sha256(env["AGORA_HOME"].encode()).hexdigest()
    run("defaults", "delete", bundle, binding)
    launch(True)
    restored = wait(group_ready)
    check("native session restore reuses the Agora group", restored["id"] == group["id"])
    check("native session restore reuses managed workspace IDs", set(restored["member_workspace_ids"]) == set(group["member_workspace_ids"]))
    restored_home = next((w for w in rpc("workspace.list")["workspaces"] if w["id"] == home["id"]), None)
    check("native restore reuses and selects the ungrouped home workspace", restored_home is not None and restored_home["selected"] and restored_home.get("group_id") is None)
    with log.open("a") as stream: stream.write("AGORA_AFTER_RESTORE\n")
    wait(lambda: has_text("AGORA_AFTER_RESTORE"))
    check("restored observer terminals reattach to output", True)
    restored_tree = market_tree()
    check("native restore preserves every market panel and tab ID", {p["id"] for a in restored_tree["areas"] for p in a["panels"]} == original_panel_ids)
    check("native restore preserves the market layout including Builds", len(restored_tree["areas"]) == 6)
    concurrent.close()
    wait(lambda: build_panel() is None)
    check("the final build exit removes the Builds panel", True)
    with (receipts / "market-ci.retry").open("w") as retry:
        fcntl.lockf(retry, fcntl.LOCK_EX)
        check("a later build opens a new panel", wait(build_panel)["id"] != build["id"])
    wait(lambda: build_panel() is None)
    check("retained stopped markets remain stopped", not list((runtime / "processes").glob("*.json")))
    market_id = alpha_workspace()["id"]
    # Reproduce a plan-only saved workspace while the old ID is reused offline.
    for panel in rpc("panel.list", workspace_id=market_id)["panels"]:
        if panel["id"] != plan_panel["id"]:
            rpc("panel.close", workspace_id=market_id, panel_id=panel["id"])
    rpc("session.save")
    process.terminate(); process.wait(timeout=15); process = None
    cli("market", "teardown", "retained")
    cli("market", "create", "retained", "--repo", seed, "--goal", goal, "--disposable-agents",
        "--participant", "author=sh", "--participant", "reviewer=sh", "--participant", "verifier=sh")
    launch(True)
    expected_titles = {title for name in ("author", "reviewer", "verifier")
                       for title in (name, name + " / Market")}
    def recovered_market():
        panels = rpc("panel.list", workspace_id=market_id)["panels"]
        return (len(panels) == 7 and any(p["id"] == plan_panel["id"] for p in panels)
                and {p["title"] for p in panels if p["type"] == "terminal"} == expected_titles)
    check("a recreated market restores its participant panes alongside the original plan", wait(recovered_market))
    graph = rpc("system.tree", scope="window", include_sidebar_graph=True)["windows"][0]["sidebar_graph"]
    market = next(w for group in graph["items"] for w in group.get("members", [])
                  if w["id"].lower() == market_id.lower())
    observers = [surface.get("agoraObserver", {}) for pane in market["panes"] for surface in pane["surfaces"]]
    check("the sidebar graph binds each recovered agent to its market",
          {o.get("participant") for o in observers if o.get("market") == "retained" and o.get("stream") == "agent"}
          == {"author", "reviewer", "verifier"})
    cli("market", "teardown", "retained")
    wait(lambda: market_id not in [w["id"] for w in rpc("workspace.list")["workspaces"]])
    left = groups()
    check("a torn-down market's workspace closes", len(left) == 1 and market_id not in left[0]["member_workspace_ids"])
    check("the Agora backend stays after a teardown", left[0]["member_count"] == 1 and
          any(w["title"] == "Agora backend" for w in rpc("workspace.list")["workspaces"]))

    # Closing a C12 run workspace uses Agora teardown for both run types.
    # Give both runs the same local seed and leave the thread waiting while
    # the market closes, so a mistaken deletion of shared state is observable.
    cli("thread", "new", "--id", "local-thread", "--repo", seed, "--goal", goal, "--agent", "sh",
        "--browser", "--sh-command", "browser && sleep 180")
    cli("thread", "start", "local-thread")
    thread_ws = wait(lambda: next((w for w in rpc("workspace.list")["workspaces"]
                                   if w["title"] == "local-thread"), None))
    def thread_panels():
        return rpc("panel.list", workspace_id=thread_ws["id"])["panels"]
    viewer = wait(lambda: next((p for p in thread_panels() if p["type"] == "browser"), None))
    check("a thread opens its live viewer as an agent browser tab", viewer["title"].startswith("sh / Browser "))
    thread_logs = folder / "state/runtime/local-thread/participants/sh/browsers"
    old_id = "badc0ffe" * 4
    old_page = thread_logs / (old_id + ".html")
    old_log = thread_logs / (old_id + ".log")
    old_page.write_text("<title>Earlier session</title>")
    old_log.write_text("Chromium ready\n")
    orphan = wait(lambda: next((p for p in thread_panels() if p["title"] == "sh / Browser " + old_id[:8]), None))
    old_page.unlink()
    old_log.unlink()
    wait(lambda: all(p["id"] != orphan["id"] for p in thread_panels()))
    check("an uncatalogued viewer closes while the current viewer stays", any(p["id"] == viewer["id"] for p in thread_panels()))
    cli("thread", "stop", "local-thread")
    wait(lambda: not any(p["id"] == viewer["id"] for p in thread_panels()))
    check("stopping the thread retires its browser tab", True)
    cli("thread", "start", "local-thread")
    viewer = wait(lambda: next((p for p in thread_panels() if p["type"] == "browser"), None))
    agent = next(p for p in thread_panels() if p["title"] == "sh")
    rpc("panel.close", workspace_id=thread_ws["id"], panel_id=agent["id"])
    wait(lambda: all(p["id"] != viewer["id"] for p in thread_panels()))
    check("closing only the agent panel retires its browser", any(p["type"] == "markdown" for p in thread_panels()))
    cli("thread", "teardown", "local-thread")
    cli("thread", "new", "--id", "local-thread", "--repo", seed, "--goal", goal, "--agent", "sh")
    cli("thread", "start", "local-thread")
    def replacement_agent():
        workspace = next((w for w in rpc("workspace.list")["workspaces"] if w["title"] == "local-thread"), None)
        if workspace:
            return next((p for p in rpc("panel.list", workspace_id=workspace["id"])["panels"]
                         if p["title"] == "sh" and p["id"] != agent["id"]), None)
    check("a recreated thread gets a fresh agent panel under the same ID", wait(replacement_agent))
    cli("market", "create", "local-market", "--repo", seed, "--goal", goal, "--disposable-agents", "--participant", "alpha=sh")
    thread_repo = folder / "state/runtime/local-thread/repo"
    for run_id in ("local-market", "local-thread"):
        def managed_workspace():
            return next((w for w in rpc("workspace.list")["workspaces"] if w["title"] == run_id and w.get("group_id") == group["id"]), None)
        ws = wait(managed_workspace)
        path = folder / "state/runtime" / run_id
        check(run_id + " has a runtime before removal", path.is_dir() and thread_repo.is_dir())
        response = rpc("workspace.close", workspace_id=ws["id"])
        check(run_id + " queues an Agora teardown", response.get("teardown_pending") is True)
        wait(lambda: not path.exists() and not managed_workspace())
        check(run_id + " disappeared from the catalog", all(r["id"] != run_id for r in json.loads(cli("service", "snapshot", "--json"))["runs"]))
    check("workspace removal preserves the original Git seed", (seed / ".git").is_dir() and (seed / "README.md").is_file())
finally:
    if process is not None:
        process.terminate()
        try: process.wait(timeout=15)
        except subprocess.TimeoutExpired: process.kill(); process.wait()
    # Only this fixture's bundle may own helper processes here.
    for line in subprocess.check_output(["ps", "-Ao", "pid=,args="], text=True).splitlines():
        pid, _, command = line.strip().partition(" ")
        if str(app / "Contents") in command:
            try: os.kill(int(pid), signal.SIGTERM)
            except ProcessLookupError: pass
    subprocess.run([agora, "market", "stop", "retained"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run([agora, "service", "stop"], env=env, stdout=subprocess.DEVNULL)
    (folder / "report.json").write_text(json.dumps({"passed":passed, "model_calls":0}, indent=2) + "\n")
    print(f"Saved {folder / 'report.json'}", flush=True)
